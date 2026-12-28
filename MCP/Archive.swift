import Foundation
import SQLite3

final class RequestState {
    private let disconnected: (() -> Bool)?
    init(disconnected:(() -> Bool)? = nil) { self.disconnected = disconnected }
    private let lock = NSLock()
    private var stopped = false
    var deadline: UInt64 = 0
    var cancelled: Bool { lock.withLock { stopped } || disconnected?() == true }
    func cancel() { lock.withLock { stopped = true } }
    var expired: Bool { DispatchTime.now().uptimeNanoseconds >= deadline || cancelled }
}

private let archiveSearchLocale = Locale(identifier: "en_US_POSIX")
private let archiveSearchOptions: String.CompareOptions = [.caseInsensitive,.diacriticInsensitive,.widthInsensitive]

private func contains(_ context: OpaquePointer?, _ count: Int32, _ values: UnsafeMutablePointer<OpaquePointer?>?) {
    guard let values, let bytes = sqlite3_value_text(values[0]), let needle = sqlite3_value_text(values[1]) else {
        sqlite3_result_int(context,0)
        return
    }
    let raw = UnsafeRawPointer(bytes).assumingMemoryBound(to:CChar.self)
    let pattern = UnsafeRawPointer(needle).assumingMemoryBound(to:CChar.self)
    let size = Int(sqlite3_value_bytes(values[0]))
    let width = Int(sqlite3_value_bytes(values[1]))
    if strcasestr(raw,pattern) != nil { sqlite3_result_int(context,1); return }
    let haystack = UnsafeBufferPointer(start:bytes,count:size)
    let search = UnsafeBufferPointer(start:needle,count:width)
    guard haystack.contains(where:{$0 >= 128}) || search.contains(where:{$0 >= 128}) else {
        sqlite3_result_int(context,0)
        return
    }
    let value = String(decoding:haystack,as:UTF8.self)
    let query = String(decoding:search,as:UTF8.self)
    let found = value.range(of:query,options:archiveSearchOptions,locale:archiveSearchLocale) != nil
    sqlite3_result_int(context,found ? 1 : 0)
}
// FTS5 snippets count tokens. A single unbroken token may be thousands of
// characters, so center the excerpt on the match in the visible body instead.
// For nonadjacent search terms, prefer the longest matching word.
private func excerpt(_ context: OpaquePointer?, _ count:Int32, _ values:UnsafeMutablePointer<OpaquePointer?>?) {
    guard let values, let bytes = sqlite3_value_text(values[0]), let needle = sqlite3_value_text(values[1]) else { return }
    let body = String(decoding:UnsafeBufferPointer(start:bytes,count:Int(sqlite3_value_bytes(values[0]))),as:UTF8.self)
    let query = String(decoding:UnsafeBufferPointer(start:needle,count:Int(sqlite3_value_bytes(values[1]))),as:UTF8.self)
    func range(_ term:String) -> Range<String.Index>? {
        body.range(of:term,options:archiveSearchOptions,locale:archiveSearchLocale)
    }
    var match = range(query)
    if match == nil {
        let terms = query.components(separatedBy:CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.sorted { $0.utf8.count > $1.utf8.count }
        for word in terms.prefix(32) {
            if let hit = range(word) { match = hit; break }
        }
    }
    guard let hit = match else { return }
    let chars = body.unicodeScalars
    let start = chars.index(hit.lowerBound,offsetBy:-90,limitedBy:chars.startIndex) ?? chars.startIndex
    let end = chars.index(hit.upperBound,offsetBy:90,limitedBy:chars.endIndex) ?? chars.endIndex
    let result = (start == chars.startIndex ? "" : "…") + String(chars[start..<end]) + (end == chars.endIndex ? "" : "…")
    sqlite3_result_text(context,result,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))
}

private func registerLookup(_ db: OpaquePointer?) throws {
    let attributes = SQLITE_UTF8 | SQLITE_DETERMINISTIC | SQLITE_DIRECTONLY
    guard sqlite3_create_function_v2(db,"bar_contains",2,attributes,nil,contains,nil,nil,nil) == SQLITE_OK,
          sqlite3_create_function_v2(db,"bar_excerpt",2,attributes,nil,excerpt,nil,nil,nil) == SQLITE_OK else { throw Failure("Couldn’t initialize Unicode search.") }
}

enum Binding {
    case text(String), number(Int64)
}

// A single serial executor owns this read-only SQLite connection and statement cache.
// Reset every statement after use so no read transaction pins a WAL snapshot.
final class Archive {
    private var db: OpaquePointer?
    private var statements = [String: OpaquePointer]()
    private var identity: (dev_t,ino_t)?
    private let path: String
    private var fts = false
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) { path = url.path }
    deinit { disconnect() }
    func disconnect() {
        for s in statements.values { sqlite3_finalize(s) }
        statements.removeAll()
        if let db { sqlite3_close_v2(db) }
        db = nil
        identity = nil
    }
    private func connect() throws {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            disconnect()
            throw Failure("No local archive. Link WhatsApp in Wacli Bar first.")
        }
        if let identity, identity == (info.st_dev, info.st_ino) { return }
        disconnect()
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, sqlite3_db_readonly(db,"main") == 1 else {
            disconnect()
            throw Failure("The local WhatsApp archive could not be opened read-only.")
        }
        try registerLookup(db)
        sqlite3_busy_timeout(db, 200)
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 16 * 1024 * 1024)
        guard sqlite3_exec(db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY; PRAGMA cache_size=-8192;", nil,nil,nil) == SQLITE_OK else {
            disconnect()
            throw Failure("Start sync in Wacli Bar to open the archive, then try again.")
        }
        fts = !(try rows("SELECT 1 AS available FROM sqlite_master WHERE type='table' AND name='messages_fts'")).isEmpty
        identity = (info.st_dev, info.st_ino)
    }

    func rows(_ sql: String, _ bindings: [Binding] = []) throws -> [Object] {
        let statement: OpaquePointer
        if let cached = statements[sql] { statement = cached }
        else {
            var raw: OpaquePointer?
            guard sqlite3_prepare_v3(db,sql,-1,UInt32(SQLITE_PREPARE_PERSISTENT),&raw,nil) == SQLITE_OK,
                  let raw, sqlite3_stmt_readonly(raw) != 0 else {
                if let raw { sqlite3_finalize(raw) }
                throw Failure("The archive schema is unavailable. Check your wacli sync.")
            }
            if statements.count >= 48, let first = statements.keys.first {
                sqlite3_finalize(statements.removeValue(forKey:first))
            }
            statements[sql] = raw
            statement = raw
        }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        guard sqlite3_bind_parameter_count(statement) == Int32(bindings.count) else { throw Failure("Invalid query parameters.") }
        for (i,binding) in bindings.enumerated() {
            let code: Int32
            switch binding {
            case .number(let n): code = sqlite3_bind_int64(statement, Int32(i+1), n)
            case .text(let s): code = sqlite3_bind_text(statement, Int32(i+1), s, -1, transient)
            }
            guard code == SQLITE_OK else { throw Failure("Invalid query value.") }
        }
        let names = (0..<sqlite3_column_count(statement)).map { String(cString:sqlite3_column_name(statement,$0)) }
        var result: [Object] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                var row = Object(minimumCapacity:names.count)
                for (i,key) in names.enumerated() {
                    let col = Int32(i)
                    switch sqlite3_column_type(statement,col) {
                    case SQLITE_INTEGER:
                        let value = sqlite3_column_int64(statement,col)
                        if key.hasSuffix("_at") {
                            if value > 0 { row[key] = Date(timeIntervalSince1970:Double(value)).ISO8601Format() }
                        } else if key == "from_me" || key == "unread" || key == "truncated" || key == "starred" || key == "pinned" || key == "archived" {
                            row[key] = value != 0
                        } else { row[key] = value }
                    case SQLITE_TEXT:
                        if let raw = sqlite3_column_text(statement,col) {
                            let n = Int(sqlite3_column_bytes(statement,col))
                            let limit = key == "text" ? 32000 : (key == "match_preview" ? 2400 : 1024)
                            row[key] = String(decoding:UnsafeBufferPointer(start: raw, count:min(n,limit)),as:UTF8.self)
                        }
                    default: break
                    }
                }
                result.append(row)
            case SQLITE_BUSY, SQLITE_LOCKED: throw Failure("Archive is busy. Retry shortly.")
            case SQLITE_INTERRUPT: throw Failure("Search timed out. Narrow the date range or search terms.")
            default: throw Failure("Couldn’t read this archive. Check sync and try again.")
            }
        }
    }

    // Outbound requests must resolve to a single existing chat, with no fuzzy
    // name lookup, raw phone number, channel or broadcast fallback.
    func recipient(_ id: String, group: Bool) throws -> String {
        try connect()
        let eligibility = group ? " AND NOT EXISTS (SELECT 1 FROM groups g WHERE g.jid=c.jid AND g.left_at>0)" : ""
        let result = try rows("SELECT name FROM chats c WHERE jid=? AND kind=?" + eligibility,
                              [.text(id),.text(group ? "group" : "dm")])
        guard let row = result.first else { throw Failure("Choose an existing direct or group chat using list_chats.") }
        let name = row["name"] as? String ?? ""
        return name.isEmpty ? id : name
    }

    // Keep only enough information to verify the bytes and reject changed,
    // withdrawn or replaced media. Never return local_path or download keys.
    struct Attachment: Equatable {
        let device: dev_t, inode: ino_t, row: Int64
        let kind: String, mime: String, digest: String, length: Int64
    }

    func attachment(_ chat: String, _ id: String) throws -> Attachment {
        try connect()
        let matches = try rows("""
            SELECT m.rowid,m.media_type,m.mime_type,m.file_length,hex(m.file_sha256) AS digest
            FROM messages m WHERE m.chat_jid=? AND m.msg_id=? AND \(visible)
            AND m.media_type IN ('image','sticker','document','audio','video','gif')
            AND typeof(m.file_sha256)='blob' AND length(m.file_sha256)=32 LIMIT 2
            """, [.text(chat), .text(id)])
        guard let identity, matches.count == 1, let item = matches.first, let row = item["rowid"] as? Int64,
              let kind = item["media_type"] as? String, let digest = item["digest"] as? String else {
            throw Failure("No verifiable attachment for this chat_id and message_id. Use list_attachments to find a synced file.")
        }
        let mime = (item["mime_type"] as? String ?? "").components(separatedBy:";")[0]
            .trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        return Attachment(device:identity.0,inode:identity.1,row:row,kind:kind,mime:mime,digest:digest,
                          length:item["file_length"] as? Int64 ?? 0)
    }

    func call(_ name: String, _ args: Object, _ token: RequestState) throws -> Object {
        try connect()
        token.deadline = DispatchTime.now().uptimeNanoseconds + 2_500_000_000
        sqlite3_progress_handler(db, 4000, { pointer in
            Unmanaged<RequestState>.fromOpaque(pointer!).takeUnretainedValue().expired ? 1 : 0
        },Unmanaged.passUnretained(token).toOpaque())
        defer { sqlite3_progress_handler(db,0,nil,nil) }
        let limit = args["limit"] as? Int ?? 15
        let query = (args["query"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        switch name {
        case "whatsapp_status":
            var info = try rows("SELECT last_sync_at FROM retrieval_state WHERE id=1").first ?? [:]
            info["full_text_index"] = fts
            info["read_only"] = true
            info["source"] = "local_archive"
            return info
        case "list_chats","find_contacts":
            return try directory(name,args,query,limit)
        case "get_context":
            return try context(args)
        case "chat_summary":
            return try summary(args)
        case "search_messages","read_chat","get_message":
            return try messages(name,args,query,limit)
        default:
            return try companion(name,args,limit)
        }
    }

    private typealias Criteria = (clauses:[String], bindings:[Binding])
    private func appendCursor(_ args: Object, _ criteria: inout Criteria, stamp: String, row: String) throws {
        guard let cursor = args["cursor"] as? String else { return }
        let parts = cursor.components(separatedBy:".")
        guard parts.count == 2, let time = Int64(parts[0]), let id = Int64(parts[1]) else {
            throw Failure("Use next_cursor from a previous page with the same tool and filters.")
        }
        criteria.clauses.append("(\(stamp),\(row)) < (?,?)")
        criteria.bindings += [.number(time),.number(id)]
    }

    // One extra row distinguishes the last page from a full page with a continuation.
    private func page(_ key:String, _ rows:[Object], _ limit:Int) -> Object {
        var items = rows
        var result: Object = [:]
        if items.count > limit {
            items.removeLast()
            result["next_cursor"] = items.last?["position"]
        }
        for i in items.indices { items[i].removeValue(forKey:"position") }
        result[key] = items
        return result
    }

    private func directory(_ tool:String, _ args:Object, _ query:String, _ limit:Int) throws -> Object {
        let chats = tool == "list_chats"
        let stamp = chats ? "coalesce(last_message_ts,0)" : "updated_at"
        let fields = chats ? "jid AS chat_id,name,kind,last_message_ts AS latest_at,unread,unread_count,archived,pinned" : """
            jid AS contact_id,COALESCE(NULLIF(full_name,''),NULLIF(system_name,''),
                NULLIF(push_name,''),NULLIF(business_name,''),first_name) AS name, NULLIF(phone,'') AS phone
            """
        var criteria: Criteria = (["1"],[])
        if !query.isEmpty {
            let names = chats ? "name" : """
                COALESCE(full_name,'')||' '||COALESCE(system_name,'')||' '||COALESCE(push_name,'')||' '||
                COALESCE(first_name,'')||' '||COALESCE(business_name,'')
                """
            var checks = ["bar_contains(\(names),?)","instr(jid,?)>0"]
            let phoneChars = CharacterSet(charactersIn:"0123456789+()-. ")
            let digits = query.filter { $0.isNumber }
            let identifier = !digits.isEmpty && query.unicodeScalars.allSatisfy(phoneChars.contains) ? digits : query
            criteria.bindings += [.text(query),.text(identifier)]
            if !chats {
                checks.append("instr(phone,?)>0")
                criteria.bindings.append(.text(identifier))
            }
            criteria.clauses.append("(" + checks.joined(separator:" OR ") + ")")
        }
        if chats {
            if args["unread_only"] as? Bool == true { criteria.clauses.append("(unread<>0 OR unread_count>0)") }
            if let kind = args["kind"] as? String {
                criteria.clauses.append("kind=?")
                criteria.bindings.append(.text(kind))
            }
            for key in ["pinned","archived"] {
                if let value = args[key] as? Bool {
                    criteria.clauses.append("\(key)=?")
                    criteria.bindings.append(.number(value ? 1 : 0))
                }
            }
        }
        try appendCursor(args,&criteria,stamp:stamp,row:"rowid")
        let sql = """
        SELECT \(fields), \(stamp) || '.' || rowid AS position
        FROM \(chats ? "chats" : "contacts") WHERE \(criteria.clauses.joined(separator:" AND "))
        ORDER BY \(stamp) DESC, rowid DESC LIMIT ?
        """
        let data = try rows(sql,criteria.bindings + [.number(Int64(limit+1))])
        return page(chats ? "chats" : "contacts",data,limit)
    }

    private let body = "COALESCE(NULLIF(m.display_text,''),NULLIF(m.text,''),m.media_caption,'')"
    private let columns = """
        m.chat_jid AS chat_id, COALESCE(NULLIF(c.name,''),NULLIF(m.chat_name,'')) AS chat_name,
        m.msg_id AS message_id, m.ts AS sent_at, m.from_me,
        NULLIF(m.sender_jid,'') AS sender_id, NULLIF(m.sender_name,'') AS sender,
        NULLIF(m.quoted_msg_id,'') AS reply_to_id, NULLIF(m.media_type,'') AS media_type,
        CASE WHEN s.msg_id IS NOT NULL THEN 1 END AS starred
        """
    private let visible = "m.deleted_at IS NULL AND m.payload_purged_at IS NULL AND m.revoked=0 AND m.deleted_for_me=0 AND m.awaiting_original=0"
    private let metadata = """
         LEFT JOIN chats c ON c.jid=m.chat_jid
         LEFT JOIN starred s ON s.chat_jid=m.chat_jid AND s.msg_id=m.msg_id
        """
    private var preview: String { "substr(\(body),1,800) AS text, length(\(body))>800 AS truncated" }

    private func filters(_ args:Object) throws -> Criteria {
        var result: Criteria = ([visible],[])
        for (key,col) in [("chat_id","m.chat_jid"),("sender_id","m.sender_jid"),("reply_to_id","m.quoted_msg_id")] {
            if let value = args[key] as? String {
                result.clauses.append("\(col)=?")
                result.bindings.append(.text(value))
            }
        }
        if let me = args["from_me"] as? Bool {
            result.clauses.append("m.from_me=?")
            result.bindings.append(.number(me ? 1 : 0))
        }
        if let starred = args["starred"] as? Bool {
            result.clauses.append((starred ? "" : "NOT ") + "EXISTS (SELECT 1 FROM starred s WHERE s.chat_jid=m.chat_jid AND s.msg_id=m.msg_id)")
        }
        if let kind = args["media_type"] as? String {
            switch kind {
            case "text": result.clauses.append("COALESCE(m.media_type,'')=''")
            case "any": result.clauses.append("COALESCE(m.media_type,'')<>''")
            case "location": result.clauses.append("m.media_type IN ('location','live_location')")
            case "image","video","gif","audio","document","sticker":
                result.clauses.append("m.media_type=?")
                result.bindings.append(.text(kind))
            default: throw Failure("Unsupported media_type. Use text, any, image, video, gif, audio, document, sticker or location.")
            }
        }
        for (key,test) in [("after","m.ts>=?"),("before","m.ts<?")] {
            if let date = args[key] as? String {
                result.clauses.append(test)
                result.bindings.append(.number(try Catalog.seconds(date)))
            }
        }
        try appendCursor(args,&result,stamp:"m.ts",row:"m.rowid")
        return result
    }

    // The anchor, neighbors and joins share one SQLite snapshot. Rowids break
    // ties when several messages have the same second-level timestamp.
    private func context(_ args:Object) throws -> Object {
        guard let chat = args["chat_id"] as? String, let id = args["message_id"] as? String else {
            throw Failure("Provide chat_id and message_id from a message result.")
        }
        let radius = args["radius"] as? Int ?? 5
        guard (0...20).contains(radius) else { throw Failure("Use a radius between 0 and 20.") }
        func side(_ earlier:Bool) -> String {
            let order = earlier ? "DESC" : "ASC"
            let test = earlier ? "<" : ">"
            return """
            SELECT m.rowid AS rid,m.ts AS stamp FROM messages m
            WHERE m.chat_jid=?1 AND (m.ts,m.rowid) \(test) (SELECT stamp,rid FROM anchor)
              AND \(visible)
            ORDER BY m.ts \(order),m.rowid \(order) LIMIT ?3
            """
        }
        let sql = """
        WITH anchor AS MATERIALIZED (
            SELECT m.rowid AS rid,m.ts AS stamp FROM messages m
            WHERE m.chat_jid=?1 AND m.msg_id=?2 AND \(visible)
        ), earlier AS MATERIALIZED (\(side(true))), later AS MATERIALIZED (\(side(false))),
        neighbors AS (SELECT * FROM earlier UNION ALL SELECT * FROM anchor UNION ALL SELECT * FROM later)
        SELECT \(columns),\(preview) FROM neighbors
          JOIN messages m ON m.rowid=neighbors.rid \(metadata)
        ORDER BY neighbors.stamp,neighbors.rid
        """
        var messages = try rows(sql,[.text(chat),.text(id),.number(Int64(radius+1))])
        guard let index = messages.firstIndex(where:{ $0["message_id"] as? String == id }) else {
            throw Failure("Message not found. Use matching chat_id and message_id from a visible synced message.")
        }
        let hasEarlier = index > radius
        let hasLater = messages.count - index - 1 > radius
        if hasLater { messages.removeLast() }
        if hasEarlier { messages.removeFirst() }
        return ["messages":messages,"anchor_index":index - (hasEarlier ? 1 : 0),
                "has_earlier":hasEarlier,"has_later":hasLater]
    }

    // Aggregate over the requested period once. Never fetch message bodies.
    private func summary(_ args:Object) throws -> Object {
        guard let chat = args["chat_id"] as? String else { throw Failure("Provide chat_id from list_chats.") }
        let criteria = try filters(args)
        let sql = """
        WITH totals AS (
          SELECT m.from_me, max(NULLIF(m.sender_name,'')) AS sender, max(NULLIF(m.sender_jid,'')) AS sender_id,
                count(*) AS n, sum(COALESCE(m.media_type,'')<>'') AS media,
                count(s.msg_id) AS stars, min(m.ts) AS first, max(m.ts) AS last
          FROM messages m LEFT JOIN starred s ON s.chat_jid=m.chat_jid AND s.msg_id=m.msg_id
          WHERE \(criteria.clauses.joined(separator:" AND "))
          GROUP BY m.from_me, CASE WHEN m.from_me=0 THEN coalesce(nullif(m.sender_jid,''),m.sender_name) END
        )
        SELECT sender_id, sender, from_me, n, sum(n) OVER () AS message_count, sum(n*from_me) OVER () AS sent_count,
               sum(n*(1-from_me)) OVER () AS received_count, sum(media) OVER () AS media_count,
               sum(stars) OVER () AS starred_count, min(first) OVER () AS first_at, max(last) OVER () AS last_at
        FROM totals ORDER BY n DESC,from_me DESC,sender_id,sender LIMIT 8
        """
        let groups = try rows(sql,criteria.bindings)
        var summary: Object = ["chat_id":chat]
        for field in ["message_count","sent_count","received_count","media_count","starred_count"] {
            summary[field] = groups.first?[field] ?? 0
        }
        for field in ["first_at","last_at"] { summary[field] = groups.first?[field] }
        summary["top_senders"] = groups.map { row -> Object in
            var member = row.filter { ["sender_id","sender","from_me"].contains($0.key) }
            member["message_count"] = row["n"]
            return member
        }
        return summary
    }

    private func messages(_ name:String, _ args:Object, _ query:String, _ limit:Int) throws -> Object {
        if name == "get_message" {
            guard let chat = args["chat_id"] as? String, let id = args["message_id"] as? String else {
                throw Failure("Provide chat_id and message_id from a message result.")
            }
            let offset = Int64(args["offset"] as? Int ?? 0)
            let sql = """
            SELECT \(columns), substr(\(body),?,8000) AS text, length(\(body)) AS total
            FROM messages m \(metadata) WHERE m.chat_jid=? AND m.msg_id=? AND \(visible)
            """
            let params: [Binding] = [.number(offset + 1),.text(chat),.text(id)]
            guard var item = try rows(sql,params).first else {
                throw Failure("Message not found. Use matching chat_id and message_id from a visible synced message.")
            }
            if let total = item.removeValue(forKey:"total") as? Int64, total > offset+8000 { item["next_offset"] = offset+8000 }
            return ["message":item]
        }

        let criteria = try filters(args)
        let predicate = criteria.clauses.joined(separator:" AND ")
        let stop = Binding.number(Int64(limit+1))
        var from = "messages m"
        var condition = predicate
        var bindings = criteria.bindings
        var excerpt = ""
        var excerptArgs = [Binding]()
        var recentQuery: String?
        if name == "search_messages" {
            guard !query.isEmpty else { throw Failure("Provide at least one word or use read_chat to filter without text.") }
            let mode = (args["match"] as? String) ?? "words"
            guard ["words","phrase","literal"].contains(mode) else { throw Failure("Use words, phrase or literal for match.") }
            let tokens = query.split(whereSeparator: { $0.isWhitespace })
            let containsSymbolsOnly = tokens.contains(where: { $0.rangeOfCharacter(from:.alphanumerics) == nil })
            if mode == "literal" || containsSymbolsOnly {
                // Punctuation and emoji are not indexed by the FTS5 tokenizer.
                condition += " AND bar_contains(\(body),?)"
                bindings.append(.text(query))
            } else {
                guard fts else { throw Failure("The search index is unavailable. Use match=literal, or resume sync in Wacli Bar.") }
                guard tokens.count <= 32 else { throw Failure("Use 32 search words or fewer.") }
                func quote(_ s:String) -> String { "\"" + s.replacingOccurrences(of:"\"",with:"\"\"") + "\"" }
                let phrase = mode == "phrase" ? quote(query) : tokens.map { quote(String($0)) }.joined(separator:" ")
                let term = Binding.text(phrase)
                // Bound broad searches by trying the 96 newest eligible messages.
                // Fall back to an index scan unless that window contains a full
                // page and a continuation, so pagination remains exact.
                let check = try rows("SELECT 1 AS hit FROM messages_fts WHERE messages_fts MATCH ? LIMIT 1 OFFSET 2048",[term])
                if !check.isEmpty {
                    recentQuery = """
                    WITH recent AS MATERIALIZED (
                        SELECT m.rowid AS rid,m.ts AS stamp FROM messages m
                        WHERE \(predicate) ORDER BY m.ts DESC,m.rowid DESC LIMIT 96
                    ), page AS MATERIALIZED (
                        SELECT rid,stamp FROM recent CROSS JOIN messages_fts
                        WHERE messages_fts.rowid=recent.rid AND messages_fts MATCH ?
                        ORDER BY stamp DESC,rid DESC LIMIT ?
                    )
                    """
                }
                from = "messages_fts JOIN messages m ON m.rowid=messages_fts.rowid"
                condition += " AND messages_fts MATCH ?"
                bindings.append(term)
            }
            excerpt = ", CASE WHEN length(\(body))>320 THEN bar_excerpt(\(body),?) END AS match_preview"
            excerptArgs = [.text(query)]
        }

        // Join metadata and produce display text only for rows on this page.
        let projection = """
        SELECT \(columns), \(preview), page.stamp || '.' || page.rid AS position \(excerpt)
        FROM page JOIN messages m ON page.rid=m.rowid \(metadata)
        ORDER BY page.stamp DESC,page.rid DESC
        """
        let byIndex = """
        WITH page AS MATERIALIZED (
          SELECT m.rowid AS rid,m.ts AS stamp FROM \(from)
          WHERE \(condition) ORDER BY m.ts DESC,m.rowid DESC LIMIT ?
        )
        """
        let params = bindings + [stop] + excerptArgs
        var results: [Object] = []
        if let recentQuery { results = try rows(recentQuery + " " + projection,params) }
        if results.count <= limit { results = try rows(byIndex + " " + projection,params) }
        return page("messages",results,limit)
    }
}
