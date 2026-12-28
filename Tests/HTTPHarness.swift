#if MCP_TEST && LOCAL_HTTP
import Foundation

@main struct HTTPHarness {
    static func main() throws {
        let local = Access.local
        precondition(local.home.path.hasPrefix("/private/tmp/wa-") || local.home.path.hasPrefix("/tmp/wa-"))
        let service = Loopback(port:0)
        try local.allow(.grok)
        try local.allow(.other)
        try service.restore()
        precondition(service.port == 0)
        func reply(_ s:String) {
            FileHandle.standardOutput.write(Data((s + "\n").utf8))
        }
        let first = try service.issue(.grok)
        let second = try service.issue(.other)
        do {
            let competing = Loopback(port:service.port)
            try competing.restore()
            preconditionFailure("Reused an occupied port")
        } catch { }
        reply(first)
        reply(second)
        while let command = readLine() {
            switch command {
            case "ask": try local.setPolicy(.grok,.ask)
            case "agent": try local.setPolicy(.grok,.agent)
            case "off": try local.setPolicy(.grok,.off)
            case "rotate": reply(try service.issue(.grok)); continue
            case "disconnect":
                try local.revoke(.grok)
                try service.restore()
            case "restart":
                service.stop()
                try service.restore()
                reply(service.url(.grok)!)
                continue
            case "close":
                try local.revoke(.other)
                try service.restore()
                precondition(service.port == 0)
                reply("closed")
                return
            default: preconditionFailure()
            }
            reply("ok")
        }
    }
}
#endif
