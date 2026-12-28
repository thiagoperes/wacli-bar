import SwiftUI
import AVFAudio
import ImageIO

private let jade = Color(red: 0.008, green: 0.475, blue: 0.342)
private let mint = Color(red: 0.14, green: 0.81, blue: 0.58)

private struct MainButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background((configuration.isPressed ? jade.opacity(0.82) : jade).gradient, in: RoundedRectangle(cornerRadius: 11))
            .shadow(color: jade.opacity(0.15), radius: 3, y: 1)
            .contentShape(Rectangle())
    }
}

struct Panel: View {
    @ObservedObject var model: Model
    let close: () -> Void
    @Environment(\.colorScheme) var scheme
    @FocusState private var focused: Bool

    private var accent: Color { scheme == .light ? jade : mint }
    private var dot: Color {
        if model.online && !model.stopping { return mint }
        if model.job != nil || model.issue != nil { return .orange }
        return .secondary
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.confirmLogout {
                unlinkPrompt
            } else if model.job == .logout || model.stopping {
                progress(model.stopping ? "Stopping…" : "Unlinking…")
            } else if model.linked {
                if let message = model.selected {
                    MessageDetail(message: message, accent: accent) { model.selected = nil }
                        .id(message.id)
                }
                else { archive }
            } else if model.job == .pair {
                pairing
            } else {
                welcome
            }
            Divider()
            footer
        }
        .frame(width: 350)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            ZStack {
                Color(nsColor: .windowBackgroundColor).opacity(0.94)
                LinearGradient(colors: [mint.opacity(scheme == .light ? 0.095 : 0.06), .clear],
                               startPoint: .top, endPoint: .center)
            }.ignoresSafeArea()
        }
        .tint(accent)
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            model.refresh(periodic: true)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: Mark.image(26))
                .accessibilityHidden(true)
            Text("Wacli Bar").font(.system(size: 15, weight: .semibold))
            Spacer()
            HStack(spacing: 5) {
                Circle().fill(dot).frame(width: 7, height: 7)
                Text(model.status).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            }
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 21, height: 21)
                    .background(Color.primary.opacity(0.065), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Close (Esc)").accessibilityLabel("Close")
            .padding(.leading, 5)
        }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Devices().padding(.top, 6).padding(.bottom, 13)
            Text(model.resetNeeded ? "Link expired" : "Link WhatsApp")
                .font(.system(size: 22, weight: .bold, design: .rounded))
            Text(model.resetNeeded ? "WhatsApp ended this session. Reset the old link before pairing again." :
                 "Sync and search your messages right from the menu bar.")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .lineSpacing(2).multilineTextAlignment(.center)
                .frame(width: 268).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6).padding(.bottom, 19)
            notice
            if model.resetNeeded {
                Button("Reset Link…") { model.confirmLogout = true }.buttonStyle(MainButton())
            } else {
                Button { model.run(.pair) } label: {
                    Label("Show QR Code", systemImage: "qrcode")
                }.buttonStyle(MainButton()).disabled(model.checking || model.job != nil)
            }
            Label("Message history stays on this Mac", systemImage: "internaldrive")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.top, 12)
        }.padding(.horizontal, 24).padding(.bottom, 19)
    }

    private var pairing: some View {
        VStack(spacing: 12) {
            Text("Scan to link").font(.system(size: 20, weight: .bold, design: .rounded))
            ZStack {
                RoundedRectangle(cornerRadius: 15).fill(.white)
                    .shadow(color: .black.opacity(0.07), radius: 5, y: 2)
                if let qr = model.qr {
                    Image(decorative: qr, scale: 1).interpolation(.none).resizable()
                        .frame(width: 197, height: 197)
                } else {
                    ProgressView().controlSize(.small).environment(\.colorScheme, .light)
                }
            }.frame(width: 225, height: 225)
             .accessibilityElement(children: .ignore)
             .accessibilityLabel(model.qr == nil ? "Requesting QR code" : "Pairing QR code")
            Text("On your phone, open WhatsApp and go to **Linked Devices → Link a Device**.")
                .font(.system(size: 13)).multilineTextAlignment(.center)
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .frame(width: 270)
            notice
            Button("Cancel") { model.stop() }.controlSize(.large)
        }.padding(.horizontal, 22).padding(.top, 5).padding(.bottom, 17)
    }

    @ViewBuilder private var notice: some View {
        if let message = model.issue {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                Text(message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10).background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            .padding(.bottom, 10)
        }
    }

    private func progress(_ title: String) -> some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(title).foregroundStyle(.secondary)
        }.frame(height: 215)
    }

    private var unlinkPrompt: some View {
        VStack(spacing: 14) {
            Image(systemName: "link.badge.minus").font(.system(size: 36)).foregroundStyle(.secondary)
            Text(model.resetNeeded ? "Reset this link?" : "Unlink this Mac?").font(.title2.bold())
            Text("This removes the wacli session. Synced messages remain in ~/.wacli and may be visible after you link again.")
                .foregroundStyle(.secondary).lineSpacing(2).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { model.confirmLogout = false; model.refresh() }
                Button(model.resetNeeded ? "Reset Link" : "Unlink", role: .destructive) { model.unlink() }
            }.controlSize(.large).padding(.top, 5)
        }.padding(.horizontal, 25).padding(.vertical, 23)
    }

    private var archive: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    if model.job == nil { model.run(.sync) }
                    else { model.stop() }
                } label: {
                    Label(model.job == nil ? "Start Sync" : "Pause Sync", systemImage: model.job == nil ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(jade).controlSize(.large)
                .disabled(model.checking)
                Menu {
                    Button("Show Data Folder in Finder") { NSWorkspace.shared.open(model.client.store) }
                    Divider()
                    Button("Unlink This Mac…") { model.confirmLogout = true }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 17))
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                 .frame(width: 30, height: 30).help("Account options")
            }.padding(.bottom, 12)
            notice
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(model.filter == .all ? "Search synced messages" : "Search captions and filenames", text: $model.query).textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { model.refresh() }
                if !model.query.isEmpty {
                    Button { model.query = ""; focused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }.padding(9).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
            Picker("Show",selection:$model.filter) {
                ForEach(MessageFilter.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().padding(.top,10)
            HStack {
                Text(model.query.isEmpty ? (model.filter == .all ? "Recent messages" : "Recent " + model.filter.rawValue.lowercased()) : "Search results")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if model.searching { ProgressView().controlSize(.mini) }
                else {
                    Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).accessibilityLabel("Refresh messages").help("Refresh messages")
                }
            }.foregroundStyle(.secondary).frame(height: 34)
            Group {
                if model.searchFailed {
                    empty("exclamationmark.circle", "Couldn’t load messages", "Refresh to try again.")
                } else if model.messages.isEmpty {
                    if model.searching { Color.clear }
                    else if model.filter != .all {
                        empty("paperclip", "No matching attachments", model.query.isEmpty ? "Try another category or start sync." : "Try another caption or filename.")
                    } else if model.query.isEmpty {
                        empty("bubble.left.and.bubble.right", "No messages yet",
                              model.job == nil ? "Start sync to fetch messages." : "Synced messages will appear here.")
                    } else { empty("magnifyingglass", "No matching messages", "Try another word or phrase.") }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(model.messages) { message in
                                Button { model.selected = message } label: {
                                    MessageRow(message: message, accent: accent)
                                }.buttonStyle(.plain)
                                Divider().padding(.leading, 42)
                            }
                        }
                    }.id(model.filter.rawValue+model.query)
                }
            }.frame(maxWidth: .infinity, minHeight: 237, maxHeight: 237)
        }.padding(.horizontal, 16).padding(.top, 3).padding(.bottom, 8)
    }

    private func empty(_ symbol: String, _ title: String, _ hint: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(hint).foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button {
                close()
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.whatsapp.WhatsApp") {
                    NSWorkspace.shared.openApplication(at: url, configuration: .init())
                } else if let url = URL(string: "https://web.whatsapp.com/") { NSWorkspace.shared.open(url) }
            } label: {
                HStack(spacing: 5) {
                    Text("WhatsApp").fixedSize()
                    Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                }
            }.help("Open WhatsApp").accessibilityLabel("Open WhatsApp")
            Spacer()
            Button {
                close()
                model.onSetup?()
            } label: {
                Label("MCP Setup",systemImage:"powerplug").foregroundStyle(accent)
            }.help("Set up local AI clients").accessibilityLabel("MCP Setup")
            Spacer()
            Button { NSApp.terminate(nil) } label: {
                HStack(spacing: 6) {
                    Text("Quit")
                    Text("⌘Q").foregroundStyle(.tertiary)
                }
            }.help("Quit Wacli Bar and stop syncing")
        }
        .font(.system(size: 12.5, weight: .medium)).buttonStyle(.plain).foregroundStyle(.secondary)
        .padding(.horizontal, 18).frame(height: 42)
    }
}

private struct MessageRow: View {
    let message: Message
    let accent: Color
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            Text(String(message.name.prefix(1)).uppercased())
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .frame(width: 32, height: 32)
                .foregroundStyle(accent).background(accent.opacity(0.1), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(message.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let date = message.date {
                        Text(Calendar.current.isDateInToday(date)
                             ? date.formatted(date: .omitted, time: .shortened)
                             : date.formatted(.dateTime.month(.abbreviated).day()))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 4) {
                    if let file = message.attachment {
                        Label(file.name, systemImage: file.icon)
                            .foregroundStyle(accent).fontWeight(.medium).fixedSize()
                        let hint = message.rowHint
                        if !hint.isEmpty { Text("·"); Text(verbatim: hint) }
                    } else {
                        Text(verbatim: (message.author.isEmpty ? "" : message.author + " · ") + message.body)
                    }
                }.lineLimit(1).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4).frame(height: 56)
        .background(hovered ? accent.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle()).onHover { hovered = $0 }
    }
}

// The list uses only metadata already present in the search results. The
// attachment reader is created when a specific message is opened.
private enum AttachmentKind {
    case image, sticker, video, gif, audio, pdf, document, unsupported
    var name: String {
        switch self {
        case .image: "Photo"
        case .sticker: "Sticker"
        case .video: "Video"
        case .gif: "GIF"
        case .audio: "Audio"
        case .pdf: "PDF"
        case .document, .unsupported: "File"
        }
    }
    var icon: String {
        switch self {
        case .image: "photo"
        case .sticker: "face.smiling"
        case .video: "video"
        case .gif: "play.rectangle"
        case .audio: "waveform"
        case .pdf: "doc.richtext"
        case .document, .unsupported: "doc"
        }
    }
}

private extension Message {
    var attachment: AttachmentKind? {
        guard !Revoked else { return nil }
        switch MediaType.lowercased() {
        case "image": return .image
        case "sticker": return .sticker
        case "video": return .video
        case "gif": return .gif
        case "audio": return .audio
        case "document":
            switch (Filename as NSString).pathExtension.lowercased() {
            case "pdf": return .pdf
            case "mp3", "m4a", "aac", "wav", "flac", "amr", "opus", "ogg": return .audio
            case "mov", "mp4", "3gp": return .video
            case "gif": return .gif
            case "jpg", "jpeg", "png", "heic", "webp", "heif", "tiff", "bmp": return .image
            case "doc", "docx", "xls", "xlsx", "ppt", "pptx", "zip", "rar", "exe", "dmg", "pkg": return .unsupported
            default: return .document
            }
        default: return nil
        }
    }
    var caption: String {
        guard !Revoked else { return "" }
        if !MediaCaption.isEmpty { return MediaCaption }
        if !Text.isEmpty && Text != Filename && Text != "Sent " + MediaType { return Text }
        return ""
    }
    var rowHint: String {
        [author, caption.isEmpty ? Filename : caption].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private struct AttachmentContent {
    let image: CGImage?
    let audio: AVAudioPlayer?
    let original: Data
    let mime: String
    let text: String
    let truncated: Bool
    let page: Int
    let pages: Int
    let start: Int
    let duration: Int
    let next: Int?
    let note: String?

    // Decode and downsample on the worker thread, never the main actor.
    init(metadata: Object, block: Object?, original: Data) throws {
        self.original = original
        mime = metadata["mime_type"] as? String ?? "application/octet-stream"
        func number(_ key: String) -> Int? { (metadata[key] as? NSNumber)?.intValue }
        page = number("page") ?? 1
        pages = number("pages") ?? 1
        start = number("start_seconds") ?? 0
        duration = number("duration_seconds") ?? 0
        next = number("next_start_seconds")
        let raw = metadata["text"] as? String ?? ""
        text = String(raw.prefix(12_000))
        truncated = metadata["truncated"] as? Bool == true || text != raw
        note = metadata["notice"] as? String
        var decodedImage: CGImage?
        var player: AVAudioPlayer?
        if let block, let encoded = block["data"] as? String, let bytes = Data(base64Encoded: encoded) {
            switch block["type"] as? String {
            case "audio":
                player = try? AVAudioPlayer(data: bytes)
            case "image":
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2400
                ]
                if let source = CGImageSourceCreateWithData(bytes as CFData, nil) {
                    decodedImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                }
            default: break
            }
        }
        guard decodedImage != nil || player != nil || !text.isEmpty || note != nil else {
            throw Failure(note ?? "This attachment has no preview available.")
        }
        image = decodedImage
        audio = player
    }
}

// Set the deadline before dispatch. Shared state after dispatch is limited
// to RequestState’s synchronized cancellation flag.
private final class PreviewRequest: @unchecked Sendable {
    let token = RequestState()
    init() { token.deadline = DispatchTime.now().uptimeNanoseconds + 120_000_000_000 }
}

@MainActor private final class AttachmentReader: ObservableObject {
    @Published private(set) var result: AttachmentContent?
    @Published private(set) var issue: String?
    @Published private(set) var page = 1
    @Published private(set) var offsets = [0]
    private var request: PreviewRequest?
    @Published private(set) var copying = false
    @Published private(set) var copyStatus: String?
    private var copyToken: PreviewRequest?

    func copyFile(_ message:Message) {
        guard !copying else { return }
        let job = PreviewRequest()
        copyToken = job
        copying = true
        copyStatus = nil
        let data = result?.original, mime = result?.mime
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let url:URL?
            if let data, let mime {
                url = try? MediaFiles.expose(data,mime:mime,profile:nil,token:job.token)
            } else {
                let args:Object = ["chat_id":message.ChatJID,"message_id":message.MsgID,"mode":"file"]
                let item = try? Media.read(args,token:job.token)
                url = (item?.metadata["local_path"] as? String).map { URL(fileURLWithPath:$0) }
            }
            DispatchQueue.main.async {
                guard let self, self.copyToken === job, !job.token.cancelled else {
                    if let url { try? FileManager.default.removeItem(at:url) }
                    return
                }
                self.copying = false
                if let url {
                    let pasteboard = NSPasteboard.general
                    pasteboard.prepareForNewContents(with:.currentHostOnly)
                    self.copyStatus = pasteboard.writeObjects([url as NSURL]) ? "Copied" : "Retry copy"
                } else { self.copyStatus = "Retry copy" }
                DispatchQueue.main.asyncAfter(deadline:.now()+2.5) { [weak self] in
                    if self?.copyToken === job { self?.copyStatus = nil }
                }
            }
        }
    }

    func stop() {
        copyToken?.token.cancel()
        copyToken = nil
        copying = false
        copyStatus = nil
        request?.token.cancel()
        request = nil
        result?.audio?.stop()
        result = nil
    }
    func cancel() {
        stop()
        issue = "Preview canceled."
    }
    func previous(_ message: Message) {
        if offsets.count > 1 { offsets.removeLast() }
        else { page = max(1, page - 1) }
        load(message)
    }
    func advance(_ message: Message) {
        if let result, let next = result.next, next > result.start { offsets.append(next) }
        else { page += 1 }
        load(message)
    }
    func load(_ message: Message) {
        guard let kind = message.attachment, kind != .unsupported else { return }
        stop()
        issue = nil
        let job = PreviewRequest()
        request = job
        let position = offsets.last ?? 0, pageNumber = page
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let token = job.token
            guard !token.cancelled else { return }
            let response = Result {
                var args: Object = ["chat_id": message.ChatJID, "message_id": message.MsgID]
                if position > 0 { args["start_seconds"] = position }
                if pageNumber > 1 { args["page"] = pageNumber }
                let (metadata,block,original) = try Media.display(args,token:token)
                guard !token.cancelled else { throw CancellationError() }
                return try AttachmentContent(metadata:metadata,block:block,original:original)
            }
            DispatchQueue.main.async {
                guard let self, self.request === job, !job.token.cancelled else { return }
                self.request = nil
                switch response {
                case .success(let value): self.result = value
                case .failure(let error):
                    self.stop()
                    self.issue = (error as? Failure)?.message ?? "Couldn’t open this attachment."
                }
            }
        }
    }
}

private struct MessageDetail: View {
    let message: Message
    let accent: Color
    let back: () -> Void
    @StateObject private var reader = AttachmentReader()
    @State private var expanded = false
    @State private var copied: String?
    @State private var copyID = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button {
                    if expanded { expanded = false }
                    else { reader.stop(); back() }
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }.buttonStyle(.plain).foregroundStyle(accent)
                Spacer()
                if let kind = message.attachment {
                    Label(kind.name, systemImage: kind.icon).foregroundStyle(.secondary)
                        .font(.system(size: 12, weight: .medium))
                    if reader.result != nil || kind == .unsupported || reader.issue != nil {
                        Button { reader.copyFile(message) } label: {
                            Label(reader.copyStatus ?? (reader.copying ? "Copying…" : "Copy File"),
                                  systemImage:reader.copyStatus == "Copied" ? "checkmark" : "doc.on.doc")
                        }.controlSize(.small).disabled(reader.copying)
                            .help("Copy the original file. Paste it within 15 minutes.")
                    }
                } else { copyButton(message.body, label: "message") }
            }.frame(height: 23)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: message.name).font(.title3.bold()).lineLimit(1)
                HStack(spacing: 6) {
                    if !message.author.isEmpty { Text(verbatim: message.author).lineLimit(1) }
                    if let date = message.date {
                        Text(date.formatted(date: .abbreviated, time: .shortened)).fixedSize()
                    }
                }.foregroundStyle(.secondary).font(.system(size: 12))
            }
            if let kind = message.attachment {
                Group {
                    if expanded, let image = reader.result?.image {
                        AttachmentZoom(image: image) { expanded = false }
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 10) {
                                if !message.Filename.isEmpty {
                                    Text(verbatim: String(message.Filename.prefix(512)))
                                        .font(.system(size: 12, weight: .medium))
                                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                                preview(kind)
                                if !message.caption.isEmpty { textBlock("Caption", message.caption) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.id("\(reader.page)-\(reader.offsets.last ?? 0)")
                    }
                }.frame(height: 307)
            } else {
                ScrollView {
                    Text(verbatim: message.body).font(.system(size: 14)).lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }.frame(height: 252)
            }
        }.padding(.horizontal, 18).padding(.top, 5).padding(.bottom, 14)
         .onAppear { reader.load(message) }
         .onDisappear { reader.stop() }
    }

    private func copyButton(_ text: String, label: String) -> some View {
        let done = copied == label
        return Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = label
            copyID += 1
            let id = copyID
            DispatchQueue.main.asyncAfter(deadline: .now()+1.6) {
                if copyID == id { copied = nil }
            }
        } label: {
            Label(done ? "Copied" : "Copy", systemImage: done ? "checkmark" : "doc.on.doc")
        }.controlSize(.small).accessibilityLabel("Copy " + label).help("Copy " + label)
    }

    private func textBlock(_ label: String, _ value: String, truncated: Bool = false) -> some View {
        let excerpt = String(value.prefix(12_000))
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                copyButton(excerpt, label: label)
            }
            Text(verbatim: excerpt).font(.system(size: 13)).lineSpacing(2.5).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if truncated || excerpt != value {
                Text("Showing a partial preview.").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(11).background(accent.opacity(0.075), in: RoundedRectangle(cornerRadius: 11))
    }

    @ViewBuilder private func preview(_ kind: AttachmentKind) -> some View {
        if kind == .unsupported {
            Text("No preview for this file type. Copy the original file to use it in another app.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if let result = reader.result {
            if let image = result.image {
                Button { expanded = true } label: {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .frame(maxWidth: .infinity).frame(height: result.pages > 1 ? 173 : 193)
                        .background(Color.primary.opacity(0.05))
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 12, weight: .semibold))
                                .frame(width: 29, height: 29).background(.regularMaterial, in: Circle()).padding(8)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 11)).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Expand and zoom").accessibilityLabel("Expand preview")
                if kind == .video || kind == .gif {
                    Label("Still frame", systemImage: "film").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let player = result.audio {
                VoiceClip(player: player, accent: accent).id(reader.offsets.last)
            }
            if result.pages > 1 || result.next != nil || reader.offsets.count > 1 {
                pager(result)
            }
            if !result.text.isEmpty {
                textBlock("Document text",
                          result.text, truncated: result.truncated)
            } else if let note = result.note {
                Text(verbatim: String(note.prefix(300))).foregroundStyle(.secondary)
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        } else if let issue = reader.issue {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle").font(.title2).foregroundStyle(.secondary)
                Text(verbatim: String(issue.prefix(400))).font(.system(size: 13)).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if reader.page > 1 || reader.offsets.count > 1 {
                        Button("Previous") { reader.previous(message) }
                    }
                    Button("Retry") { reader.load(message) }
                }
            }.padding(14).frame(maxWidth: .infinity, minHeight: 150)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 11))
        } else {
            VStack(spacing: 11) {
                ProgressView().controlSize(.small)
                Text(kind == .audio ? "Preparing audio…" : "Loading preview…")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                Button("Cancel") { reader.cancel() }.controlSize(.small)
            }.frame(maxWidth: .infinity, minHeight: 170)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 11))
        }
    }

    private func pager(_ item: AttachmentContent) -> some View {
        let segments = message.attachment == .audio
        let end = item.next ?? (item.duration > item.start ? item.duration : item.start + Int(ceil(item.audio?.duration ?? 0)))
        return HStack {
            Button { copied = nil; reader.previous(message) } label: { Image(systemName: "chevron.left") }
                .disabled(segments ? reader.offsets.count < 2 : item.page <= 1)
                .accessibilityLabel(segments ? "Previous audio segment" : "Previous page")
            Spacer()
            Text(segments ? "\(clipTime(item.start)) – \(clipTime(end))" : "Page \(item.page) of \(item.pages)")
                .monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            Button { copied = nil; reader.advance(message) } label: { Image(systemName: "chevron.right") }
                .disabled(segments ? (item.next ?? 0) <= item.start : item.page >= item.pages)
                .accessibilityLabel(segments ? "Next audio segment" : "Next page")
        }.controlSize(.regular)
    }
}

private func clipTime(_ seconds: Int) -> String {
    String(format: "%d:%02d", max(0, seconds) / 60, max(0, seconds) % 60)
}

private struct VoiceClip: View {
    let player: AVAudioPlayer
    let accent: Color
    @State private var position = 0.0
    @State private var playing = false
    @State private var playbackError = false

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 11) {
                Button {
                    if playing { player.pause(); playing = false }
                    else {
                        if position >= player.duration { player.currentTime = 0 }
                        playing = player.play()
                        playbackError = !playing
                    }
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .frame(width: 38, height: 38).foregroundStyle(.white).background(jade, in: Circle())
                }.buttonStyle(.plain).accessibilityLabel(playing ? "Pause audio" : "Play audio")
                VStack(spacing: 2) {
                    Slider(value: SwiftUI.Binding(get: { position }, set: { position = $0; player.currentTime = $0 }),
                           in: 0...max(0.01, player.duration))
                        .controlSize(.small).accessibilityLabel("Playback position")
                    HStack {
                        Text(clipTime(Int(position)))
                        Spacer()
                        Text(clipTime(Int(ceil(player.duration))))
                    }.font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if playbackError { Text("Audio playback is unavailable.").font(.caption) }
        }.padding(12).background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        .onReceive(Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()) { _ in
            guard playing else { return }
            position = player.currentTime
            if !player.isPlaying { playing = false; position = 0; player.currentTime = 0 }
        }
        .onDisappear { player.stop(); playing = false }
    }
}

private struct AttachmentZoom: View {
    let image: CGImage
    let close: () -> Void
    @State private var scale = 2.0
    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { proxy in
                let fitted = min(proxy.size.width / CGFloat(image.width), proxy.size.height / CGFloat(image.height))
                ScrollView([.horizontal, .vertical]) {
                    Image(decorative: image, scale: 1).resizable()
                        .frame(width: CGFloat(image.width) * fitted * scale, height: CGFloat(image.height) * fitted * scale)
                        .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
                }
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            HStack(spacing: 9) {
                Image(systemName: "minus.magnifyingglass")
                Slider(value: $scale, in: 1...5).controlSize(.small).accessibilityLabel("Magnification")
                Image(systemName: "plus.magnifyingglass")
                Button("Done", action: close)
            }
        }
    }
}
