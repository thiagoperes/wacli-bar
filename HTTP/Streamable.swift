import Foundation
import Darwin

struct HTTPFailure: Error {
    let code: Int
    let rpc: Object?
    init(_ code:Int) { self.code = code; rpc = nil }
    init(rpcCode:Int, message:String, id:Any? = nil, details:Object? = nil) {
        code = 400
        var issue:Object = ["code":rpcCode,"message":message]
        issue["data"] = details
        rpc = ["jsonrpc":"2.0","id":id ?? NSNull(),"error":issue]
    }
}

struct HTTPFrame {
    let verb, path: String
    let fields: [String:String]
    func validate(_ body:Object) throws {
        let params = body["params"] as? Object
        let meta = params?["_meta"] as? Object
        let header = fields["mcp-protocol-version"]
        let version = meta?["io.modelcontextprotocol/protocolVersion"] as? String
        let method = body["method"] as? String
        let name = (method == "resources/read" ? params?["uri"] : params?["name"]) as? String
        let mismatch = HTTPFailure(rpcCode:-32020,message:"MCP headers are missing or disagree with the request.",id:body["id"])
        if let header, !Catalog.versions.contains(header) {
            throw HTTPFailure(rpcCode:-32022,message:"Unsupported protocol version",id:body["id"],
                              details:["requested":header,"supported":Catalog.versions])
        }
        let modern = header == Catalog.versions.first || version != nil || method == "server/discover"
        if modern && (header == nil || header != version || fields["mcp-method"] == nil) { throw mismatch }
        if let value = fields["mcp-method"], value != method { throw mismatch }
        let named = ["tools/call","resources/read","prompts/get"].contains(method ?? "")
        if modern && named && fields["mcp-name"] == nil { throw mismatch }
        if let raw = fields["mcp-name"] {
            var decoded = raw
            if raw.hasPrefix("=?base64?") {
                guard raw.hasSuffix("?="),let bytes = Data(base64Encoded:String(raw.dropFirst(9).dropLast(2))),
                      let value = String(data:bytes,encoding:.utf8) else { throw mismatch }
                decoded = value
            }
            guard named, decoded == name else { throw mismatch }
        }
        if modern && !(meta?["io.modelcontextprotocol/clientCapabilities"] is Object) {
            throw HTTPFailure(rpcCode:-32602,message:"Include per-request clientCapabilities.",id:body["id"])
        }
    }
}

// One bounded HTTP/1.1 request per connection. JSON-only responses are the
// non-streaming form of Streamable HTTP. No sessions, cookies, CORS or GET feed.
final class HTTPConnection {
    let fd:Int32
    let authority:String
    private var data = Data()
    private let limit = 262144
    private let deadline = DispatchTime.now().uptimeNanoseconds + 6_000_000_000
    init(fd:Int32, port:UInt16) { self.fd=fd; authority="127.0.0.1:\(port)" }

    var disconnected:Bool {
        var item = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
        // The entire POST is already consumed. A closed socket or more bytes
        // on this non-pipelined connection invalidates the pending request.
        return poll(&item,1,0) != 0
    }
    private func ready(_ events:Int32,until end:UInt64) -> Bool {
        var item = pollfd(fd:fd,events:Int16(events),revents:0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= end { return false }
            let n = poll(&item,1,Int32((end-now+999999)/1000000))
            if n < 0 && errno == EINTR { continue }
            return n == 1 && item.revents & item.events != 0
        }
    }
    private func more() throws {
        var bytes = [UInt8](repeating:0,count:16384)
        while ready(POLLIN,until:deadline) {
            let n = recv(fd,&bytes,16384,0)
            if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
            guard n > 0 else { throw HTTPFailure(400) }
            data.append(contentsOf:bytes.prefix(n))
            return
        }
        throw HTTPFailure(408)
    }
    private func take(_ size:Int) throws -> Data {
        while data.count < size { try more() }
        let part = Data(data.prefix(size))
        data.removeFirst(size)
        return part
    }
    private func line(until delimiter:String,max:Int) throws -> String {
        let end = Data(delimiter.utf8)
        while true {
            if let range = data.range(of:end) {
                guard range.lowerBound-data.startIndex <= max else { throw HTTPFailure(431) }
                let bytes = data[..<range.lowerBound]
                guard let line = String(data:bytes,encoding:.ascii) else { throw HTTPFailure(400) }
                data.removeSubrange(data.startIndex..<range.upperBound)
                return line
            }
            guard data.count <= max + end.count else { throw HTTPFailure(431) }
            try more()
        }
    }
    func header() throws -> HTTPFrame {
        let lines = try line(until:"\r\n\r\n",max:16384).components(separatedBy:"\r\n")
        let top = lines[0].components(separatedBy:" ")
        guard top.count == 3, top[2] == "HTTP/1.1", top[1].hasPrefix("/"), lines.count <= 100 else { throw HTTPFailure(400) }
        var fields = [String:String]()
        for line in lines.dropFirst() {
            guard let split = line.firstIndex(of:":"),split != line.startIndex else { throw HTTPFailure(400) }
            let name = line[..<split].lowercased()
            let raw = line[line.index(after:split)...]
            guard name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
                  raw.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }),
                  fields[name] == nil else { throw HTTPFailure(400) }
            fields[name] = raw.trimmingCharacters(in:.whitespaces)
        }
        guard fields["host"] == authority,
              fields["origin"] == nil || fields["origin"] == "http://" + authority,
              !["cross-site","same-site"].contains(fields["sec-fetch-site"] ?? ""),
              fields["forwarded"] == nil, !fields.keys.contains(where: { $0.hasPrefix("x-forwarded-") }) else {
            throw HTTPFailure(403)
        }
        return HTTPFrame(verb:top[0],path:top[1],fields:fields)
    }
    func message(_ frame:HTTPFrame) throws -> Object {
        guard frame.verb == "POST" else { throw HTTPFailure(405) }
        let fields = frame.fields
        guard fields["content-type"]?.lowercased().components(separatedBy:";").first?.trimmingCharacters(in:.whitespaces) == "application/json",
              fields["content-encoding"] == nil else { throw HTTPFailure(415) }
        if let accept = fields["accept"]?.lowercased(), !accept.contains("application/json") && !accept.contains("*/*") { throw HTTPFailure(406) }
        guard fields["expect"] == nil, fields["upgrade"] == nil else { throw HTTPFailure(400) }
        var body = Data()
        if let transfer = fields["transfer-encoding"] {
            guard transfer.lowercased() == "chunked", fields["content-length"] == nil else { throw HTTPFailure(400) }
            var chunks = 0
            while true {
                let hex = try line(until:"\r\n",max:8)
                guard !hex.isEmpty, hex.allSatisfy(\.isHexDigit), let n = Int(hex,radix:16) else { throw HTTPFailure(400) }
                guard n <= limit-body.count, chunks <= 4096 else { throw HTTPFailure(413) }
                body.append(try take(n))
                guard try take(2) == Data([13,10]) else { throw HTTPFailure(400) }
                if n == 0 { break }
                chunks += 1
            }
        } else {
            guard let raw = fields["content-length"] else { throw HTTPFailure(411) }
            guard raw.utf8.allSatisfy({(48...57).contains($0)}),let n = Int(raw) else { throw HTTPFailure(400) }
            guard n <= limit else { throw HTTPFailure(413) }
            body = try take(n)
        }
        guard data.isEmpty else { throw HTTPFailure(400) }
        guard let json = try? JSONSerialization.jsonObject(with:body,options:[.fragmentsAllowed]) else {
            throw HTTPFailure(rpcCode:-32700,message:"Parse error")
        }
        guard let request = json as? Object else { throw HTTPFailure(rpcCode:-32600,message:"Expected one JSON-RPC object.") }
        return request
    }
    func respond(_ code:Int,_ value:Object?) {
        let bytes = value.flatMap { try? JSONSerialization.data(withJSONObject:$0,options:[.withoutEscapingSlashes]) } ?? Data()
        let status = [200:"OK",202:"Accepted",400:"Bad Request",403:"Forbidden",404:"Not Found",405:"Method Not Allowed",406:"Not Acceptable",408:"Request Timeout",411:"Length Required",413:"Content Too Large",415:"Unsupported Media Type",431:"Request Header Fields Too Large"]
        var head = "HTTP/1.1 \(code) \(status[code] ?? "Error")\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n"
        if code == 405 { head += "Allow: POST\r\n" }
        if !bytes.isEmpty { head += "Content-Type: application/json\r\n" }
        let buffer = Data((head + "\r\n").utf8) + bytes
        let end = DispatchTime.now().uptimeNanoseconds + 4_000_000_000
        buffer.withUnsafeBytes { buf in
            var offset = 0
            while offset < buf.count && ready(POLLOUT,until:end) {
                let n = Darwin.send(fd,buf.baseAddress!.advanced(by:offset),buf.count-offset,0)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                if n <= 0 { return }
                offset += n
            }
        }
    }
}
