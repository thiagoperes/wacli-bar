import Foundation
import Darwin

// Only publish files whose bytes match the selected, visible archive record.
// Generate both the basename and suffix locally. Never accept a path or use a
// sender-controlled filename. These are private, short-lived copies.
enum MediaFiles {
    private static let lifetime:TimeInterval = 15 * 60
    private static let maxCache:Int64 = 256 * 1024 * 1024
    private static var folder:URL {
        Access.local.home.appendingPathComponent("Library/Caches/local.waclibar.menu/Attachments",isDirectory:true)
    }
    private static let suffix = [
        "audio/ogg":"ogg","audio/flac":"flac","audio/wav":"wav","audio/amr":"amr","audio/webm":"webm",
        "audio/mp4":"m4a","audio/mpeg":"mp3","audio/aac":"aac","image/jpeg":"jpg","image/png":"png",
        "image/gif":"gif","image/heic":"heic","image/heif":"heif","image/webp":"webp","image/tiff":"tiff",
        "image/bmp":"bmp","video/mp4":"mp4","video/quicktime":"mov","application/pdf":"pdf",
        "text/plain":"txt","application/json":"json","text/csv":"csv"
    ]
    private static let error = Failure("Couldn’t prepare this file. Check free space or try inline mode.")
    private static func withFolder<T>(create:Bool,_ body:(URL) throws -> T) throws -> T {
        let root = folder
        if create {
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        }
        let fd = open(root.path,O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw error }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd,&st) == 0, st.st_uid == geteuid(), st.st_mode & 0o077 == 0, flock(fd,LOCK_EX) == 0 else { throw error }
        return try body(root)
    }
    private static func sweep(_ root:URL, revoke:Desktop? = nil) throws -> Int64 {
        var size:Int64 = 0
        let now = Date()
        for file in try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil) {
            let name = file.lastPathComponent
            guard name.hasPrefix("wa-"), name.count < 90 else { continue }
            var st = stat()
            guard lstat(file.path,&st) == 0, st.st_uid == geteuid(), st.st_mode & S_IFMT == S_IFREG else { continue }
            let expired = now.timeIntervalSince1970 - Double(st.st_birthtimespec.tv_sec) >= lifetime
            if expired || revoke.map({ name.hasPrefix("wa-" + $0.rawValue + "-") }) == true {
                if unlink(file.path) == 0 { continue }
            }
            size += st.st_size
        }
        return size
    }
    static func clean(revoke:Desktop? = nil) {
        _ = try? withFolder(create:false) { try sweep($0,revoke:revoke) }
    }
    static func expose(_ data:Data,mime:String,profile:Desktop?,token:RequestState) throws -> URL {
        try withFolder(create:true) { root in
            guard try sweep(root) <= maxCache - Int64(data.count) else {
                throw Failure("The temporary attachment folder is full. Wait for older files to expire.")
            }
            let prefix = "wa-" + (profile?.rawValue ?? "local") + "-"
            let file = root.appendingPathComponent(prefix + UUID().uuidString + "." + (suffix[mime] ?? "bin"))
            let fd = open(file.path,O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW,0o600)
            guard fd >= 0 else { throw error }
            var confirmed = false
            defer {
                close(fd)
                if !confirmed { unlink(file.path) }
            }
            try FileHandle(fileDescriptor:fd,closeOnDealloc:false).write(contentsOf:data)
            // Treat shared files as downloads even if wacli served them from its cache.
            try (file as NSURL).setResourceValue(["LSQuarantineType":"LSQuarantineTypeOtherDownload",
                "LSQuarantineAgentName":"Wacli Bar","LSQuarantineTimeStamp":Date()],forKey:.quarantinePropertiesKey)
            guard !token.cancelled else { throw Failure("Attachment access stopped.") }
            confirmed = true
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+lifetime) { unlink(file.path) }
            return file
        }
    }
    static func delivery(_ data:Data,mime:String,profile:Desktop?,inline:Bool,token:RequestState,
                         metadata:inout Object) throws -> Object {
        let name = "attachment." + (suffix[mime] ?? "bin")
        if inline {
            guard data.count <= 3 * 1024 * 1024 else { throw Failure("This file exceeds 3 MiB. Use mode file for a local copy.") }
            let value = data.base64EncodedString()
            if mime.hasPrefix("audio/") || mime.hasPrefix("image/") {
                return ["type":mime.hasPrefix("audio/") ? "audio" : "image","mimeType":mime,"data":value]
            }
            return ["type":"resource","resource":["uri":"wacli-attachment://original/" + UUID().uuidString + "/" + name,
                                                  "blob":value,"mimeType":mime]]
        }
        let file = try expose(data,mime:mime,profile:profile,token:token)
        metadata["local_path"] = file.path
        metadata["file_uri"] = file.absoluteString
        metadata["expires_at"] = Date().addingTimeInterval(lifetime).ISO8601Format()
        return ["type":"resource_link","name":name,"uri":file.absoluteString,"mimeType":mime,"size":data.count]
    }
}
