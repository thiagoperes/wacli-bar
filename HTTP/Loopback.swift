import Foundation
import Security
import Darwin

struct LocalURLError: LocalizedError {
    let description: String
    init(_ text:String) { description = text }
    var errorDescription: String? { description }
}

// One opaque capability per explicitly enabled profile. The path is never
// accepted from RPC parameters or interpolated in diagnostic messages.
private final class Endpoint {
    let profile: Desktop
    let path: String
    let rpc: Server
    private let file: String
    private let fd: Int32
    var lastUse: Date?  // protected by the service lock

    static func issue(_ client:Desktop) throws {
        let access = Access.local
        guard access.enabled(client) else { throw LocalURLError("Enable this profile first.") }
        var random = [UInt8](repeating:0,count:24)
        guard SecRandomCopyBytes(kSecRandomDefault,random.count,&random) == errSecSuccess else {
            throw LocalURLError("Couldn’t create a private link.")
        }
        let tmp = access.directory.appendingPathComponent(".url-\(UUID().uuidString)").path
        let fd = open(tmp,O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_CREAT | O_EXCL,0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd); unlink(tmp) }
        guard write(fd,random,random.count) == random.count, fsync(fd) == 0,
              access.enabled(client), rename(tmp,access.urlPath(client)) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
    init?(_ profile:Desktop) {
        let file = Access.local.urlPath(profile)
        let handle = open(file,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard handle >= 0 else { return nil }
        var secret = [UInt8](repeating:0,count:25)
        var info = stat()
        guard fstat(handle,&info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o077 == 0, info.st_nlink == 1, read(handle,&secret,25) == 24 else {
            close(handle)
            return nil
        }
        self.profile = profile
        self.file = file
        fd = handle
        path = "/mcp/" + Data(secret.prefix(24)).base64EncodedString()
            .replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_")
        rpc = Server(profile,http:true)
        guard valid else { return nil }
    }
    var valid: Bool {
        var old = stat(), latest = stat()
        return rpc.access?.valid == true && fstat(fd,&old) == 0 && old.st_nlink == 1 &&
            old.st_mode & 0o077 == 0 && lstat(file,&latest) == 0 &&
            old.st_ino == latest.st_ino && old.st_dev == latest.st_dev
    }
    deinit { close(fd) }
}

// A fixed loopback port keeps copied URLs valid across restarts. No listener
// exists until a user has enabled a URL. Never fall back to a wildcard address.
final class Loopback {
    static let port:UInt16 = 47831
    private let lock = NSLock()
    private var routes = [Desktop:Endpoint]()
    private var source: DispatchSourceRead?
    private let acceptQueue = DispatchQueue(label:"local.waclibar.accept",qos:.userInitiated)
    private let slots = DispatchSemaphore(value:24)
    private let requested:UInt16
    private(set) var port:UInt16 = 0

    init(port:UInt16 = Loopback.port) { requested = port }
    deinit { source?.cancel() }

    // Configuration changes are serialized by the app's main actor.
    func restore() throws {
        var available = [Desktop:Endpoint]()
        let saved = lock.withLock { routes }
        for client in Desktop.allCases where Access.local.enabled(client) {
            if let endpoint = saved[client], endpoint.valid { available[client] = endpoint }
            else if let endpoint = Endpoint(client) { available[client] = endpoint }
        }
        if available.isEmpty { stop(); return }
        if source == nil { try start() }
        lock.withLock { routes = available }
    }
    @discardableResult func issue(_ client:Desktop) throws -> String {
        if source == nil { try start() }
        do {
            try Endpoint.issue(client)
            try restore()
            guard let url = url(client) else { throw LocalURLError("Couldn’t verify this private link.") }
            return url
        } catch {
            try? restore()
            throw error
        }
    }
    func stop() {
        lock.withLock { routes.removeAll() }
        source?.cancel()
        source = nil
        port = 0
    }
    func url(_ client:Desktop) -> String? {
        lock.withLock {
            guard let endpoint = routes[client], endpoint.valid else { return nil }
            return "http://127.0.0.1:\(port)" + endpoint.path
        }
    }
    func recent(_ client:Desktop) -> Bool {
        lock.withLock { (routes[client]?.lastUse?.timeIntervalSinceNow ?? -100) > -60 }
    }
    private func start() throws {
        let fd = socket(AF_INET,SOCK_STREAM,0)
        guard fd >= 0 else { throw LocalURLError("Couldn’t open a local socket.") }
        var started = false
        defer { if !started { close(fd) } }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = requested.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var yes:Int32 = 1
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard fcntl(fd,F_SETFD,FD_CLOEXEC) == 0, fcntl(fd,F_SETFL,O_NONBLOCK) == 0,
              setsockopt(fd,SOL_SOCKET,SO_REUSEADDR,&yes,socklen_t(MemoryLayout<Int32>.size)) == 0,
              withUnsafePointer(to:&addr,{ ptr in
                  ptr.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.bind(fd,$0,len) }
              }) == 0,
              listen(fd,24) == 0, withUnsafeMutablePointer(to:&addr,{ ptr in
                  ptr.withMemoryRebound(to:sockaddr.self,capacity:1) { getsockname(fd,$0,&len) }
              }) == 0, addr.sin_addr.s_addr == inet_addr("127.0.0.1") else {
            throw LocalURLError("Can’t start HTTP on 127.0.0.1:\(requested). Free this port and retry, or use the command option.")
        }
        let bound = UInt16(bigEndian:addr.sin_port)
        let listener = DispatchSource.makeReadSource(fileDescriptor:fd,queue:acceptQueue)
        listener.setCancelHandler { close(fd) }
        listener.setEventHandler { [weak self] in self?.acceptClients(fd,port:bound) }
        source = listener
        port = bound
        started = true
        listener.resume()
    }
    private func acceptClients(_ fd:Int32,port:UInt16) {
        for _ in 0..<32 {
            var peer = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to:&peer) { ptr in
                ptr.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.accept(fd,$0,&size) }
            }
            if client < 0 { return }
            var on:Int32 = 1
            guard peer.sin_family == AF_INET, peer.sin_addr.s_addr == inet_addr("127.0.0.1"),
                  fcntl(client,F_SETFD,FD_CLOEXEC) == 0, fcntl(client,F_SETFL,O_NONBLOCK) == 0,
                  setsockopt(client,SOL_SOCKET,SO_NOSIGPIPE,&on,socklen_t(MemoryLayout<Int32>.size)) == 0,
                  slots.wait(timeout:.now()) == .success else { close(client); continue }
            DispatchQueue.global(qos:.userInitiated).async { [weak self,slots] in
                defer { close(client); slots.signal() }
                autoreleasepool { self?.serve(HTTPConnection(fd:client,port:port)) }
            }
        }
    }
    private func serve(_ connection:HTTPConnection) {
        do {
            let frame = try connection.header()
            guard let endpoint = lock.withLock({ routes.values.first { $0.path == frame.path } }),
                  endpoint.valid else { throw HTTPFailure(404) }
            func current() -> Bool {
                lock.withLock { routes[endpoint.profile] === endpoint } && endpoint.valid
            }
            let request = try connection.message(frame)
            try frame.validate(request)
            guard current(), !connection.disconnected else { return }
            lock.withLock { endpoint.lastUse = Date() }
            let token = RequestState(disconnected:{ [weak self] in
                guard let self, !connection.disconnected else { return true }
                return !self.lock.withLock { self.routes[endpoint.profile] === endpoint } || !endpoint.valid
            })
            let (code,result) = endpoint.rpc.replyHTTP(request,token:token)
            guard current(), !token.cancelled else { return }
            connection.respond(code,result)
        } catch let failure as HTTPFailure {
            connection.respond(failure.code,failure.rpc)
        } catch { connection.respond(400,nil) }
    }
}
