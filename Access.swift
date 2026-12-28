import Foundation
import Darwin

enum Desktop: String, CaseIterable, Identifiable {
    case chatgpt, claude, grok, other
    var id: String { rawValue }
    var name: String {
        switch self {
        case .chatgpt: "ChatGPT"
        case .claude: "Claude"
        case .grok: "Grok Bot"
        case .other: "Other clients"
        }
    }
    var args: [String] { ["--client", rawValue] }
}

enum SendPolicy: String, CaseIterable {
    case off, ask = "ask_on_mac", agent = "agent_decides"
    var title: String {
        switch self {
        case .off: "Off"
        case .ask: "Ask on this Mac"
        case .agent: "Let the agent decide"
        }
    }
    static let agentMarker = Array("agent_decides\n".utf8)
}

struct Access {
    let home: URL
    static var local: Access {
        #if MCP_TEST
        return Access(home: URL(fileURLWithPath: ProcessInfo.processInfo.environment["FIXTURE_HOME"]!))
        #else
        return Access(home: FileManager.default.homeDirectoryForCurrentUser)
        #endif
    }
    var database: URL { home.appendingPathComponent(".wacli/wacli.db") }
    var directory: URL { home.appendingPathComponent("Library/Application Support/Wacli Bar/MCP") }
    func path(_ desktop: Desktop) -> String {
        directory.appendingPathComponent(desktop.rawValue + ".enabled").path
    }
    func enabled(_ desktop: Desktop) -> Bool { access(path(desktop), R_OK) == 0 }
    func urlPath(_ desktop:Desktop) -> String {
        directory.appendingPathComponent(desktop.rawValue + ".local-url").path
    }
    func removeURL(_ desktop:Desktop) throws {
        if unlink(urlPath(desktop)) != 0 && errno != ENOENT { throw CocoaError(.fileWriteNoPermission) }
    }
    func mediaPath(_ desktop:Desktop) -> String {
        directory.appendingPathComponent(desktop.rawValue + ".media").path
    }
    func mediaAllowed(_ desktop:Desktop) -> Bool {
        enabled(desktop) && Permission(desktop,access:self,media:true,reportLive:false) != nil
    }
    func setMedia(_ desktop:Desktop, enabled allow:Bool) throws {
        let file = mediaPath(desktop)
        if !allow {
            if unlink(file) != 0 && errno != ENOENT { throw CocoaError(.fileWriteNoPermission) }
            return
        }
        guard let grant = Permission(desktop,access:self,reportLive:false) else { throw CocoaError(.fileWriteNoPermission) }
        if mediaAllowed(desktop) { return }
        let fd = open(file,O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_CREAT | O_EXCL,0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        close(fd)
        guard grant.valid else { unlink(file); throw CocoaError(.fileWriteNoPermission) }
    }
    func sendPath(_ desktop: Desktop) -> String {
        directory.appendingPathComponent(desktop.rawValue + ".sending").path
    }
    func policy(_ desktop: Desktop) -> SendPolicy {
        guard enabled(desktop) else { return .off }
        return Permission(desktop,access:self,sending:true)?.sendPolicy ?? .off
    }
    func setPolicy(_ desktop: Desktop, _ policy: SendPolicy) throws {
        let file = sendPath(desktop)
        if policy == .off {
            if unlink(file) != 0 && errno != ENOENT { throw CocoaError(.fileWriteNoPermission) }
            return
        }
        guard enabled(desktop) else { throw CocoaError(.fileWriteNoPermission) }
        // Atomic replacement invalidates pending requests under the old policy.
        let temp = directory.appendingPathComponent(".policy-\(UUID().uuidString)").path
        let fd = open(temp, O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd); unlink(temp) }
        if policy == .agent {
            let value = SendPolicy.agentMarker
            guard write(fd,value,value.count) == value.count else { throw CocoaError(.fileWriteUnknown) }
        }
        guard fsync(fd) == 0, enabled(desktop), rename(temp,file) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
    func allow(_ desktop: Desktop) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !enabled(desktop) {
            try removeURL(desktop)
            try setMedia(desktop,enabled:false)
            try setPolicy(desktop,.off)
        }
        let fd = open(path(desktop), O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_CREAT, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        close(fd)
    }
    func revoke(_ desktop: Desktop) throws {
        let removed = unlink(path(desktop)) == 0 || errno == ENOENT
        try removeURL(desktop)
        try setMedia(desktop,enabled:false)
        try setPolicy(desktop,.off)
        if !removed { throw CocoaError(.fileWriteNoPermission) }
    }
    func revokeAll() { for client in Desktop.allCases { try? revoke(client) } }
    // Shared advisory locks identify live stdio helpers. HTTP activity is
    // tracked separately without persisting message contents or logs.
    func live(_ desktop: Desktop) -> Bool {
        let fd = open(path(desktop), O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }
}

final class Permission {
    private let fd: Int32
    private let file: String
    init?(_ client: Desktop, access: Access, sending: Bool = false, media:Bool = false, reportLive:Bool = true) {
        file = media ? access.mediaPath(client) : (sending ? access.sendPath(client) : access.path(client))
        fd = open(file, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0, valid, !reportLive || flock(fd, LOCK_SH | LOCK_NB) == 0 else { return nil }
    }
    // Removing access also stops already-open clients, even if later re-enabled.
    var valid: Bool {
        var existing = stat(), current = stat()
        return fstat(fd, &existing) == 0 && existing.st_nlink == 1 && existing.st_uid == geteuid() &&
            existing.st_mode & S_IFMT == S_IFREG && existing.st_mode & 0o022 == 0 &&
            lstat(file, &current) == 0 && existing.st_dev == current.st_dev && existing.st_ino == current.st_ino
    }
    var sendPolicy: SendPolicy {
        guard valid else { return .off }
        let marker = SendPolicy.agentMarker
        var buffer = [UInt8](repeating:0,count:marker.count+1)
        let count = pread(fd,&buffer,buffer.count,0)
        if count == 0 { return .ask }
        return count == marker.count && buffer.prefix(count).elementsEqual(marker) ? .agent : .off
    }
    deinit { if fd >= 0 { close(fd) } }
}
