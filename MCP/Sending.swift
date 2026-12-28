import Foundation
import Darwin
import MachO

// The client provides all intent fields in one call. The only persisted
// information about a request is an empty file named by its single-use UUID.
// An interrupted attempt can never authorize a later call.
private final class SendGate {
    private let fd: Int32
    init(_ directory:URL, id:UUID) throws {
        let folder = directory.appendingPathComponent("Attempts",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        fd = open(directory.appendingPathComponent("send.lock").path,O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_CREAT | O_NONBLOCK,0o600)
        var info = stat()
        guard fd >= 0, fstat(fd,&info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, flock(fd,LOCK_EX | LOCK_NB) == 0 else {
            throw Failure("Another message may be pending. Nothing sent by this call. Do not retry automatically.")
        }
        let path = folder.appendingPathComponent(id.uuidString).path
        if access(path,F_OK) == 0 { throw Failure("Duplicate request_id. Check WhatsApp for the original send. Never retry automatically.") }
        #if !MCP_TEST
        // Limit approval requests across all clients and process restarts.
        let now = Date().timeIntervalSince1970
        guard info.st_size == 0 || now - Double(info.st_mtimespec.tv_sec) - Double(info.st_mtimespec.tv_nsec) / 1e9 >= 5 else {
            throw Failure("Another message was just requested. Do not retry automatically.")
        }
        var byte:UInt8 = 1
        guard pwrite(fd,&byte,1,0) == 1 else { throw Failure("Cannot enforce send limits. Nothing was sent.") }
        #endif
        let receipt = open(path,O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW | O_WRONLY,0o600)
        guard receipt >= 0 else { throw Failure("Cannot reserve this request_id. Check WhatsApp. Never retry automatically.") }
        defer { close(receipt) }
        guard fsync(receipt) == 0 else { throw Failure("Cannot persist send protection. Nothing was sent.") }
    }
    deinit { if fd >= 0 { close(fd) } }
}

private func confirmationExecutable() throws -> URL {
    #if MCP_TEST
    return Access.local.home.appendingPathComponent("ConfirmSend")
    #elseif LOCAL_HTTP
    return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ConfirmSend")
    #else
    // Resolve the running binary, independent of argv[0], the working directory and PATH.
    var size:UInt32 = 0
    _ = _NSGetExecutablePath(nil,&size)
    var path = [CChar](repeating:0,count:Int(size))
    guard size > 0, _NSGetExecutablePath(&path,&size) == 0 else { throw Failure("Cannot find the confirmation window.") }
    return URL(fileURLWithPath:String(cString:path)).resolvingSymlinksInPath()
        .deletingLastPathComponent().appendingPathComponent("ConfirmSend")
    #endif
}

private func confirm(_ preview:Object, active:() -> Bool) throws {
    let process = Process(), input = Pipe(), output = Pipe()
    process.executableURL = try confirmationExecutable()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let cancel = Failure("Approval was declined, interrupted or expired. Nothing was sent. Do not retry automatically.")
    guard active() else { throw cancel }
    let bytes = try JSONSerialization.data(withJSONObject:preview,options:[.withoutEscapingSlashes])
    #if MCP_TEST
    let deadline = ContinuousClock.now.advanced(by:.seconds(3))
    #else
    let deadline = ContinuousClock.now.advanced(by:.seconds(45))
    #endif
    do { try process.run() } catch { throw Failure("Couldn’t open the local approval window. Nothing was sent.") }
    defer {
        if process.isRunning { kill(process.processIdentifier,SIGKILL) }
        process.waitUntilExit()
    }
    // A long Unicode message can exceed the current pipe buffer. Keep the
    // watchdog, cancellation and revocation checks responsive while writing.
    let pipe = input.fileHandleForWriting
    DispatchQueue.global(qos:.userInitiated).async {
        try? pipe.write(contentsOf:bytes)
        try? pipe.close()
    }
    while process.isRunning {
        guard active(), ContinuousClock.now < deadline else { throw cancel }
        Thread.sleep(forTimeInterval:0.035)
    }
    guard process.terminationReason == .exit, process.terminationStatus == 0,
          ContinuousClock.now < deadline, active(),
          try output.fileHandleForReading.read(upToCount:16) == Data("approved\n".utf8) else { throw cancel }
}

private func hiddenControl(_ scalar:Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0...8,11...31,127...159,0x061C,0x200B,0x200E...0x200F,0x202A...0x202E,0x2066...0x2069,0xFEFF: return true
    default: return false
    }
}

func sendText(_ args:Object,client:Desktop,readGrant:Permission,sendGrant:Permission,mode:SendPolicy,active:()->Bool) throws -> Object {
    let access = Access.local
    guard mode != .off, sendGrant.sendPolicy == mode else {
        throw Failure("Sending is disabled. Change sending access in Wacli Bar → MCP Setup.")
    }
    guard let id = args["request_id"] as? String, let uuid = UUID(uuidString:id), uuid.uuidString.lowercased() == id.lowercased() else {
        throw Failure("A new send requires a valid UUID request_id.")
    }
    guard let chat = args["chat_id"] as? String, TextDelegate.exactRecipient(chat) else {
        throw Failure("Choose one exact existing direct or group chat_id from list_chats.")
    }
    guard let text = args["text"] as? String, !text.unicodeScalars.contains(where:hiddenControl) else {
        throw Failure("Remove hidden control or bidirectional override characters. Use line feeds for newlines.")
    }
    let socketURL = access.database.deletingLastPathComponent().appendingPathComponent(".send.sock")
    func identity(_ url:URL, type:mode_t) -> ino_t? {
        var info = stat()
        guard lstat(url.path,&info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == type else { return nil }
        return info.st_ino
    }
    guard let socketID = identity(socketURL,type:S_IFSOCK), let dbID = identity(access.database,type:S_IFREG) else {
        throw Failure("Start WhatsApp sync in Wacli Bar. Nothing was sent.")
    }
    func authorized() -> Bool {
        active() && readGrant.valid && sendGrant.sendPolicy == mode &&
        identity(socketURL,type:S_IFSOCK) == socketID && identity(access.database,type:S_IFREG) == dbID
    }
    guard authorized() else { throw Failure("This request is no longer authorized.") }
    let source = Archive(url:access.database)
    let group = chat.hasSuffix("@g.us")
    let name = try source.recipient(chat,group:group)
    let label = String(name.unicodeScalars.map { hiddenControl($0) || CharacterSet.newlines.contains($0) ? Character(" ") : Character(String($0)) })
    let gate = try SendGate(access.directory,id:uuid)
    return try withExtendedLifetime(gate) {
        switch mode {
        case .ask:
            try confirm(["client":client.name,"chat_id":chat,"recipient":label,"group":group,"text":text],active:authorized)
        case .agent:
            // This is a declaration by the agent, never proof of human consent.
            // Only a separate local grant can select this path.
            guard let basis = args["user_authorization"] as? String,
                  ["confirmed_in_chat","user_instructed_no_confirmation"].contains(basis) else {
                throw Failure(Catalog.agentRule)
            }
        case .off: throw Failure("Sending is off.")
        }
        guard authorized(), try source.recipient(chat,group:group) == name else {
            throw Failure("The chat, account, connection or permissions changed during review. Nothing was sent.")
        }
        return try dispatchText(socketURL:socketURL,chatID:chat,text:text,authorized:authorized)
    }
}
