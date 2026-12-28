import Darwin
import Foundation

// wacli v0.31.0, cmd/wacli/send_ipc.go. The sync daemon accepts one JSON
// request per Unix stream. Its CLI would expose the message in process arguments.
enum TextDelegate {
    static let offline = Failure("No trusted local wacli sync connection. Start sync on this Mac. Nothing was sent.")
    static let uncertain = Failure("Send outcome unknown. Check the conversation in WhatsApp. Do not retry automatically.")
    static let timeoutMS = 30_000

    struct Reply: Decodable {
        let ok: Bool
        let sent: Bool?
        let to, id, store_warning: String?
    }

    // A name or bare phone number would invoke the daemon's recipient search.
    static func exactRecipient(_ jid: String) -> Bool {
        jid.utf8.count <= 256 && jid.range(
            of: #"\A(?:[0-9]+@(?:s\.whatsapp\.net|lid)|[0-9]+(?:-[0-9]+)?@g\.us)\z"#,
            options: .regularExpression
        ) != nil
    }

    // An absolute monotonic deadline bounds even a peer dribbling single bytes.
    static func wait(_ fd: Int32, _ events: Int32, until deadline: UInt64, or failure: Failure) throws {
        var item = pollfd(fd: fd, events: Int16(events), revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { throw failure }
            let ms = Int32((deadline - now + 999_999) / 1_000_000)
            let n = poll(&item, 1, ms)
            if n < 0 && errno == EINTR { continue }
            guard n == 1, item.revents & item.events != 0 else { throw failure }
            return
        }
    }

    static func connect(_ fd: Int32, to url: URL) throws {
        var address = sockaddr_un()
        var info = stat()
        let path = url.path
        guard url.isFileURL, !path.utf8.contains(0),
              path.utf8.count < MemoryLayout.size(ofValue: address.sun_path),
              lstat(path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFSOCK, info.st_mode & 0o777 == 0o600 else { throw offline }
        var on: Int32 = 1
        var size = socklen_t(MemoryLayout<Int32>.size)
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, size) == 0 else { throw offline }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 {
            guard errno == EINPROGRESS else { throw offline }
            try wait(fd, POLLOUT, until: DispatchTime.now().uptimeNanoseconds + 2_000_000_000, or: offline)
            var error: Int32 = 0
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else { throw offline }
        }
        var uid = uid_t(), gid = gid_t()
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { throw offline }
    }

    static func exchange(_ fd: Int32, _ request: Data, until deadline: UInt64, authorized: () -> Bool) throws -> Reply {
        try request.withUnsafeBytes { bytes in
            var offset = 0
            var approved = false
            while offset < bytes.count {
                try wait(fd, POLLOUT, until: deadline, or: approved ? uncertain : offline)
                if !approved {
                    guard authorized() else { throw Failure("Sending is no longer authorized. Nothing was sent.") }
                    approved = true
                }
                // After this point, a lost reply can mean an accepted message. Never replay.
                let n = Darwin.send(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw uncertain }
                offset += n
            }
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let limit = 64 * 1024
        while data.count < limit {
            try wait(fd, POLLIN, until: deadline, or: uncertain)
            let n = recv(fd, &buffer, min(buffer.count, limit - data.count), 0)
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n > 0 else { throw uncertain }
            let line = buffer.prefix(n).prefix { $0 != 10 }
            data.append(contentsOf: line)
            if line.count < n {
                guard let response = try? JSONDecoder().decode(Reply.self, from: data) else { throw uncertain }
                return response
            }
        }
        throw uncertain
    }
}

func dispatchText(socketURL: URL, chatID: String, text: String, authorized: () -> Bool) throws -> [String: Any] {
    guard TextDelegate.exactRecipient(chatID), text.utf8.count <= 256 * 1024,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw Failure("Use an exact direct or group chat ID and nonempty message text. Nothing was sent.")
    }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw TextDelegate.offline }
    defer { Darwin.close(fd) }
    try TextDelegate.connect(fd, to: socketURL)

    let timeout = TextDelegate.timeoutMS
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout) * 1_000_000
    let request: [String: Any] = [
        "version": 1, "kind": "text", "to": chatID, "message": text, "no_preview": true,
        "timeout_ms": timeout, "deadline_unix_ms": Int64(Date().timeIntervalSince1970 * 1000) + Int64(timeout)
    ]
    guard var data = try? JSONSerialization.data(withJSONObject: request) else {
        throw Failure("Could not encode the message. Nothing was sent.")
    }
    data.append(10)
    let response = try TextDelegate.exchange(fd, data, until: deadline, authorized: authorized)
    guard response.ok, response.sent == true, let to = response.to, TextDelegate.exactRecipient(to),
          let id = response.id, !id.isEmpty, id.utf8.count <= 256,
          id.rangeOfCharacter(from: .controlCharacters) == nil else { throw TextDelegate.uncertain }
    // The daemon may normalize a phone JID during registration warmup.
    return ["sent": true, "chat_id": to, "message_id": id, "store_warning": !(response.store_warning ?? "").isEmpty]
}
