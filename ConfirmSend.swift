import AppKit
import Darwin

private struct Preview: Decodable {
    let client: String
    let recipient: String
    let chat_id: String
    let text: String
    let group: Bool
}

// Only the normal mouse tracking path can authorize a send. Return, Space,
// performClick, accessibility actions and window dismissal cannot authorize it.
@MainActor private final class SendButton: NSButton {
    private(set) var trackingClick = false
    override var acceptsFirstResponder: Bool { false }
    override func mouseDown(with event: NSEvent) {
        guard event.type == .leftMouseDown, event.clickCount == 1, isEnabled,
              event.window === window, window?.isKeyWindow == true else { return }
        trackingClick = true
        defer { trackingClick = false }
        super.mouseDown(with: event)
    }
}

@main @MainActor
private final class ConfirmSend: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let preview: Preview
    private let parent: pid_t
    private let deadline: ContinuousClock.Instant
    private let send = SendButton()
    private let cancel = NSButton()
    private let countdown = NSTextField(labelWithString: "")
    private var window: NSWindow!
    private var monitor: Any?
    private var timer: Timer?
    private var unlockAt = ContinuousClock.now

    private init(_ preview: Preview, _ parent: pid_t, _ deadline: ContinuousClock.Instant) {
        self.preview = preview
        self.parent = parent
        self.deadline = deadline
        super.init()
    }

    static func main() {
        let parent = getppid()
        let deadline = ContinuousClock.now.advanced(by: .seconds(45))
        guard parent > 1, CommandLine.arguments.count == 1 else { exit(1) }
        signal(SIGPIPE, SIG_IGN)
        // Enforce the deadline even before EOF and while an AppKit tracking
        // loop, window drag or interrupted parent is blocking the main thread.
        let watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        watchdog.schedule(deadline: .now(), repeating: .milliseconds(200))
        watchdog.setEventHandler {
            if getppid() != parent || ContinuousClock.now >= deadline { exit(1) }
        }
        watchdog.resume()
        var bytes = Data()
        while true {
            let part = FileHandle.standardInput.availableData
            if part.isEmpty { break }
            guard bytes.count + part.count <= 1_048_576 else { exit(1) }
            bytes.append(part)
        }
        guard let input = try? JSONDecoder().decode(Preview.self, from: bytes),
              !input.recipient.isEmpty, !input.client.isEmpty, !input.chat_id.isEmpty,
              input.chat_id.utf8.allSatisfy({ (33...126).contains($0) }),
              !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              getppid() == parent, ContinuousClock.now < deadline else { exit(1) }
        let delegate = ConfirmSend(input, parent, deadline)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime((watchdog, delegate)) { app.run() }
        exit(1)
    }

    private func label(_ value: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular,
                       color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: value)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }

    // Use independent plain-text, selectable, wrapping views. Even an unusually
    // long group name cannot cover the separately rendered destination ID.
    private func plain(_ value: String, name: String, font: NSFont, padded: Bool = false) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 340, height: 20))
        view.isRichText = false
        view.importsGraphics = false
        view.isEditable = false
        view.isSelectable = true
        view.allowsUndo = false
        view.drawsBackground = false
        view.font = font
        view.textColor = .labelColor
        view.textContainerInset = padded ? NSSize(width: 13, height: 11) : .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: 340, height: CGFloat.greatestFiniteMagnitude)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.string = value
        view.setAccessibilityLabel(name)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        scroll.documentView = view
        return scroll
    }

    private func card() -> NSBox {
        let box = NSBox()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.borderWidth = 1
        box.cornerRadius = 11
        box.borderColor = .separatorColor
        box.fillColor = .textBackgroundColor
        box.contentViewMargins = .zero
        return box
    }

    private func destination() -> NSBox {
        let box = card()
        let area = box.contentView!
        var last: NSView?
        let rows: [(String,String,NSFont,CGFloat)] = [
            ("Client", preview.client, .systemFont(ofSize: 13), 20),
            (preview.group ? "Group" : "Recipient", preview.recipient, .systemFont(ofSize: 15, weight: .semibold), 25),
            ("Chat ID", preview.chat_id, .monospacedSystemFont(ofSize: 13, weight: .regular), 22)
        ]
        for (header, value, font, minHeight) in rows {
            let title = label(header, 12, .medium, color: .secondaryLabelColor)
            let field = plain(value, name: header, font: font)
            let size = (value as NSString).boundingRect(
                with: NSSize(width: 350, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font])
            let height = max(minHeight, min(58, ceil(size.height) + 4))
            area.addSubview(title)
            area.addSubview(field)
            NSLayoutConstraint.activate([
                title.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 14),
                title.firstBaselineAnchor.constraint(equalTo: field.topAnchor, constant: ceil(font.ascender) + 1),
                field.topAnchor.constraint(equalTo: last?.bottomAnchor ?? area.topAnchor, constant: last == nil ? 13 : 5),
                field.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 96),
                field.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -12),
                field.heightAnchor.constraint(equalToConstant: height)
            ])
            last = field
        }
        last?.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -10).isActive = true
        return box
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 558, height: 517),
                           styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window = win
        win.title = "Wacli Bar"
        win.delegate = self
        win.isReleasedWhenClosed = false
        win.isRestorable = false
        win.contentMinSize = NSSize(width: 510, height: 497)
        win.level = .floating
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let root = win.contentView!
        let mark = NSImageView()
        mark.translatesAutoresizingMaskIntoConstraints = false
        let symbol = preview.group ? "exclamationmark.triangle.fill" : "paperplane.circle.fill"
        mark.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        mark.symbolConfiguration = .init(pointSize: 34, weight: .medium)
        mark.contentTintColor = preview.group ? .systemOrange : .systemTeal
        let title = label(preview.group ? "Send to this WhatsApp group?" : "Send this WhatsApp message?", 20, .bold)
        let subtitle = label(preview.group ? "Everyone in this group will receive the message." :
                                "Check the recipient and exact message before sending.", 13, .regular,
                             color: preview.group ? .labelColor : .secondaryLabelColor)
        let details = destination()
        let heading = label("Message", 13, .semibold)
        let box = card()
        let message = plain(preview.text, name: "Full message", font: .systemFont(ofSize: 15), padded: true)
        let area = box.contentView!
        area.addSubview(message)
        countdown.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        countdown.textColor = .secondaryLabelColor
        countdown.translatesAutoresizingMaskIntoConstraints = false
        for b in [cancel, send] {
            b.bezelStyle = .rounded
            b.controlSize = .large
            b.target = self
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
        }
        cancel.title = "Cancel"
        cancel.keyEquivalent = "\r"
        cancel.keyEquivalentModifierMask = []
        cancel.action = #selector(decline)
        send.title = preview.group ? "Send to Group" : "Send"
        send.keyEquivalent = ""
        send.isEnabled = false
        send.action = #selector(approve(_:))
        for child in [mark, title, subtitle, details, heading, box, countdown, cancel, send] as [NSView] {
            root.addSubview(child)
        }
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            mark.topAnchor.constraint(equalTo: root.topAnchor, constant: 21),
            mark.heightAnchor.constraint(equalToConstant: 44),
            mark.widthAnchor.constraint(equalToConstant: 44),
            title.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 12),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 19),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            details.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 18),
            details.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            details.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            heading.leadingAnchor.constraint(equalTo: details.leadingAnchor),
            heading.topAnchor.constraint(equalTo: details.bottomAnchor, constant: 16),
            box.leadingAnchor.constraint(equalTo: details.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: details.trailingAnchor),
            box.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 7),
            box.bottomAnchor.constraint(equalTo: send.topAnchor, constant: -18),
            message.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            message.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            message.topAnchor.constraint(equalTo: area.topAnchor),
            message.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            send.trailingAnchor.constraint(equalTo: details.trailingAnchor),
            send.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -19),
            cancel.trailingAnchor.constraint(equalTo: send.leadingAnchor, constant: -10),
            cancel.centerYAnchor.constraint(equalTo: send.centerYAnchor),
            countdown.leadingAnchor.constraint(equalTo: details.leadingAnchor),
            countdown.centerYAnchor.constraint(equalTo: send.centerYAnchor)
        ])
        win.defaultButtonCell = cancel.cell as? NSButtonCell
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if [53, 36, 76].contains(event.keyCode) { exit(1) }
            if event.modifierFlags.contains(.command),
               ["w", "q", "."].contains(event.charactersIgnoringModifiers ?? "") { exit(1) }
            return event
        }
        win.center()
        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(cancel)
        root.layoutSubtreeIfNeeded()
        message.documentView?.scroll(.zero)
        unlockAt = ContinuousClock.now.advanced(by: .milliseconds(800))
        tick()
        let ticker = Timer(timeInterval: 0.2, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        timer = ticker
        RunLoop.main.add(ticker, forMode: .common)
    }

    private var valid: Bool { getppid() == parent && ContinuousClock.now < deadline }

    @objc private func tick() {
        guard valid else { exit(1) }
        let remaining = ContinuousClock.now.duration(to: deadline).components
        countdown.stringValue = "Cancels in \(max(1, remaining.seconds + 1))s"
        if !send.isEnabled && ContinuousClock.now >= unlockAt { send.isEnabled = true }
    }
    @objc private func decline() { exit(1) }
    func windowWillClose(_ notification: Notification) { exit(1) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { exit(1) }

    @objc private func approve(_ sender: SendButton) {
        guard sender === send, send.isEnabled, send.trackingClick,
              window.isKeyWindow, NSApp.isActive, valid else { exit(1) }
        do {
            try FileHandle.standardOutput.write(contentsOf: Data("approved\n".utf8))
            exit(0)
        } catch { exit(1) }
    }
}
