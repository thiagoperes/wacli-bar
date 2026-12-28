import Foundation
import Darwin

// The modern protocol carries its metadata on each request. Only pre-2026
// clients need a handshake. The workers never share a SQLite connection.
#if !LOCAL_HTTP
@main
#endif
final class Server {
    let store: Archive
    let access: Permission?
    let client: Desktop?
    let diagnostic: Bool
    private var legacyHandshake = false
    private var closed = false
    private let worker = DispatchQueue(label:"local.waclibar.rpc", qos:.userInitiated)
    private let writer = DispatchQueue(label:"local.waclibar.send", qos:.userInitiated)
    private let mediaWorker = DispatchQueue(label:"local.waclibar.media",qos:.userInitiated)
    private let mediaSlot = DispatchSemaphore(value:1)
    private let sendSlot = DispatchSemaphore(value:1)
    private let outputLock = NSLock()
    private let lock = NSLock()
    private var running: [String: RequestState] = [:]
    private let available = DispatchSemaphore(value: 16)
    private var tokens = 1024.0
    private var refill = ProcessInfo.processInfo.systemUptime
    private func consumeBudget() -> Bool {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            tokens = min(1024, tokens + max(0,now-refill)*256)
            refill = now
            guard tokens >= 1 else { return false }
            tokens -= 1
            return true
        }
    }

    init(_ client: Desktop?, http:Bool = false) {
        self.client = client
        store = Archive(url:Access.local.database)
        diagnostic = client == nil
        access = client.flatMap { Permission($0,access:.local,reportLive:!http) }
    }
    #if !LOCAL_HTTP
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let args = Array(CommandLine.arguments.dropFirst())
        let server: Server
        if args == ["--check"] { server = Server(nil) }
        else if args.count == 2, args[0] == "--client", let client = Desktop(rawValue:args[1]) { server = Server(client) }
        else { FileHandle.standardError.write(Data("Open Wacli Bar → MCP Setup to configure a local client.\n".utf8)); exit(64) }
        server.listen()
    }

    private func listen() {
        let input = FileHandle.standardInput
        var line = Data()
        var overflow = false
        while true {
            let bytes = input.availableData
            if bytes.isEmpty { break }
            var start = bytes.startIndex
            repeat {
                let end = bytes[start...].firstIndex(of:10) ?? bytes.endIndex
                if line.count + end - start > 262144 { overflow = true }
                if !overflow { line.append(bytes[start..<end]) }
                if end < bytes.endIndex {
                    if overflow { enqueue(Data()) }
                    else if !line.isEmpty { enqueue(line) }
                    line = Data()
                    overflow = false
                }
                start = end + 1
            } while start < bytes.endIndex
        }
        lock.withLock { closed = true }
        if !line.isEmpty { enqueue(overflow ? Data() : line) }
        worker.sync {}
        writer.sync {}
        mediaWorker.sync {}
    }
    #endif

    private func idKey(_ value: Any?) -> String? {
        if let s = value as? String { return "s:" + s }
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), let i = value as? Int64 {
            return "n:" + String(i)
        }
        return nil
    }
    #if LOCAL_HTTP
    // HTTP requests are independent. In particular two HTTP callers may reuse
    // the same RPC id without sharing cancellation, a handshake or a session.
    func replyHTTP(_ request:Object,token:RequestState) -> (Int,Object?) {
        let id = request["id"]
        func failure(_ code:Int,_ description:String) -> (Int,Object?) {
            var answer = error(code,description)
            answer["jsonrpc"] = "2.0"
            answer["id"] = idKey(id) == nil ? NSNull() : id
            return (400,answer)
        }
        guard request["jsonrpc"] as? String == "2.0", let method = request["method"] as? String,
              request["result"] == nil, request["error"] == nil else { return failure(-32600,"Invalid request") }
        guard let params = (request["params"] ?? Object()) as? Object else { return failure(-32602,"Expected named parameters.") }
        if id == nil {
            return method.hasPrefix("notifications/") ? (202,nil) : failure(-32600,"Missing request ID")
        }
        guard idKey(id) != nil else { return failure(-32600,"Invalid request ID") }
        let send = method == "tools/call" && params["name"] as? String == Catalog.send.name
        let reserved = send && sendSlot.wait(timeout:.now()) == .success
        defer { if reserved { sendSlot.signal() } }
        let media = method == "tools/call" && params["name"] as? String == Catalog.attachment.name && mediaSlot.wait(timeout:.now()) == .success
        defer { if media { mediaSlot.signal() } }
        return (media ? mediaWorker : reserved ? writer : worker).sync {
            guard !token.cancelled, access?.valid == true else { return (404,nil) }
            var answer = handle(method,params,token,canPrompt:reserved,canReadMedia:media,http:true)
            answer["jsonrpc"] = "2.0"
            answer["id"] = id
            let code = (answer["error"] as? Object)?["code"] as? Int
            return (code == -32601 ? 404 : code == -32022 || code == -32600 ? 400 : 200,answer)
        }
    }
    #else
    private func enqueue(_ data: Data) {
        let parsed = try? JSONSerialization.jsonObject(with:data,options:[.fragmentsAllowed])
        let request = parsed as? Object
        let method = request?["method"] as? String
        let id = request?["id"]
        let key = idKey(id)
        if request?["jsonrpc"] as? String == "2.0", method == "notifications/cancelled", id == nil, let params = request?["params"] as? Object,
           let cancelID = idKey(params["requestId"]) {
            lock.withLock { running[cancelID]?.cancel() }
            return
        }
        if request?["jsonrpc"] as? String == "2.0", method != nil, id == nil { return }
        if request?["result"] != nil || request?["error"] != nil { return }
        available.wait()
        let token = RequestState()
        if let key {
            let accepted = lock.withLock {
                guard running[key] == nil else { return false }
                running[key] = token
                return true
            }
            if !accepted {
                available.signal()
                write(NSNull(), error(-32600,"Duplicate active request ID."))
                return
            }
        }
        let parseError = parsed == nil
        let isSend = method == "tools/call" && (request?["params"] as? Object)?["name"] as? String == "send_text"
        let reserved = isSend && sendSlot.wait(timeout:.now()) == .success
        let media = method == "tools/call" && (request?["params"] as? Object)?["name"] as? String == Catalog.attachment.name && mediaSlot.wait(timeout:.now()) == .success
        (media ? mediaWorker : reserved ? writer : worker).async { [self] in
            defer { available.signal() }
            autoreleasepool {
                let response: (Any,Object)? = {
                    guard !token.cancelled else { return nil }
                    guard let request, let method, let id, key != nil, request["jsonrpc"] as? String == "2.0" else {
                        return (NSNull(),error(parseError ? -32700 : -32600, parseError ? "Parse error" : "Invalid request"))
                    }
                    if let params = request["params"], !(params is Object) {
                        return (id,error(-32602,"Expected named parameters."))
                    }
                    let params = request["params"] as? Object ?? [:]
                    let answer = handle(method,params,token,canPrompt:reserved,canReadMedia:media)
                    return (id,answer)
                }()
                // Retire the request before the client can see its reply and
                // immediately reuse its ID or start another attachment.
                if let key { lock.withLock { if running[key] === token { running.removeValue(forKey:key) } } }
                if reserved { sendSlot.signal() }
                if media { mediaSlot.signal() }
                if let response, !token.cancelled { write(response.0,response.1) }
            }
        }
    }

    private func write(_ id: Any, _ value: Object) {
        var message = value
        message["jsonrpc"] = "2.0"
        message["id"] = id
        do {
            var bytes = try JSONSerialization.data(withJSONObject:message,options:[.withoutEscapingSlashes])
            bytes.append(10)
            try outputLock.withLock { try FileHandle.standardOutput.write(contentsOf:bytes) }
        } catch { exit(0) }
    }
    #endif
    private func error(_ code: Int, _ message: String, data: Object? = nil) -> Object {
        var details: Object = ["code":code,"message":message]
        details["data"] = data
        return ["error":details]
    }

    private func handle(_ method: String, _ params: Object, _ token: RequestState, canPrompt:Bool, canReadMedia:Bool, http:Bool = false) -> Object {
        let meta = params["_meta"] as? Object
        let version = meta?["io.modelcontextprotocol/protocolVersion"] as? String
        let modern = version == Catalog.versions.first
        if let version, !modern {
            return error(-32022,"Unsupported protocol version",data:["requested":version,"supported":Catalog.versions])
        }
        if params["_meta"] != nil && meta == nil || meta?["io.modelcontextprotocol/protocolVersion"] != nil && version == nil {
            return error(-32602,"Invalid request metadata.")
        }
        if (modern && !(meta?["io.modelcontextprotocol/clientCapabilities"] is Object)) || (method == "server/discover" && !modern) {
            return error(-32602,"Include protocolVersion and clientCapabilities in the io.modelcontextprotocol/ request metadata.")
        }
        func success(_ value: Object) -> Object {
            var result = value
            if modern {
                result["resultType"] = "complete"
                result["_meta"] = ["io.modelcontextprotocol/serverInfo":Catalog.server]
            }
            return ["result":result]
        }
        func failure(_ text: String) -> Object {
            success(["isError":true,"content":[["type":"text","text":text]]])
        }
        let caps: Object = ["tools":Object()]
        func sendPermission() -> Permission? {
            guard let client, access?.valid == true else { return nil }
            return Permission(client,access:.local,sending:true)
        }
        func mediaPermission() -> Permission? {
            guard let client, access?.valid == true else { return nil }
            return Permission(client,access:.local,media:true,reportLive:false)
        }
        func policy() -> SendPolicy { sendPermission()?.sendPolicy ?? .off }
        switch method {
        case "server/discover":
            return success(["supportedVersions":Catalog.versions,"capabilities":caps,"instructions":Catalog.guidance(policy())])
        case "initialize":
            guard !modern else { return error(-32601,"Use server/discover for this protocol version.") }
            let requested = params["protocolVersion"] as? String ?? ""
            let selected = Catalog.versions.dropFirst().contains(requested) ? requested : "2025-11-25"
            if !http { lock.withLock { legacyHandshake = true } }
            return success(["protocolVersion":selected,"serverInfo":Catalog.server,"capabilities":caps,"instructions":Catalog.guidance(policy())])
        case "ping": return success([:])
        default: break
        }
        guard modern || http || lock.withLock({ legacyHandshake }) else { return error(-32002,"Supply modern request metadata or use legacy initialize.") }
        if method == "tools/list" {
            var tools:[Object]
            switch policy() {
            case .agent: tools = Catalog.agentSchemas
            case .ask: tools = Catalog.writableSchemas
            case .off: tools = Catalog.schemas
            }
            if mediaPermission() != nil { tools.append(Catalog.attachment.schema) }
            return success(["tools":tools])
        }
        if method == "resources/list" { return success(["resources":[String]()]) }
        if method == "prompts/list" { return success(["prompts":[String]()]) }
        if method == "resources/templates/list" { return success(["resourceTemplates":[String]()]) }
        guard method == "tools/call" else { return error(-32601,"Method not found") }
        guard consumeBudget() else { return failure("Too many tool calls. Pause before requesting more data. Never automatically retry a send.") }
        guard let name = params["name"] as? String else { return error(-32602,"Missing tool name") }
        let sendGrant = name == Catalog.send.name ? sendPermission() : nil
        let mode = sendGrant?.sendPolicy ?? .off
        let spec:Catalog.Tool
        if mode == .agent { spec = Catalog.agentSend }
        else if mode == .ask { spec = Catalog.send }
        else if name == Catalog.attachment.name { spec = Catalog.attachment }
        else if let read = Catalog.tools.first(where:{ $0.name == name }) { spec = read }
        else { return error(-32602,"Unknown tool") }
        guard let args = (params["arguments"] ?? Object()) as? Object else { return error(-32602,"Supply an object of named tool arguments.") }
        let check = diagnostic && name == "whatsapp_status"
        guard check || access?.valid == true else {
            if !canPrompt && !canReadMedia { store.disconnect() }
            return failure("Access is off. Open Wacli Bar → MCP Setup, connect this client and restart it.")
        }
        do {
            try spec.validate(args)
            if name == Catalog.attachment.name {
                guard let access, let mediaGrant = mediaPermission() else {
                    return failure("Attachment access is off. In MCP Setup, turn on Read attachments for this client.")
                }
                guard canReadMedia else { return failure("Another attachment is being read. Wait for it to finish.") }
                let task = RequestState(disconnected:{ token.cancelled || !access.valid || !mediaGrant.valid })
                let (metadata,block) = try Media.read(args,token:task,profile:client)
                let bytes = try JSONSerialization.data(withJSONObject:metadata,options:[.withoutEscapingSlashes])
                var content:[Object] = [["type":"text","text":String(decoding:bytes,as:UTF8.self)]]
                if let block { content.append(block) }
                guard !task.cancelled else { return failure("Attachment access stopped.") }
                return success(["isError":false,"content":content,"structuredContent":metadata])
            }
            var result:Object
            if name == Catalog.send.name {
                guard canPrompt, let client, let access, let sendGrant else { return failure("A send is already pending. Do not retry automatically.") }
                result = try sendText(args, client:client, readGrant:access, sendGrant:sendGrant, mode:mode) { [self] in
                    !token.cancelled && !lock.withLock { closed }
                }
            } else {
                result = try store.call(name,args,token)
            }
            if name == "whatsapp_status" {
                result["time_zone"] = TimeZone.current.identifier
                let current = policy()
                result["attachments_enabled"] = mediaPermission() != nil
                result["sending_enabled"] = current != .off
                result["read_only"] = current == .off
                result["send_policy"] = current.rawValue
            }
            if args["detail"] as? String != "expanded",var page = result["messages"] as? [Object] {
                for i in page.indices {
                    if page[i]["truncated"] as? Bool == false { page[i].removeValue(forKey:"truncated") }
                    guard let text = page[i]["text"] as? String, text.utf8.count > 320 else { continue }
                    // Keep the text of typical hits intact so the matching phrase is
                    // never accidentally clipped out of a compact search result.
                    if name == "search_messages" && page[i]["match_preview"] == nil { continue }
                    let preview = String(text.prefix(320))
                    if preview.utf8.count < text.utf8.count {
                        page[i]["text"] = preview
                        page[i]["truncated"] = true
                    }
                }
                result["messages"] = page
            }
            guard check || access?.valid == true else {
                if canPrompt { return failure("Access was disabled during a send. Check WhatsApp before proceeding. Never retry automatically.") }
                store.disconnect()
                return failure("Access was disabled.")
            }
            let bytes = try JSONSerialization.data(withJSONObject:result,options:[.withoutEscapingSlashes])
            guard bytes.count <= 512 * 1024 else { return failure("Response too long. Use a smaller limit.") }
            let text = String(decoding:bytes,as:UTF8.self)
            return success(["content":[["type":"text","text":text]],"structuredContent":result,"isError":false])
        } catch let e as Failure { return failure(e.message) }
        catch { return failure(canPrompt ? "Send could not be verified. Check WhatsApp. Never retry automatically." : "Local archive request failed.") }
    }
}
