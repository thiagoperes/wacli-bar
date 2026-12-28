import Foundation

// Queries focused on common multi-step jobs. Return a page of just the data
// needed for that job, without retrieving whole histories or local file paths.
extension Archive {
    private func companionPage(_ key: String, _ sql: String, _ params: [Binding], _ limit: Int) throws -> Object {
        var items = try rows(sql,params + [.number(Int64(limit+1))])
        var result: Object = [:]
        if items.count > limit {
            items.removeLast()
            result["next_cursor"] = items.last?["page_key"]
        }
        for i in items.indices { items[i].removeValue(forKey:"page_key") }
        result[key] = items
        return result
    }
    func companion(_ name:String,_ args:Object,_ limit:Int) throws -> Object {
        var conditions: [String] = []
        var params: [Binding] = []
        func clause(_ sql:String, _ value:Binding) {
            conditions.append(sql)
            params.append(value)
        }
        func timeFilters(_ time:String,_ index:String) throws {
            if let date = args["after"] as? String { clause(time+">=?",.number(try Catalog.seconds(date))) }
            if let date = args["before"] as? String { clause(time+"<?",.number(try Catalog.seconds(date))) }
            if let cursor = args["cursor"] as? String {
                let v = cursor.components(separatedBy:".")
                guard v.count == 2, let t = Int64(v[0]),let row = Int64(v[1]) else {
                    throw Failure("Use next_cursor from the previous page, or omit cursor to start over.")
                }
                conditions.append("(\(time),\(index))<(?,?)")
                params += [.number(t),.number(row)]
            }
        }
        let visible = "m.deleted_at IS NULL AND m.payload_purged_at IS NULL AND m.revoked=0 AND m.deleted_for_me=0 AND m.awaiting_original=0"
        let chat = args["chat_id"] as? String
        switch name {
        case "get_inbox":
            conditions.append("(unread<>0 OR unread_count>0)")
            if args["include_archived"] as? Bool != true { conditions.append("archived=0") }
            try timeFilters("COALESCE(last_message_ts,0)","rowid")
            let sql = """
            WITH inbox AS MATERIALIZED (
                SELECT jid, name, kind, unread_count, last_message_ts, rowid AS rid,
                       COALESCE(last_message_ts,0)||'.'||rowid AS page_key FROM chats
                WHERE \(conditions.joined(separator:" AND "))
                ORDER BY COALESCE(last_message_ts,0) DESC, rowid DESC LIMIT ?
            )
            SELECT i.page_key,i.jid AS chat_id,i.name,i.kind,i.unread_count,i.last_message_ts AS latest_at,
                   m.msg_id AS message_id,m.ts AS sent_at,m.sender_name AS sender,m.from_me,
                   NULLIF(m.media_type,'') AS media_type,
                   substr(COALESCE(NULLIF(m.display_text,''),NULLIF(m.text,''),m.media_caption,''),1,220) AS preview
            FROM inbox i LEFT JOIN messages m ON m.rowid=(
               SELECT m.rowid FROM messages m WHERE m.chat_jid=i.jid AND \(visible)
               ORDER BY m.ts DESC,m.rowid DESC LIMIT 1
            ) ORDER BY COALESCE(i.last_message_ts,0) DESC, i.rid DESC
            """
            return try companionPage("chats",sql,params,limit)
        case "list_attachments":
            conditions += [visible,"m.media_type IS NOT NULL AND m.media_type<>'' AND m.media_type NOT IN ('text','location','live_location','contact')"]
            if let chat { clause("m.chat_jid=?",.text(chat)) }
            if let type = args["media_type"] as? String, type != "any" { clause("m.media_type=?",.text(type)) }
            if let incoming = args["from_me"] as? Bool { clause("m.from_me=?",.number(incoming ? 1 : 0)) }
            if let query = args["query"] as? String {
                clause("bar_contains(COALESCE(m.filename,'')||' '||COALESCE(m.media_caption,''),?)",.text(query))
            }
            try timeFilters("m.ts","m.rowid")
            let sql = """
            SELECT m.chat_jid AS chat_id,COALESCE(NULLIF(c.name,''),m.chat_name) AS chat_name,
                   m.msg_id AS message_id,m.sender_name AS sender,m.from_me,m.ts AS sent_at,
                   m.media_type,NULLIF(m.filename,'') AS filename,m.mime_type,m.file_length AS bytes,
                   substr(NULLIF(m.media_caption,''),1,240) AS caption,m.ts||'.'||m.rowid AS page_key
            FROM messages m LEFT JOIN chats c ON c.jid=m.chat_jid WHERE \(conditions.joined(separator:" AND "))
            ORDER BY m.ts DESC,m.rowid DESC LIMIT ?
            """
            return try companionPage("attachments",sql,params,limit)
        case "list_calls":
            if let chat { clause("a.chat_jid=?",.text(chat)) }
            if let direction = args["direction"] as? String { clause("a.direction=?",.text(direction)) }
            if let outcome = args["outcome"] as? String { clause("lower(a.outcome)=lower(?)",.text(outcome)) }
            try timeFilters("a.ts","a.rowid")
            let sql = """
            SELECT a.call_id, a.event_type, a.direction, a.media, a.outcome, a.duration_secs,
                   a.ts AS event_at,a.chat_jid AS chat_id,COALESCE(NULLIF(c.name,''),a.chat_name) AS chat_name,
                   a.sender_name AS sender,a.ts||'.'||a.rowid AS page_key
            FROM call_events a LEFT JOIN chats c ON c.jid=a.chat_jid
            WHERE \(conditions.isEmpty ? "1" : conditions.joined(separator:" AND "))
            ORDER BY a.ts DESC,a.rowid DESC LIMIT ?
            """
            return try companionPage("events",sql,params,limit)
        case "group_members":
            guard let chat else { throw Failure("Pass a group chat_id from list_chats.") }
            guard let group = try rows("SELECT jid AS chat_id,name,updated_at AS snapshot_at FROM groups WHERE jid=?",[.text(chat)]).first else {
                throw Failure("No local group snapshot for this chat. Find a group with list_chats, or use chat_summary to see active senders.")
            }
            clause("p.group_jid=?",.text(chat))
            if args["admins_only"] as? Bool == true { conditions.append("lower(p.role) LIKE '%admin%'") }
            if let cursor = args["cursor"] as? String {
                guard let row = Int64(cursor), row > 0 else { throw Failure("Use the next_cursor returned by group_members.") }
                clause("p.rowid>?",.number(row))
            }
            let display = "COALESCE(NULLIF(c.full_name,''),NULLIF(c.system_name,''),NULLIF(c.push_name,''),NULLIF(c.business_name,''),c.first_name)"
            if let query = args["query"] as? String {
                clause("bar_contains(COALESCE(\(display),'')||' '||p.user_jid,?)",.text(query))
            }
            let sql = """
            SELECT p.user_jid AS sender_id,\(display) AS name,p.role,CAST(p.rowid AS TEXT) AS page_key
            FROM group_participants p LEFT JOIN contacts c ON c.jid=p.user_jid
            WHERE \(conditions.joined(separator:" AND ")) ORDER BY p.rowid LIMIT ?
            """
            var output = try companionPage("members",sql,params,limit)
            output["group"] = group
            return output
        default: throw Failure("Unknown tool. Request tools/list for the supported names.")
        }
    }
}
