import AppKit
import SwiftUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private let model = Model()
    private var keyMonitor: Any?
    private var cleanupTimer: DispatchSourceTimer?
    private var setupWindow: NSWindow?
    private let setup = SetupState()
    private var closeClick: TimeInterval = -1

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = Mark.image(19, template: true)
            button.setAccessibilityLabel("Wacli Bar")
            button.toolTip = "Wacli Bar"
            button.target = self
            button.action = #selector(toggle)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        let controller = NSHostingController(rootView: Panel(model: model) { [weak self] in self?.close() })
        controller.sizingOptions = [.preferredContentSize]
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        model.onStatus = { [weak self] state in
            self?.item.button?.toolTip = "Wacli Bar · " + state
            if let self { self.setup.account(linked:self.model.linked) }
        }
        model.onSetup = { [weak self] in self?.showSetup() }
        model.onQuit = { NSApp.reply(toApplicationShouldTerminate: true) }
        installKeys()
        NSApp.disableRelaunchOnLogin()
        let timer = DispatchSource.makeTimerSource(queue:.global(qos:.utility))
        timer.schedule(deadline:.now()+30,repeating:60,leeway:.seconds(5))
        timer.setEventHandler { MediaFiles.clean() }
        timer.resume()
        cleanupTimer = timer
        model.check(autoStart:true)
        if let index = CommandLine.arguments.firstIndex(of:"--setup") {
            if let client = CommandLine.arguments.dropFirst(index+1).first.flatMap(SectionID.init(rawValue:)) {
                setup.section = client
            }
            showSetup()
        }
        else { show() }
    }

    private func installKeys() {
        let main = NSMenu()
        let appItem = main.addItem(withTitle: "Wacli Bar", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Wacli Bar")
        menu.addItem(withTitle: "MCP Setup…", action: #selector(showSetup), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Close", action: #selector(closeCurrent), keyEquivalent: "w").target = self
        menu.addItem(withTitle: "Quit Wacli Bar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = menu
        let editItem = main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "")
        let edit = NSMenu(title: "Edit")
        for (name, action, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                                    ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        editItem.submenu = edit
        NSApp.mainMenu = main
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.popover.isShown else { return e }
            if e.keyCode == 53 || (e.modifierFlags.contains(.command) && e.charactersIgnoringModifiers == "w") {
                self.close()
                return nil
            }
            if e.modifierFlags.contains(.command) && e.charactersIgnoringModifiers == "q" {
                NSApp.terminate(nil)
                return nil
            }
            return e
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if item != nil { show() }
        return true
    }

    @objc private func toggle() {
        if let e = NSApp.currentEvent, e.type == .rightMouseDown || e.modifierFlags.contains(.control) {
            close()
            let menu = NSMenu()
            menu.addItem(withTitle: "Open Wacli Bar", action: #selector(show), keyEquivalent: "").target = self
            if model.linked && !model.stopping && model.job != .logout {
                menu.addItem(withTitle: model.job == nil ? "Start Sync" : "Pause Sync",
                             action: #selector(toggleSync), keyEquivalent: "").target = self
            }
            menu.addItem(withTitle: "MCP Setup…", action: #selector(showSetup), keyEquivalent: ",").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Wacli Bar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
        } else if popover.isShown { close() }
        else if NSApp.currentEvent?.timestamp != closeClick { show() }
    }

    @objc private func toggleSync() {
        if model.job == nil { model.run(.sync) }
        else { model.stop() }
    }

    @objc private func closeCurrent() {
        if popover.isShown { close() } else { setupWindow?.performClose(nil) }
    }

    @objc private func showSetup() {
        close()
        if setupWindow == nil {
            let view = SetupPage(state:setup,model:model)
            let controller = NSHostingController(rootView:view)
            controller.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController:controller)
            window.identifier = NSUserInterfaceItemIdentifier("WacliSetup")
            window.title = "Wacli Bar — MCP Setup"
            window.styleMask = [.titled,.closable,.resizable,.miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width:834,height:640))
            window.center()
            window.setFrameAutosaveName("WacliBarMCPSetup21")
            setupWindow = window
        }
        setup.update()
        NSApp.activate()
        setupWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func show() {
        guard let button = item.button, !popover.isShown else { return }
        NSApp.activate()
        model.opened()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        button.highlight(true)
    }

    @objc private func close() {
        if popover.isShown { popover.performClose(nil) }
    }

    func popoverWillClose(_ notification: Notification) {
        if let event = NSApp.currentEvent, event.type == .leftMouseDown { closeClick = event.timestamp }
        item.button?.highlight(false)
        model.closed()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        setup.http.stop()
        return model.prepareToQuit() ? .terminateNow : .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
        if item != nil { NSStatusBar.system.removeStatusItem(item) }
    }
}
