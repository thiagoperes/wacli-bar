import Foundation
@main struct ConnectionTest {
    static func main() throws {
        let home = URL(fileURLWithPath:CommandLine.arguments[1]).standardizedFileURL.resolvingSymlinksInPath()
        let client = Connections(access:Access(home:home),helper:URL(fileURLWithPath:CommandLine.arguments[2]),
                                 codex:URL(fileURLWithPath:CommandLine.arguments[3]),codexHome:home.appendingPathComponent(".codex"))
        let fm = FileManager.default
        precondition(home.path.contains("/build/fixture"))
        try fm.createDirectory(at:client.claude.deletingLastPathComponent(),withIntermediateDirectories:true)
        try fm.createDirectory(at:client.codexHome,withIntermediateDirectories:true)
        let starting = Data(#"{"prefs":{"theme":"system","flags":[1,true,"Hello 🎈"]},"mcpServers":{"other":{"command":"test"}}}"#.utf8)
        try starting.write(to:client.claude)
        let settings = client.codexHome.appendingPathComponent("config.toml")
        try Data("[mcp_servers.example]\ncommand = \"example\"\n".utf8).write(to:settings)
        let manual = try JSONSerialization.jsonObject(with:Data(client.manualConfig.utf8)) as! NSDictionary
        precondition(manual == ["mcpServers":["wacli":client.entry(.other)]] as NSDictionary)
        let count = try client.test()
        precondition(count == Catalog.tools.count)
        for app in Desktop.allCases {
            try client.access.revoke(app)
            try client.set(app,enabled:true)
            try client.set(app,enabled:true)
            precondition(client.access.enabled(app))
            let grant = Permission(app,access:client.access)!
            precondition(client.access.live(app) && grant.valid)
            precondition(client.access.policy(app) == .off)
            try client.access.setPolicy(app,.ask)
            let send = Permission(app,access:client.access,sending:true)!
            precondition(client.access.policy(app) == .ask && send.valid)
            try client.access.setPolicy(app,.agent)
            precondition(client.access.policy(app) == .agent && !send.valid)
            let unattended = Permission(app,access:client.access,sending:true)!
            try client.access.setPolicy(app,.ask)
            precondition(!unattended.valid && client.access.policy(app) == .ask)
            try client.set(app,enabled:false)
            precondition(client.access.policy(app) == .off && !send.valid)
            precondition(!client.access.enabled(app) && !grant.valid)
            try client.set(app,enabled:false)
        }
        let preserved = try JSONSerialization.jsonObject(with:Data(contentsOf:client.claude)) as! NSDictionary
        let config = try String(contentsOf:settings,encoding:.utf8)
        let original = try JSONSerialization.jsonObject(with:starting) as! NSDictionary
        precondition(preserved == original && config.contains("example") && !config.contains("wacli"))
        for bad in ["!invalid!", #"{"mcpServers":{"wacli":{"command":"other"}}}"#] {
            try Data(bad.utf8).write(to:client.claude)
            do { try client.set(.claude,enabled:true); fatalError() } catch {}
            let compare = try String(contentsOf:client.claude,encoding:.utf8)
            precondition(bad == compare && !client.access.enabled(.claude))
        }
        try Data("[mcp_servers.wacli]\ncommand = \"other\"\n".utf8).write(to:settings)
        do { try client.set(.chatgpt,enabled:true); fatalError() } catch {}
        let after = try String(contentsOf:settings,encoding:.utf8)
        precondition(after.contains("other") && !client.access.enabled(.chatgpt))
        print("PASS server diagnostic, isolated Codex CLI, Claude JSON merge, revocation, conflict safety")
    }
}
