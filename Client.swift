import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins

struct Status: Decodable {
    let authenticated: Bool
}

enum MessageFilter: String, CaseIterable {
    case all = "All", image = "Photos", audio = "Audio", video = "Videos", document = "Files"
    var kind: String {
        switch self {
        case .all: "any"
        case .image: "image"
        case .audio: "audio"
        case .video: "video"
        case .document: "document"
        }
    }
}

struct Page: Decodable {
    let messages: [Message]?
}

struct Message: Decodable, Identifiable, Equatable {
    let ChatJID, MsgID, ChatName, SenderName, Timestamp: String
    let FromMe: Bool
    let DisplayText, Text, MediaType, MediaCaption, Filename: String
    let Revoked: Bool
    var id: String { ChatJID + "/" + MsgID }

    var name: String {
        if !ChatName.isEmpty { return ChatName }
        if !FromMe && !SenderName.isEmpty { return SenderName }
        return String(ChatJID.prefix { $0 != "@" })
    }

    var body: String {
        if Revoked { return "Message deleted" }
        return [DisplayText, Text, MediaCaption, Filename, MediaType.capitalized]
            .first { !$0.isEmpty } ?? "Attachment"
    }

    var author: String {
        if FromMe { return "You" }
        return SenderName == name ? "" : SenderName
    }

    var date: Date? {
        (try? Date(Timestamp, strategy: .iso8601)) ??
        (try? Date(Timestamp, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }
}

private struct Response<T: Decodable>: Decodable {
    let data: T
}

struct Event: Decodable {
    struct Details: Decodable {
        let code: String?
        let message: String?
    }
    let event: String
    let data: Details?
}

enum ClientError: Error { case failed }

struct Client {
    let executable: URL
    let store: URL

    static var installed: Client {
        Client(executable: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/wacli"),
               store: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".wacli"))
    }

    // A brand new Mac has no account to inspect. Never start a helper
    // just to discover that the wacli session database does not exist.
    var sessionMissing: Bool {
        var info = stat()
        return lstat(store.appendingPathComponent("session.db").path,&info) != 0 && errno == ENOENT
    }

    private func process(_ args: [String]) -> Process {
        let p = Process()
        p.executableURL = executable
        p.currentDirectoryURL = URL(fileURLWithPath:"/",isDirectory:true)
        p.arguments = ["--store", store.path] + args
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("WACLI_") }
        env["WACLI_DEVICE_LABEL"] = "Wacli Bar"
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        return p
    }

    // Always use the read-only CLI for status, recent messages and searches.
    func read<T: Decodable>(_ type: T.Type, _ args: [String]) async throws -> T {
        try await Task.detached(priority: .userInitiated) {
            let p = process(["--read-only", "--json", "--timeout", "8s"] + args)
            let pipe = Pipe()
            p.standardOutput = pipe
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw ClientError.failed }
            return try JSONDecoder().decode(Response<T>.self, from: data).data
        }.value
    }

    func messages(_ query: String, filter:MessageFilter = .all) async throws -> [Message] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if filter != .all {
            return try await Task.detached(priority:.userInitiated) {
                let db = Archive(url:store.appendingPathComponent("wacli.db"))
                var args:Object = ["limit":50,"media_type":filter.kind]
                if !q.isEmpty { args["query"] = q }
                let result = try db.call("list_attachments",args,RequestState())
                return (result["attachments"] as? [Object] ?? []).compactMap { row -> Message? in
                    guard let jid = row["chat_id"] as? String, let id = row["message_id"] as? String else { return nil }
                    func field(_ key:String) -> String { row[key] as? String ?? "" }
                    return Message(ChatJID:jid,MsgID:id,ChatName:field("chat_name"),SenderName:field("sender"),
                        Timestamp:field("sent_at"),FromMe:row["from_me"] as? Bool ?? false,
                        DisplayText:"",Text:"",MediaType:field("media_type"),MediaCaption:field("caption"),
                        Filename:field("filename"),Revoked:false)
                }
            }.value
        }
        let args = q.isEmpty ? ["list", "--limit", "35"] : ["search", "--limit", "50", "--", q]
        return try await read(Page.self, ["messages"] + args).messages ?? []
    }

    // Decode the stderr event stream in memory. Never print or persist pairing codes.
    @MainActor
    func start(_ args: [String], event: @escaping @MainActor (Event) -> Void,
               finished: @escaping @MainActor (Int32) -> Void) throws -> Process {
        let p = process(["--events"] + args)
        let pipe = Pipe()
        p.standardError = pipe
        try p.run()
        DispatchQueue.global(qos: .utility).async {
            let input = pipe.fileHandleForReading
            let decoder = JSONDecoder()
            var pending = Data()
            while true {
                let part = input.availableData
                if part.isEmpty { break }
                pending.append(part)
                while let index = pending.firstIndex(of: 10) {
                    if let item = try? decoder.decode(Event.self, from: pending[..<index]) {
                        DispatchQueue.main.async { event(item) }
                    }
                    pending.removeSubrange(...index)
                }
                if pending.count > 1_048_576 { pending.removeAll() }
            }
            p.waitUntilExit()
            DispatchQueue.main.async { finished(p.terminationStatus) }
        }
        return p
    }
}

func qrImage(_ code: String) -> CGImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(code.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    let large = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
    return CIContext(options: [.cacheIntermediates: false]).createCGImage(large, from: large.extent)
}
