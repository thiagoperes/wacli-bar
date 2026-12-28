import Foundation
import Darwin

struct SetupError: LocalizedError {
    let detail: String
    init(_ detail: String) { self.detail = detail }
    var errorDescription: String? { detail }
}

struct Connections {
    let access: Access
    let helper: URL
    let codex: URL?
    let codexHome: URL

    static var installed: Connections {
        let home = Access.local.home
        let codeDir = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath:$0) } ?? home.appendingPathComponent(".codex")
        return Connections(access:.local,helper:Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/wacli-mcp"),
                           codex:nil,codexHome:codeDir)
    }
    var claude: URL {
        access.home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
    }
    func entry(_ c: Desktop) -> [String:Any] { ["command":helper.path, "args":c.args] }
    var manualConfig: String {
        let path = (try? JSONEncoder().encode(helper.path)).map { String(decoding:$0,as:UTF8.self) } ?? "null"
        return """
        { "mcpServers": {
            "wacli": {
              "command": \(path.replacingOccurrences(of:"\\/",with:"/")),
              "args": ["--client", "other"]
            }
          }
        }
        """
    }

    private func process(_ executable: URL, _ args: [String], input: Data? = nil,
                         env: [String:String] = [:]) throws -> (Int32,Data) {
        let p = Process()
        p.executableURL = executable
        p.currentDirectoryURL = URL(fileURLWithPath:"/",isDirectory:true)
        p.arguments = args
        var environment = ProcessInfo.processInfo.environment
        for (k,v) in env { environment[k] = v }
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        p.environment = environment
        let stdin = Pipe(), stdout = Pipe()
        if input != nil { p.standardInput = stdin } else { p.standardInput = FileHandle.nullDevice }
        p.standardOutput = stdout
        p.standardError = stdout
        try p.run()
        let deadline = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+7,execute:deadline)
        defer { deadline.cancel() }
        if let input {
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus,data)
    }
    // Probe a separate restricted process. It cannot run any tools that return
    // conversations or contacts. The test never adds a client or changes a grant.
    func test() throws -> Int {
        let rpc = """
        {"jsonrpc":"2.0","id":0,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"Wacli Bar","version":"2"}}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        {"jsonrpc":"2.0","id":2,"method":"tools/list"}
        {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"whatsapp_status","arguments":{}}}

        """
        let (rc,output) = try process(helper,["--check"],input:Data(rpc.utf8))
        let replies = output.split(separator:10).compactMap { (try? JSONSerialization.jsonObject(with:$0) as? [String:Any])?["result"] as? [String:Any] }
        guard rc == 0, replies.count == 4, replies[0]["resultType"] as? String == "complete",
              (replies[0]["supportedVersions"] as? [String]) == Catalog.versions,
              replies[1]["protocolVersion"] as? String == "2025-11-25",
              let tools = replies[2]["tools"] as? [[String:Any]], tools.count == Catalog.tools.count,
              Set(tools.compactMap { $0["name"] as? String }) == Set(Catalog.tools.map(\.name)),
              tools.allSatisfy({ ($0["annotations"] as? [String:Any])?["readOnlyHint"] as? Bool == true && $0["outputSchema"] != nil }) else {
            throw SetupError("Couldn’t verify the local MCP server. Reopen Wacli Bar and test again.")
        }
        guard (replies[3]["isError"] as? Bool) == false,
              let text = (replies[3]["content"] as? [[String:Any]])?.first?["text"] as? String,
              let meta = try? JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any],
              meta["read_only"] as? Bool == true, meta["full_text_index"] as? Bool == true else {
            throw SetupError("The server responded. Link WhatsApp and start sync to verify the archive and search index.")
        }
        return tools.count
    }

    // Resolve the CLI only after the user explicitly connects or disconnects ChatGPT.
    private func resolveCodex() -> URL {
        if let codex { return codex }
        let paths = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            access.home.appendingPathComponent("Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path,
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex"
        ]
        let cli = paths.first(where:FileManager.default.isExecutableFile) ?? paths[0]
        return URL(fileURLWithPath:cli)
    }
    private func cli(_ args: [String]) throws -> (Int32,Data) {
        let codex = resolveCodex()
        guard FileManager.default.isExecutableFile(atPath:codex.path) else {
            throw SetupError("Install ChatGPT desktop with Codex, or use the manual configuration.")
        }
        return try process(codex,["mcp"]+args,env:["CODEX_HOME":codexHome.path])
    }
    private func matches(_ item: [String:Any], _ c: Desktop) -> Bool {
        item["command"] as? String == helper.path && item["args"] as? [String] == c.args
    }
    private var conflict: SetupError {
        SetupError("There’s already a different entry named wacli. Its settings were left untouched.")
    }
    private func hasCodex() throws -> Bool {
        let (rc,data) = try cli(["get","wacli","--json"])
        if rc != 0 && String(decoding:data,as:UTF8.self).contains("No MCP server named 'wacli' found") { return false }
        guard rc == 0, let record = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let transport = record["transport"] as? [String:Any] else { throw SetupError("Codex couldn’t read its MCP settings.") }
        guard matches(transport,.chatgpt) else { throw conflict }
        if record["enabled"] as? Bool == false { throw SetupError("The wacli server is disabled in Codex settings.") }
        return true
    }
    private func setCodex(_ enable: Bool) throws {
        if try hasCodex() == enable { return }
        let args = enable ? ["add","wacli","--",helper.path]+Desktop.chatgpt.args : ["remove","wacli"]
        let (rc,_) = try cli(args)
        guard rc == 0, try hasCodex() == enable else { throw SetupError("Codex couldn’t save the MCP configuration.") }
    }

    private func setClaude(_ enable: Bool) throws {
        let fm = FileManager.default
        let dir = claude.deletingLastPathComponent()
        var statInfo = stat()
        let exists = lstat(claude.path,&statInfo) == 0
        if !exists && errno != ENOENT { throw SetupError("Cannot check Claude settings.") }
        if exists && (statInfo.st_mode & S_IFMT != S_IFREG || statInfo.st_uid != getuid()) {
            throw SetupError("Claude’s config is linked or belongs to a different user. Use manual setup.")
        }
        if !exists && !enable { return }
        let old = exists ? try Data(contentsOf:claude) : Data("{}".utf8)
        guard var root = try? JSONSerialization.jsonObject(with:old) as? [String:Any],
              var servers = (root["mcpServers"] ?? [String:Any]()) as? [String:Any] else {
            throw SetupError("Claude’s config isn’t valid JSON. It was left untouched.")
        }
        if let value = servers["wacli"] {
            guard let item = value as? [String:Any], matches(item,.claude) else { throw conflict }
            if enable { return }
            servers.removeValue(forKey:"wacli")
        } else if enable { servers["wacli"] = entry(.claude) }
        else { return }
        root["mcpServers"] = servers
        var new = try JSONSerialization.data(withJSONObject:root,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        new.append(10)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let tmp = dir.appendingPathComponent(".wacli-\(UUID().uuidString).tmp")
        let fd = open(tmp.path,O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC,0o600)
        guard fd >= 0 else { throw SetupError("Couldn’t write a private Claude configuration file.") }
        defer { unlink(tmp.path) }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        try handle.write(contentsOf:new)
        try handle.synchronize()
        try handle.close()
        if exists {
            guard try Data(contentsOf:claude) == old, rename(tmp.path,claude.path) == 0 else {
                throw SetupError("Claude settings changed during setup. Try again.")
            }
        } else if link(tmp.path,claude.path) != 0 { throw SetupError("Claude settings changed during setup. Try again.") }
    }
    func set(_ c: Desktop, enabled: Bool, manual: Bool = false) throws {
        // Revoke first, including existing sessions, even if a config cannot be modified.
        if !enabled { try access.revoke(c) }
        let alreadyEnabled = access.enabled(c)
        if enabled {
            _ = try test()
            try access.allow(c)
        }
        do {
            if !manual {
                switch c {
                case .chatgpt: try setCodex(enabled)
                case .claude: try setClaude(enabled)
                case .other, .grok: break
                }
            }
        } catch {
            if enabled && !alreadyEnabled { try? access.revoke(c) }
            throw error
        }
    }
}
