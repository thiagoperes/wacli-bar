import Foundation
import Darwin
import MachO
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import PDFKit
import AVFoundation

enum Media {
    private static let maximum = 24 * 1024 * 1024
    private static let edge = 1440
    private static let unavailable = Failure("Couldn’t retrieve and verify this attachment. It may have expired or be unavailable. No phone recovery was requested.")
    private static let unsupported = Failure("Unsupported or damaged attachment. Use an image, PDF, UTF-8 text file, voice note or supported video.")
    private static let wrongMode = Failure("This mode is unavailable for that attachment. Use mode file to retrieve the original.")

    static func read(_ args:Object, token:RequestState, profile:Desktop? = nil) throws -> (metadata:Object, block:Object?) {
        guard ["file","inline","text","preview"].contains(args["mode"] as? String ?? "file") else { throw wrongMode }
        let (metadata,block,_) = try retrieve(args,token:token,profile:profile)
        return (metadata,block)
    }
    #if LOCAL_HTTP
    static func display(_ args:Object,token:RequestState) throws -> (Object,Object?,Data) {
        var parameters = args
        parameters["mode"] = "display"
        return try retrieve(parameters,token:token,profile:nil)
    }
    #endif

    private static func check(_ token:RequestState) throws {
        if token.cancelled { throw Failure("Attachment request cancelled.") }
    }

    private static func executable() throws -> URL {
        #if MCP_TEST
        return Access.local.home.appendingPathComponent("wacli")
        #elseif LOCAL_HTTP
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/wacli")
        #else
        var size:UInt32 = 0
        _ = _NSGetExecutablePath(nil,&size)
        var path = [CChar](repeating:0,count:Int(size))
        guard size > 0, _NSGetExecutablePath(&path,&size) == 0 else { throw unavailable }
        return URL(fileURLWithPath:String(cString:path)).resolvingSymlinksInPath()
            .deletingLastPathComponent().appendingPathComponent("wacli")
        #endif
    }

    private static func download(_ chat:String,_ id:String,_ url:URL,_ item:Archive.Attachment,_ token:RequestState) throws -> Data {
        let p = Process()
        p.executableURL = try executable()
        p.arguments = ["--store",Access.local.database.deletingLastPathComponent().path,"--read-only","--timeout","20s",
                       "media","download","--chat",chat,"--id",id,"--max-size-mb","24","--output",url.path]
        p.currentDirectoryURL = url.deletingLastPathComponent()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        #if !MCP_TEST
        p.environment = ["HOME":Access.local.home.path,"PATH":"/usr/bin:/bin","TMPDIR":url.deletingLastPathComponent().path]
        #endif
        try check(token)
        let deadline = ContinuousClock.now.advanced(by:.seconds(22))
        do { try p.run() } catch { throw unavailable }
        defer {
            if p.isRunning { kill(p.processIdentifier,SIGKILL) }
            p.waitUntilExit()
        }
        while p.isRunning {
            try check(token)
            guard ContinuousClock.now < deadline else { throw Failure("Attachment download timed out.") }
            Thread.sleep(forTimeInterval:0.025)
        }
        try check(token)
        guard p.terminationReason == .exit, p.terminationStatus == 0 else { throw unavailable }
        let fd = open(url.path,O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw unavailable }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_uid == geteuid(), info.st_nlink == 1, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= maximum, item.length == 0 || item.length == info.st_size,
              let data = try? file.read(upToCount:Int(info.st_size)+1), data.count == info.st_size,
              SHA256.hash(data:data).map({String(format:"%02X",$0)}).joined() == item.digest else { throw unavailable }
        return data
    }

    private static func retrieve(_ args:Object,token:RequestState,profile:Desktop?) throws -> (Object,Object?,Data) {
        try check(token)
        guard let chat = args["chat_id"] as? String, let id = args["message_id"] as? String,
              [chat,id].allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 && !$0.hasPrefix("-") &&
                  $0.rangeOfCharacter(from:.whitespacesAndNewlines.union(.controlCharacters)) == nil }) else {
            throw Failure("Use exact chat_id and message_id values from list_attachments.")
        }
        let archive = Archive(url:Access.local.database)
        let item = try archive.attachment(chat,id)
        guard item.length >= 0, item.length <= maximum else { throw Failure("Attachment exceeds the 24 MiB limit.") }
        let mode = args["mode"] as? String ?? "file"
        let page = args["page"] as? Int ?? 1, start = args["start_seconds"] as? Int ?? 0
        guard page > 0, start >= 0 else { throw Failure("Use a positive PDF page and nonnegative start_seconds.") }
        let audio = item.kind == "audio" || item.mime.hasPrefix("audio/")
        let movie = item.kind == "video" || item.mime.hasPrefix("video/")
        let original = mode == "file" || mode == "inline"
        guard !original || (start == 0 && page == 1) else {
            throw Failure("File and inline modes return the complete original. Omit start_seconds and page.")
        }
        guard !audio || original || mode == "display" else { throw wrongMode }
        guard start == 0 || (movie && mode == "preview") || (audio && mode == "display") else { throw Failure("start_seconds selects a video preview.") }
        guard page == 1 || item.mime == "application/pdf" else { throw Failure("page applies only to PDFs.") }

        // All path components are generated locally. A message's filename, local
        // cache path and URL never become arguments, paths or model output.
        #if MCP_TEST
        let temporary = Access.local.home
        #else
        let temporary = FileManager.default.temporaryDirectory
        #endif
        let directory = temporary.appendingPathComponent("waclibar-\(UUID().uuidString)",isDirectory:true)
        guard mkdir(directory.path,0o700) == 0 else { throw unavailable }
        defer { try? FileManager.default.removeItem(at:directory) }
        let url = directory.appendingPathComponent("content")
        func typedURL(_ suffix:String) throws -> URL {
            let typed = url.appendingPathExtension(suffix)
            guard rename(url.path,typed.path) == 0 else { throw unavailable }
            return typed
        }
        let data = try download(chat,id,url,item,token)
        try check(token)
        var result:Object = ["chat_id":chat,"message_id":id,"media_type":item.kind,"bytes":data.count,"truncated":false]
        var block:Object?
        let isoMedia = data.count >= 12 && data[4..<8].elementsEqual("ftyp".utf8)
        if original {
            let mime = originalType(data,kind:item.kind,declared:item.mime,isoMedia:isoMedia)
            result["mime_type"] = mime
            try check(token)
            guard try archive.attachment(chat,id) == item else { throw Failure("The attachment changed during retrieval.") }
            block = try MediaFiles.delivery(data,mime:mime,profile:profile,inline:mode == "inline",token:token,metadata:&result)
        } else if audio {
            #if LOCAL_HTTP
            let (mime,suffix) = try audioFormat(data,isoMedia)
            result["mime_type"] = mime
            do {
                let (metadata,content) = try MediaAudio.playback(typedURL(suffix),start:start,token:token)
                result.merge(metadata) { _, value in value }
                block = content
            } catch where !token.cancelled {
                result["notice"] = "Playback isn’t available. Copy the original file to use it in another app."
            }
            #else
            throw wrongMode
            #endif
        } else if item.kind == "document", item.mime.range(
            of:#"\A(?:text/[a-z0-9][a-z0-9.+_-]{0,62}|application/(?:json|xml|yaml))\z"#,options:.regularExpression) != nil {
            guard mode != "preview" else { throw wrongMode }
            guard !data.contains(0), let text = String(data:data,encoding:.utf8) else { throw unsupported }
            result["mime_type"] = item.mime
            setText(text,&result)
        } else {
            var image:CGImage?
            if data.starts(with:"%PDF-".utf8) {
                image = try pdf(data,page,mode,&result)
            } else if isoMedia && (movie || item.kind == "gif") {
                let quickTime = data[8..<12].elementsEqual("qt  ".utf8)
                result["mime_type"] = quickTime ? "video/quicktime" : "video/mp4"
                result["start_seconds"] = start
                image = try frame(typedURL(quickTime ? "mov" : "mp4"),start,token)
            } else {
                image = try thumbnail(data,&result)
            }
            if let image {
                try check(token)
                result["width"] = image.width
                result["height"] = image.height
                if mode == "text" { throw Failure("No embedded text. Use file or preview for the image.") }
                block = try jpeg(image)
            }
        }
        do {
            try check(token)
            guard try archive.attachment(chat,id) == item else { throw Failure("The attachment changed during retrieval.") }
            try check(token)
        } catch {
            if let path = result["local_path"] as? String { unlink(path) }
            throw error
        }
        return (result,block,data)
    }

    private static func originalType(_ data:Data,kind:String,declared:String,isoMedia:Bool) -> String {
        if kind == "audio" || declared.hasPrefix("audio/") {
            if let pair = try? audioFormat(data,isoMedia) { return pair.0 }
        }
        if data.starts(with:"%PDF-".utf8) { return "application/pdf" }
        if isoMedia && (kind == "video" || kind == "gif" || declared.hasPrefix("video/")) {
            return data[8..<12].elementsEqual("qt  ".utf8) ? "video/quicktime" : "video/mp4"
        }
        if let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
           let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
           [UTType.jpeg,.png,.gif,.webP,.heif,.heic,.tiff,.bmp].contains(type), let mime = type.preferredMIMEType {
            return mime
        }
        if ["text/plain","text/csv","application/json"].contains(declared), !data.contains(0),String(data:data,encoding:.utf8) != nil { return declared }
        return "application/octet-stream"
    }

    private static func audioFormat(_ data:Data,_ iso:Bool) throws -> (String,String) {
        guard data.count >= 12 else { throw unsupported }
        if data.starts(with:"OggS".utf8) { return ("audio/ogg","ogg") }
        if data.starts(with:"fLaC".utf8) { return ("audio/flac","flac") }
        if data.starts(with:"#!AMR".utf8) { return ("audio/amr","amr") }
        if data.starts(with:"RIFF".utf8) && data[8..<12].elementsEqual("WAVE".utf8) { return ("audio/wav","wav") }
        if data.starts(with:[0x1a,0x45,0xdf,0xa3]) { return ("audio/webm","webm") }
        if data[0] == 0xff && data[1] & 0xf6 == 0xf0 { return ("audio/aac","aac") }
        if data.starts(with:"ID3".utf8) || (data[0] == 0xff && data[1] & 0xe0 == 0xe0) { return ("audio/mpeg","mp3") }
        if iso { return ("audio/mp4","m4a") }
        throw unsupported
    }

    private static func setText(_ text:String,_ result:inout Object) {
        let size = 24000
        guard text.utf8.count > size else { result["text"] = text; return }
        let bytes = text.utf8
        var end = bytes.index(bytes.startIndex,offsetBy:size)
        while bytes[end] & 0xc0 == 0x80 { end = bytes.index(before:end) }
        result["text"] = String(decoding:bytes[..<end],as:UTF8.self)
        result["truncated"] = true
    }

    private static func thumbnail(_ data:Data,_ result:inout Object) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
              [UTType.jpeg,.png,.gif,.webP,.heif,.heic,.tiff,.bmp].contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 16384, h <= 16384, w*h <= 50_000_000 else { throw unsupported }
        guard let mime = type.preferredMIMEType else { throw unsupported }
        result["mime_type"] = mime
        let options:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:edge]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary),
              image.width <= edge, image.height <= edge else { throw unsupported }
        return image
    }

    private static func pdf(_ data:Data,_ number:Int,_ mode:String,_ result:inout Object) throws -> CGImage? {
        guard let doc = PDFDocument(data:data), !doc.isLocked, doc.pageCount > 0 else { throw Failure("PDF is locked or unreadable.") }
        guard number <= doc.pageCount, let page = doc.page(at:number-1), let ref = page.pageRef else {
            throw Failure("Page is out of range. This PDF has \(doc.pageCount) pages.")
        }
        result["mime_type"] = "application/pdf"
        result["page"] = number
        result["pages"] = doc.pageCount
        if mode != "preview", let raw = page.string, !raw.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            setText(raw,&result)
            if mode == "text" { return nil }
        }
        let bounds = ref.getBoxRect(.cropBox)
        var w = bounds.width, h = bounds.height
        if ref.rotationAngle % 180 != 0 { swap(&w,&h) }
        guard w.isFinite, h.isFinite, w >= 1, h >= 1, w <= 100000, h <= 100000 else { throw unsupported }
        let scale = CGFloat(edge) / max(w,h)
        let rect = CGRect(x:0,y:0,width:max(1,floor(w*scale)),height:max(1,floor(h*scale)))
        guard let ctx = CGContext(data:nil,width:Int(rect.width),height:Int(rect.height),bitsPerComponent:8,bytesPerRow:0,
                                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw unsupported }
        ctx.setFillColor(gray:1,alpha:1)
        ctx.fill(rect)
        ctx.concatenate(ref.getDrawingTransform(.cropBox,rect:rect,rotate:0,preserveAspectRatio:true))
        ctx.drawPDFPage(ref)
        guard let image = ctx.makeImage() else { throw unsupported }
        return image
    }

    private static func jpeg(_ image:CGImage) throws -> Object {
        for quality in [0.78,0.5,0.28] {
            let buffer = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(buffer,UTType.jpeg.identifier as CFString,1,nil) else { throw unsupported }
            CGImageDestinationAddImage(dest,image,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
            if CGImageDestinationFinalize(dest), buffer.length <= 1_000_000 {
                return ["type":"image","mimeType":"image/jpeg","data":buffer.base64EncodedString(options:[])]
            }
        }
        throw Failure("Preview is too large. Try mode text.")
    }

    private final class Frame: @unchecked Sendable {
        let ready = DispatchSemaphore(value:0)
        var image:CGImage?
    }
    private static func frame(_ url:URL,_ start:Int,_ token:RequestState) throws -> CGImage {
        let asset = AVURLAsset(url:url,options:[AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue])
        let generator = AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width:edge,height:edge)
        generator.requestedTimeToleranceBefore = CMTime(value:1,timescale:2)
        generator.requestedTimeToleranceAfter = CMTime(value:1,timescale:2)
        let frame = Frame()
        let deadline = ContinuousClock.now.advanced(by:.seconds(8))
        generator.generateCGImageAsynchronously(for:CMTime(value:Int64(start),timescale:1)) { image,_,_ in
            frame.image = image
            frame.ready.signal()
        }
        defer { generator.cancelAllCGImageGeneration() }
        while frame.ready.wait(timeout:.now()+0.05) == .timedOut {
            try check(token)
            guard ContinuousClock.now < deadline else { throw Failure("Video preview timed out.") }
        }
        guard let image = frame.image else { throw Failure("No video frame at that time. Try an earlier start_seconds.") }
        return image
    }
}
