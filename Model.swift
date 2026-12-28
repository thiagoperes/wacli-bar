import SwiftUI

enum Job {
    case pair, sync, logout

    var args: [String] {
        switch self {
        case .pair: ["auth", "--idle-exit", "20s"]
        case .sync: ["sync", "--follow", "--presence-mode", "quiet", "--max-reconnect", "0"]
        case .logout: ["auth", "logout", "--timeout", "15s"]
        }
    }
}

@MainActor
final class Model: ObservableObject {
    let client: Client
    let prefs: UserDefaults
    @Published var linked = false
    @Published var checking = true
    @Published var job: Job?
    @Published var online = false
    @Published var stopping = false
    @Published var qr: CGImage?
    @Published var issue: String?
    @Published var confirmLogout = false
    @Published var query = "" { didSet { if query != oldValue { refresh(delay: true) } } }
    @Published var filter:MessageFilter = .all {
        didSet { if filter != oldValue { messages = []; refresh() } }
    }
    @Published var messages: [Message] = []
    @Published var selected: Message?
    @Published var searching = false
    @Published var searchFailed = false

    private var child: Process?
    private var searchTask: Task<Void, Never>?
    private var visible = false
    private var problem: String?
    private var pendingLogout = false
    private var quitting = false
    private var revoked = false
    var onSetup: (() -> Void)?
    var onQuit: (() -> Void)?
    var onStatus: ((String) -> Void)?

    init(client: Client = .installed, prefs: UserDefaults = .standard) {
        self.client = client
        self.prefs = prefs
    }

    var resetNeeded: Bool {
        revoked || FileManager.default.fileExists(atPath: client.store.appendingPathComponent("SESSION_REVOKED").path)
    }

    var status: String {
        if stopping { return "Stopping" }
        if job == .logout { return "Unlinking" }
        if checking { return "Checking" }
        if job == .pair && !linked { return qr == nil ? "Connecting" : "Ready to scan" }
        if !linked { return "Not linked" }
        if job == nil { return issue == nil ? "Paused" : "Stopped" }
        if online { return "Syncing" }
        return "Connecting"
    }

    func check(autoStart: Bool = false) {
        guard job == nil, !quitting else { return }
        if client.sessionMissing {
            checking = false
            linked = false
            if FileManager.default.fileExists(atPath:Access.local.directory.path) { Access.local.revokeAll() }
            clearArchive()
            onStatus?(status)
            return
        }
        checking = true
        Task {
            defer { checking = false; onStatus?(status) }
            do {
                let result = try await client.read(Status.self, ["auth", "status"])
                guard !quitting else { return }
                linked = result.authenticated
                if linked {
                    revoked = false
                    refresh()
                    if autoStart && prefs.bool(forKey: "syncEnabled") { run(.sync) }
                } else {
                    Access.local.revokeAll()
                    clearArchive()
                }
            } catch {
                issue = "Couldn’t check the local session. Please try again."
            }
        }
    }

    func opened() {
        visible = true
        if !checking && job == nil { check() }
        else { refresh() }
    }

    func closed() {
        visible = false
        confirmLogout = false
        clearArchive()
        if job == .pair && !linked { stop() }
    }

    private func clearArchive() {
        searchTask?.cancel()
        query = ""
        filter = .all
        selected = nil
        messages = []
        searching = false
        searchFailed = false
    }

    func refresh(delay: Bool = false, periodic: Bool = false) {
        guard linked && visible && !quitting && !confirmLogout && selected == nil else { return }
        if periodic && (searching || !query.isEmpty || !online) { return }
        searchTask?.cancel()
        let text = query, selection = filter
        if !periodic {
            searching = true
            searchFailed = false
            if delay { messages = [] }
        }
        searchTask = Task {
            do {
                if delay { try await Task.sleep(for: .milliseconds(260)) }
                let results = try await client.messages(text,filter:selection)
                guard !Task.isCancelled else { return }
                if messages != results { messages = results }
                searchFailed = false
            } catch {
                guard !Task.isCancelled else { return }
                searchFailed = true
            }
            searching = false
        }
    }

    func run(_ next: Job) {
        guard child == nil, !quitting else { return }
        job = next
        problem = nil
        issue = nil
        online = false
        if next == .sync { prefs.set(true, forKey: "syncEnabled") }
        onStatus?(status)
        do {
            child = try client.start(next.args, event: { [weak self] in self?.handle($0) },
                                     finished: { [weak self] in self?.ended($0) })
        } catch {
            job = nil
            issue = "Couldn’t open the bundled wacli helper."
            onStatus?(status)
        }
    }

    private func handle(_ event: Event) {
        guard !stopping && !quitting else { return }
        switch event.event {
        case "qr_code":
            if job == .pair, let value = event.data?.code {
                qr = qrImage(value)
                if qr == nil { issue = "Couldn’t display the code. Cancel and try again." }
            }
        case "connected":
            guard job != .logout else { return }
            if job == .pair { prefs.set(true, forKey: "syncEnabled") }
            linked = true
            online = true
            qr = nil
            issue = nil
            refresh()
        case "reconnecting", "disconnected", "stale", "stream_replaced":
            online = false
        case "logged_out":
            Access.local.revokeAll()
            linked = false
            revoked = true
            online = false
            prefs.set(false, forKey: "syncEnabled")
            clearArchive()
        case "offline_sync_completed":
            refresh(periodic: true)
        case "error":
            problem = explain(event.data?.message ?? "")
        default: return
        }
        onStatus?(status)
    }

    private func explain(_ error: String) -> String {
        let reason = error.lowercased()
        if reason.contains("lock") { return "Another wacli process is using this account. Stop it and try again." }
        if reason.contains("passkey") { return "WhatsApp requested a passkey. This version of wacli can’t complete that step." }
        if reason.contains("revoked") { return "WhatsApp ended this session. Reset the link to pair again." }
        if reason.contains("permission") { return "wacli couldn’t access its files in ~/.wacli." }
        if reason.contains("space") || reason.contains("disk") { return "Check the free space on this Mac, then try again." }
        if job == .pair { return "Couldn’t finish linking. Check your connection and request a new code." }
        if job == .logout { return "Couldn’t unlink. Check Linked Devices on your phone." }
        return "Sync stopped. Check your connection and try again."
    }

    private func ended(_ result: Int32) {
        let previous = job
        let cancelled = stopping
        stopping = false
        child = nil
        job = nil
        qr = nil
        online = false
        if quitting { onQuit?(); return }
        if pendingLogout {
            pendingLogout = false
            run(.logout)
            return
        }
        if !cancelled {
            if previous == .logout && result == 0 {
                Access.local.revokeAll()
                revoked = false
                linked = false
                prefs.set(false, forKey: "syncEnabled")
                clearArchive()
            } else if previous == .pair && result == 0 && !resetNeeded {
                // Bootstrap released its lock. Switch to quiet, continuous sync.
                prefs.set(true, forKey: "syncEnabled")
                check(autoStart: true)
                return
            } else if !resetNeeded {
                issue = problem ?? explain("")
            }
        }
        check()
    }

    func unlink() {
        confirmLogout = false
        if child != nil { pendingLogout = true; stop() }
        else { run(.logout) }
    }

    func stop() {
        guard !stopping, let child else { return }
        stopping = true
        qr = nil
        if !quitting && linked { prefs.set(false, forKey: "syncEnabled") }
        onStatus?(status)
        if child.isRunning { child.terminate() }
        // wacli handles the first TERM by flushing the store, a second forces exit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard self?.child === child, child.isRunning else { return }
            child.terminate()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard self?.child === child, child.isRunning else { return }
            kill(child.processIdentifier, SIGKILL)
        }
    }

    func prepareToQuit() -> Bool {
        quitting = true
        searchTask?.cancel()
        if child == nil { return true }
        stop()
        return false
    }
}
