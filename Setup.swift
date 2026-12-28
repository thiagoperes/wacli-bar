import SwiftUI
import AppKit

enum SectionID: String, CaseIterable {
    case chatgpt, claude, grok, other, server
    var desktop: Desktop? { Desktop(rawValue:rawValue) }
    var name: String {
        if let desktop { return desktop.name }
        return self == .grok ? "Grok Bot" : "Server & tools"
    }
    var subtitle: String {
        switch self {
        case .chatgpt: "ChatGPT desktop and Codex"
        case .claude: "Claude Desktop for macOS"
        case .other: "Manual setup for local MCP clients"
        case .grok: "Local connector on this Mac"
        case .server: "Swift MCP server  ·  HTTP and standard I/O"
        }
    }
    var symbol: String {
        switch self {
        case .chatgpt: "bubble.left.and.text.bubble.right"
        case .claude: "sun.max.fill"
        case .grok: "sparkle.magnifyingglass"
        case .other: "square.grid.2x2"
        case .server: "server.rack"
        }
    }
    var note: String {
        switch self {
        case .chatgpt: "Wacli Bar adds one server to the Codex settings shared by ChatGPT desktop, the CLI and the IDE extension."
        case .claude: "Wacli Bar adds one server to Claude Desktop’s local configuration and keeps your other settings."
        case .grok: "Add the connector in Grok Bot on this Mac. Choose Ask every time for tool calls."
        default: "All manual clients using this profile share its access and sending permissions."
        }
    }
}

private struct ClientIcon: View {
    let section: SectionID
    let size: CGFloat
    var body: some View {
        Image(systemName:section.symbol)
            .font(.system(size:size*0.49,weight:.medium))
            .foregroundStyle(section == .claude ? Color.orange : Color.primary.opacity(0.82))
            .frame(width:size*0.92,height:size*0.92)
            .background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:size*0.24))
            .frame(width:size,height:size).accessibilityHidden(true)
    }
}

private struct SetupAction: ButtonStyle {
    let color:Color
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:13,weight:.semibold)).foregroundStyle(.white)
            .padding(.horizontal,16).frame(height:33)
            .background(color.opacity(configuration.isPressed ? 0.7 : 1).gradient,in:Capsule())
            .contentShape(Capsule())
    }
}

@MainActor final class SetupState: ObservableObject {
    @Published var section:SectionID = .chatgpt
    @Published var enabled = Set<Desktop>()
    @Published var policies = [Desktop:SendPolicy]()
    @Published var media = Set<Desktop>()
    @Published var live = Set<Desktop>()
    @Published var urls = Set<Desktop>()
    @Published var recentHTTP = Set<Desktop>()
    @Published var copiedURL:Desktop?
    let http = Loopback()
    @Published var working = false
    @Published var testing = false
    @Published var passed = false
    @Published var failure:String?
    @Published var testError:String?
    @Published var confirm = false
    @Published var copiedText: String?
    private var copyID = 0
    let installer:Connections
    private var linked = false
    init(installer:Connections = .installed) { self.installer = installer }
    func account(linked:Bool) {
        guard linked != self.linked else { return }
        self.linked = linked
        if linked {
            do { try http.restore() } catch { failure = error.localizedDescription }
        } else {
            http.stop()
            DispatchQueue.global(qos:.utility).async { for client in Desktop.allCases { MediaFiles.clean(revoke:client) } }
            passed = false
            testError = nil
        }
        update()
    }
    func changeMedia(_ client:Desktop, allow:Bool) {
        failure = nil
        do {
            try installer.access.setMedia(client,enabled:allow)
            if !allow { MediaFiles.clean(revoke:client) }
        }
        catch { failure = "Couldn’t change attachment access. Reconnect this client and try again." }
        update()
    }
    func update() {
        let grants = Set(Desktop.allCases.filter(installer.access.enabled))
        if linked && !urls.isSubset(of:grants) { try? http.restore() }
        let links = Set(grants.filter { http.url($0) != nil })
        let recent = Set(links.filter(http.recent))
        if links != urls { urls = links }
        if recent != recentHTTP { recentHTTP = recent }
        let running = Set(grants.filter(installer.access.live))
        let writes = Dictionary(uniqueKeysWithValues:grants.map { ($0,installer.access.policy($0)) })
        let attachments = Set(grants.filter(installer.access.mediaAllowed))
        if attachments != media { media = attachments }
        if grants != enabled { enabled = grants }
        if writes != policies { policies = writes }
        if running != live { live = running }
    }
    func changeSending(_ target: Desktop, _ policy: SendPolicy) {
        failure = nil
        do { try installer.access.setPolicy(target,policy) }
        catch { failure = "Couldn’t change sending access. Check this Mac’s file permissions." }
        update()
    }
    func check() {
        guard !testing else { return }
        testing = true
        testError = nil
        Task {
            let client = installer
            do {
                _ = try await Task.detached {
                    // Startup can briefly precede creation of the SQLite WAL files.
                    do { return try client.test() }
                    catch {
                        try await Task.sleep(for:.milliseconds(800))
                        return try client.test()
                    }
                }.value
                passed = linked
            } catch {
                passed = false
                testError = error.localizedDescription
            }
            testing = false
        }
    }
    func apply(_ target: Desktop, enable: Bool, withURL:Bool = false) {
        guard !working else { return }
        working = true
        failure = nil
        Task {
            let client = installer
            let existing = client.access.enabled(target)
            do {
                try await Task.detached { try client.set(target,enabled:enable) }.value
                if enable {
                    guard linked else {
                        try? client.access.revoke(target)
                        throw SetupError("Link WhatsApp before connecting a client.")
                    }
                    passed = true
                    testError = nil
                }
                if enable && withURL {
                    do { try http.issue(target); copyURL(target) }
                    catch {
                        if !existing { try? client.access.revoke(target) }
                        try? http.restore()
                        throw error
                    }
                }
                if !enable { MediaFiles.clean(revoke:target); try http.restore() }
            } catch {
                let revoked = !enable && !client.access.enabled(target)
                failure = (revoked ? "Access stopped. " : "") + error.localizedDescription
            }
            working = false
            update()
        }
    }
    func copyURL(_ target:Desktop, replace:Bool = false) {
        failure = nil
        do {
            let value:String
            if !replace, let current = http.url(target) { value = current }
            else { value = try http.issue(target) }
            update()
            let board = NSPasteboard.general
            board.prepareForNewContents(with:.currentHostOnly)
            let item = NSPasteboardItem()
            item.setData(Data(),forType:NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            item.setString(value,forType:.string)
            guard board.writeObjects([item]) else { throw LocalURLError("Can’t copy this URL. Try Copy URL again.") }
            let revision = board.changeCount
            copiedURL = target
            DispatchQueue.main.asyncAfter(deadline:.now()+2.3) { [weak self] in
                if self?.copiedURL == target { self?.copiedURL = nil }
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+120) {
                if NSPasteboard.general.changeCount == revision { NSPasteboard.general.clearContents() }
            }
        } catch { failure = error.localizedDescription }
    }
    func stopURL(_ target:Desktop) {
        do { try installer.access.removeURL(target); try http.restore(); copiedURL=nil; update() }
        catch { failure = error.localizedDescription }
    }
    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text,forType:.string)
        copiedText = text
        copyID += 1
        let this = copyID
        DispatchQueue.main.asyncAfter(deadline:.now()+1.8) { [weak self] in
            if self?.copyID == this { self?.copiedText = nil }
        }
    }
}

struct SetupPage: View {
    @ObservedObject var state:SetupState
    @ObservedObject var model:Model
    @Environment(\.colorScheme) var scheme
    @State private var expandedTool: String?
    @State private var askToSend = false
    @State private var allowAgent = false
    @State private var commandSetup = false
    @State private var replaceURL = false
    private var useURL:Bool { (section == .grok || section == .other) && !commandSetup }
    private var section: SectionID { state.section }
    private var strong: Color { Color(red:0.012,green:0.46,blue:0.34) }
    private var accent: Color { scheme == .light ? strong : Color(red:0.29,green:0.86,blue:0.67) }
    private var muted: Color { .primary.opacity(scheme == .light ? 0.043 : 0.055) }
    private var success: Color { Color(red:0.12,green:0.74,blue:0.47) }
    private var background: Color { Color(nsColor:.textBackgroundColor) }
    private var current: Desktop { section.desktop ?? .other }
    private var enableTitle: String {
        if useURL { return "Enable & Copy URL" }
        return switch section {
        case .grok: "Enable Local Access"
        case .other: "Enable Access"
        default: "Connect"
        }
    }

    var body: some View {
        HStack(spacing:0) {
            sidebar
            Divider()
            VStack(alignment:.leading,spacing:0) {
                heading.padding(.horizontal,28).padding(.top,22).padding(.bottom,19)
                Divider().padding(.horizontal,28)
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        if let failure = state.failure {
                            banner("exclamationmark.triangle","Couldn’t update settings",failure,.orange)
                        }
                        if section == .grok || section == .other {
                            Picker("Connection",selection:$commandSetup) {
                                Text("Local URL").tag(false)
                                Text(section == .grok ? "Command" : "JSON config").tag(true)
                            }.pickerStyle(.segmented).labelsHidden().fixedSize().frame(width:235,alignment:.leading)
                                .disabled(state.working)
                        }
                        if state.enabled.contains(current) && section != .server { mediaControl }
                        if useURL { localInstructions }
                        else {
                            switch section {
                            case .server: server
                            case .grok: grok
                            case .other: manual
                            case .chatgpt, .claude: automatic
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,28).padding(.vertical,21)
                }.id(section)
                if section != .server {
                    sendingControl.padding(.horizontal,28).padding(.top,5).padding(.bottom,20)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                .background(background)
        }
        .background(Color(nsColor:.windowBackgroundColor))
        .frame(minWidth:748,idealWidth:782,maxWidth:.infinity,minHeight:502,idealHeight:532,maxHeight:.infinity)
        .tint(accent)
        .onChange(of:section) { _,_ in commandSetup = false }
        .onReceive(Timer.publish(every:1.75,on:.main,in:.common).autoconnect()) { _ in
            if NSApp.windows.contains(where: { $0.identifier?.rawValue == "WacliSetup" && $0.isVisible }) { state.update() }
        }
        .alert("Allow \(current == .other ? "manual clients" : section.name) to read WhatsApp?",isPresented:$state.confirm) {
            Button("Cancel",role:.cancel) {}
            Button(enableTitle) { state.apply(current,enable:true,withURL:useURL) }
        } message: {
            Text(section.note + (useURL ? "\n\nThis copies a private URL. Anyone with it on this Mac can use this profile while Wacli Bar is running. Paste it only in the local connector settings." : "") + "\n\nThe client can read all synced messages, chats, contacts, groups and call metadata and may send results to its AI provider. Attachment contents and sending start off.")
        }
        .alert("Replace the private URL?",isPresented:$replaceURL) {
            Button("Cancel",role:.cancel) {}
            Button("Replace & Copy",role:.destructive) { state.copyURL(current,replace:true) }
        } message: {
            Text("The previous URL will stop working immediately. Update the server URL in your local client. This keeps your current sending settings.")
        }
        .alert("Allow \(current == .other ? "manual clients" : section.name) to request sends?",isPresented:$askToSend) {
            Button("Cancel",role:.cancel) {}
            Button("Require Mac Approval") { state.changeSending(current,.ask) }
        } message: {
            Text("You’ll review the exact chat and message on this Mac every time. Only clicking Send will submit it to WhatsApp. Each request can target one existing chat, including a group. Keep sync running to send.")
        }
        .alert("Allow sending without Mac approval?",isPresented:$allowAgent) {
            Button("Cancel",role:.cancel) {}
            Button("Let the agent decide",role:.destructive) { state.changeSending(current,.agent) }
        } message: {
            Text("Any program using the \(section.name) profile on this Mac can immediately send WhatsApp texts to your existing chats and groups.\n\nThe agent is told to confirm the recipient and exact text in chat unless you explicitly waive confirmation. It can ignore that instruction. This stays on until you change it or disconnect. Your client may still ask for tool permission.")
        }
    }

    private var sidebar: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                Image(nsImage:Mark.image(35))
                VStack(alignment:.leading,spacing:1) {
                    Text("Wacli Bar").font(.system(size:16,weight:.bold))
                    Text("MCP Setup").font(.system(size:12)).foregroundStyle(.secondary)
                }
            }.padding(.leading,10).padding(.top,24).padding(.bottom,29)
            Text("Clients").font(.system(size:12,weight:.semibold)).foregroundStyle(.secondary)
                .padding(.leading,11).padding(.bottom,7)
            ForEach([SectionID.chatgpt,.claude,.grok,.other],id:\.self) { item in sidebarButton(item) }
            Divider().padding(.horizontal,10).padding(.vertical,13)
            sidebarButton(.server)
            Spacer()
            VStack(alignment:.leading,spacing:10) {
                HStack(spacing:8) {
                    Circle().fill(state.testing ? Color.secondary : state.passed ? success : state.testError == nil ? Color.secondary : .orange).frame(width:8,height:8)
                    Text(state.testing ? "Testing server…" : state.passed ? "Server ready" : state.testError == nil ? "Local server" : "Check server")
                        .font(.system(size:13,weight:.semibold))
                }
                Text("\(Catalog.tools.count) read tools  ·  2 optional")
                    .font(.system(size:12)).foregroundStyle(.secondary)
                Button { state.section = .server; state.failure = nil; state.check() } label:{
                    Label("Test server",systemImage:"arrow.clockwise").frame(maxWidth:.infinity)
                }.controlSize(.regular).disabled(state.testing || state.working)
            }.padding(.horizontal,11).padding(.bottom,22)
        }
        .padding(.horizontal,10).frame(width:201)
        .background(LinearGradient(colors:[accent.opacity(0.045),.clear],startPoint:.top,endPoint:.center))
    }
    private func sidebarButton(_ item: SectionID) -> some View {
        Button {
            state.section = item
            state.failure = nil
            state.copiedText = nil
            state.update()
        } label: {
            HStack(spacing:8) {
                ClientIcon(section:item,size:26)
                Text(item.name).font(.system(size:13.5,weight:item == section ? .semibold : .regular))
                Spacer(minLength:2)
                if let c = item.desktop,state.enabled.contains(c) {
                    if state.policies[c] == .agent {
                        Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .font(.system(size:11)).help("Sending without Mac approval")
                    }
                    Circle().fill(state.live.contains(c) || state.recentHTTP.contains(c) ? success : Color.secondary).frame(width:7,height:7)
                }
            }.padding(.horizontal,9).frame(height:39)
            .background(item == section ? accent.opacity(0.14) : Color.clear,in:RoundedRectangle(cornerRadius:10))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.vertical,1.5).disabled(state.working)
    }
    private var heading: some View {
        HStack(spacing:12) {
            ClientIcon(section:section,size:53)
            VStack(alignment:.leading,spacing:3) {
                Text(section.name).font(.system(size:23,weight:.bold,design:.rounded))
                Text(section.subtitle).font(.system(size:13)).foregroundStyle(.secondary)
            }
            Spacer()
            if let client = section.desktop {
                let enabled = state.enabled.contains(client)
                if state.working { ProgressView().controlSize(.small) }
                else if enabled {
                    Button(client == .other || client == .grok ? "Disable Access" : "Disconnect") {
                        state.apply(client,enable:false)
                    }.controlSize(.large)
                } else {
                    Button {
                        if !model.linked || model.checking {
                            state.failure = "Finish linking WhatsApp in Wacli Bar, then try again."
                            return
                        }
                        state.confirm = true
                    } label: {
                        Text(enableTitle)
                    }.buttonStyle(SetupAction(color:strong))
                }
            } else if section == .server {
                Text(state.urls.isEmpty ? "Local only" : "HTTP active").font(.system(size:12,weight:.medium)).foregroundStyle(accent)
                    .padding(.vertical,5).padding(.horizontal,10).background(accent.opacity(0.1),in:Capsule())
            }
        }
    }

    private func step(_ n:Int, _ title:String, _ detail:String, done:Bool = false) -> some View {
        HStack(alignment:.top,spacing:13) {
            ZStack {
                Circle().fill(accent.opacity(0.12)).frame(width:25,height:25)
                if done { Image(systemName:"checkmark").font(.system(size:12,weight:.bold)) }
                else { Text(String(n)).font(.system(size:13,weight:.semibold,design:.rounded)) }
            }.foregroundStyle(accent)
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.system(size:14,weight:.semibold))
                Text(detail).font(.system(size:13)).foregroundStyle(.secondary)
                    .lineSpacing(2).fixedSize(horizontal:false,vertical:true)
            }.padding(.top,2)
        }
    }
    private var automatic: some View {
        let isGPT = section == .chatgpt
        let enabled = state.enabled.contains(current)
        let live = state.live.contains(current)
        let example = "Use wacli to check when WhatsApp last synced."
        return VStack(alignment:.leading,spacing:20) {
            step(1,enabled ? "Local access enabled" : "Connect on this Mac",
                 enabled ? (isGPT ? "The wacli server is enabled for ChatGPT desktop and Codex." : "The wacli server is enabled for Claude Desktop.") : section.note,done:enabled)
            step(2,live ? "Client is running" : isGPT ? "Start a new chat" : "Restart Claude Desktop",
                 live ? "The client has opened a local connection to Wacli Bar." :
                    isGPT ? "Use a chat on this Mac. If the tools don’t appear, quit and reopen ChatGPT." :
                    "Quit Claude with ⌘Q, open it again and start a new conversation.",done:live)
            VStack(alignment:.leading,spacing:9) {
                step(3,"Try a status check","Paste this prompt into \(section.name). It doesn’t request any messages.")
                HStack(spacing:8) {
                    Text(example).font(.system(size:12.5)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:2)
                    copyButton(example)
                }.padding(.horizontal,12).padding(.vertical,10)
                    .background(muted,in:RoundedRectangle(cornerRadius:10)).padding(.leading,38)
            }
            if state.failure != nil {
                Text("You can also use Other clients for manual setup.").foregroundStyle(.secondary)
            }
        }
    }
    private func copyButton(_ text:String, label:String = "Copy") -> some View {
        let copied = state.copiedText == text
        return Button { state.copy(text) } label: {
            Image(systemName:copied ? "checkmark" : "doc.on.doc")
                .font(.system(size:13,weight:.semibold)).frame(width:22,height:20)
                .foregroundStyle(accent).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(copied ? "Copied" : label).help(copied ? "Copied" : label)
    }
    private var manual: some View {
        let code = state.installer.manualConfig
        return VStack(alignment:.leading,spacing:15) {
            step(1,state.enabled.contains(.other) ? "Manual access is enabled" : "Enable manual access",
                 "This switch controls all clients using the entry below.",done:state.enabled.contains(.other))
            step(2,"Add the server to your client","Merge this entry into your MCP settings, then restart the client.")
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Text("MCP configuration · JSON").font(.system(size:12,weight:.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    copyButton(code)
                }
                Text(code).font(.system(size:11.5,design:.monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true)
            }.padding(12).background(muted,in:RoundedRectangle(cornerRadius:10))
        }
    }
    private var mediaControl: some View {
        let client = current
        let enabled = state.media.contains(client)
        return HStack(spacing:12) {
            Image(systemName:"photo.on.rectangle").font(.system(size:18)).foregroundStyle(accent)
            VStack(alignment:.leading,spacing:4) {
                Text("Read attachments").font(.system(size:13,weight:.semibold))
                Text(enabled ? "This client can fetch original files and voice notes. Reopen it to refresh its tools." :
                     "Allow this client to fetch photos, voice notes and files on demand. It may share them with its AI provider.")
                    .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:2)
            Toggle("Read attachments",isOn:SwiftUI.Binding(get:{ state.media.contains(client) },
                    set:{ state.changeMedia(client,allow:$0) }))
                .labelsHidden().toggleStyle(.switch).disabled(state.working || !model.linked)
        }.padding(14).background(muted,in:RoundedRectangle(cornerRadius:12))
    }

    private var sendingControl: some View {
        let client = current
        let connected = state.enabled.contains(client)
        let policy = state.policies[client] ?? .off
        let risky = policy == .agent
        let detail: String = switch policy {
        case .agent: "No Mac prompt. The agent can send immediately, including to groups. Restart the client after changes."
        case .ask: "Review each text on this Mac. Keep sync running and restart the client after changes."
        case .off: connected ? "Read-only. Choose who approves messages before they go to WhatsApp." : "Connect first, then choose Mac approval or let the agent decide."
        }
        return HStack(spacing:13) {
            Image(systemName:risky ? "exclamationmark.triangle.fill" : "paperplane")
                .font(.system(size:18,weight:.medium)).foregroundStyle(risky ? .orange : accent)
            VStack(alignment:.leading,spacing:4) {
                Text(risky ? "Dangerous · Agent controls sending" : "Sending").font(.system(size:13,weight:.semibold))
                Text(detail).font(.system(size:12)).foregroundStyle(.secondary)
                    .lineSpacing(1).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:2)
            Menu {
                ForEach(SendPolicy.allCases,id:\.self) { option in
                    Button {
                        guard option != policy else { return }
                        switch option {
                        case .off: state.changeSending(client,.off)
                        case .ask: askToSend = true
                        case .agent: allowAgent = true
                        }
                    } label: {
                        Label(option == .agent ? "Let the agent decide (dangerous)…" : option.title,
                              systemImage: option == policy ? "checkmark" : option == .agent ? "exclamationmark.triangle" : "circle")
                    }
                }
            } label: { Text(policy.title) }
                .frame(width:178).controlSize(.large).disabled(!connected || state.working)
                .accessibilityLabel("Sending").accessibilityValue(policy.title)
        }.padding(14).background(risky ? Color.orange.opacity(0.12) : muted,in:RoundedRectangle(cornerRadius:13))
    }
    private func banner(_ symbol:String,_ title:String,_ message:String,_ color:Color) -> some View {
        HStack(alignment:.top,spacing:10) {
            Image(systemName:symbol).font(.system(size:17,weight:.medium)).frame(width:20).foregroundStyle(color)
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.system(size:13,weight:.semibold))
                Text(message).font(.system(size:12.5)).lineSpacing(1.5).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
            .background(color.opacity(0.075),in:RoundedRectangle(cornerRadius:13))
    }
    private var localInstructions: some View {
        let client = current
        let isGrok = client == .grok
        let enabled = state.enabled.contains(client)
        let ready = state.urls.contains(client)
        let copied = state.copiedURL == client
        let recent = state.recentHTTP.contains(client)
        return VStack(alignment:.leading,spacing:18) {
            VStack(alignment:.leading,spacing:11) {
                HStack(spacing:6) {
                    Image(systemName:"lock.fill").foregroundStyle(accent)
                    Text("Private server URL").fontWeight(.semibold)
                    Spacer()
                    if ready {
                        Circle().fill(success).frame(width:7,height:7)
                        Text(recent ? "Recently used" : "Listening on this Mac").foregroundStyle(.secondary)
                        Menu {
                            Button("Replace URL…") { replaceURL = true }
                            Button("Turn Off URL",role:.destructive) { state.stopURL(client) }
                        } label: { Image(systemName:"ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("Manage private URL")
                    } else { Text("Streamable HTTP").foregroundStyle(.secondary) }
                }.font(.system(size:12.5))
                HStack(spacing:10) {
                    Text("http://127.0.0.1:\(String(Loopback.port))/mcp/••••••••")
                        .font(.system(size:13,weight:.medium,design:.monospaced))
                        .lineLimit(1).minimumScaleFactor(0.82)
                    Spacer(minLength:0)
                    if enabled {
                        Button { state.copyURL(client) } label: {
                            Label(copied ? "Copied" : ready ? "Copy URL" : "Create & Copy",systemImage:copied ? "checkmark" : "doc.on.doc")
                        }.controlSize(.large).disabled(state.working).fixedSize()
                    }
                }
                Text(ready ? "The copy includes the private key. Paste it only in local connector settings. Keep Wacli Bar running." :
                        enabled ? "Create a private URL to use this profile over HTTP." : "Choose Enable & Copy URL above. The full address will be copied on this Mac.")
                    .font(.system(size:12.5)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }.padding(15).background(accent.opacity(0.075),in:RoundedRectangle(cornerRadius:13))
            if isGrok {
                HStack(alignment:.top,spacing:10) {
                    step(1,"Add a custom connector","In Grok Bot, open Connect apps → Add a custom connector.",done:recent)
                    Spacer(minLength:0)
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.anysphere.sand") {
                        Button("Open Grok Bot ↗") {
                            NSWorkspace.shared.openApplication(at:url,configuration:.init())
                        }.fixedSize()
                    }
                }
                step(2,"Choose HTTP and Run on → This computer",
                     "Name it wacli. Paste the copied address into Server URL. Leave headers and arguments empty.",done:recent)
                step(3,"Choose Ask every time and save",
                     "Try “When did wacli last sync?” in a personal chat. Grok’s tool permissions are separate from WhatsApp sending approval.",done:recent)
            } else {
                step(1,"Choose Streamable HTTP","In a client running on this Mac, add an MCP server named wacli and paste the copied address in the URL field.",done:recent)
                step(2,"Test a new chat","Ask “When did wacli last sync?” All clients using this URL share the same access and sending settings.",done:recent)
            }
        }
    }
    private func grokField(_ label:String, _ value:String) -> some View {
        HStack(alignment:.center,spacing:8) {
            Text(label).font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
                .frame(width:78,alignment:.leading)
            Text(value).font(.system(size:12,design:.monospaced)).textSelection(.enabled)
                .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
            copyButton(value,label:"Copy " + label.lowercased())
        }.padding(.vertical,6)
    }
    private var grok: some View {
        let enabled = state.enabled.contains(.grok)
        let live = state.live.contains(.grok)
        return VStack(alignment:.leading,spacing:15) {
            HStack(alignment:.top,spacing:10) {
                step(1,enabled ? "Local access enabled" : "Enable local access here",
                     "In Grok Bot, open Connect apps → Add a custom connector.",done:enabled)
                if enabled,let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.anysphere.sand") {
                    Spacer(minLength:0)
                    Button("Open Grok Bot ↗") {
                        NSWorkspace.shared.openApplication(at:url,configuration:.init())
                    }.fixedSize()
                }
            }
            VStack(alignment:.leading,spacing:9) {
                step(2,live ? "Grok Bot has opened the server" : "Choose Command, then Run on → This computer",
                     "Name it wacli. Enter the two arguments separately, in order.",done:live)
                VStack(spacing:0) {
                    grokField("Command",state.installer.helper.path)
                    ForEach(Array(Desktop.grok.args.enumerated()),id:\.offset) { index, value in
                        Divider()
                        grokField("Argument \(index+1)",value)
                    }
                }.padding(.horizontal,12).padding(.vertical,3)
                    .background(muted,in:RoundedRectangle(cornerRadius:10)).padding(.leading,38)
            }
            step(3,"Choose Ask every time and save",
                 "Try “When did wacli last sync?” in a personal chat. Grok can send tool results to its AI provider.")
            Divider()
            HStack(alignment:.firstTextBaseline,spacing:10) {
                Text("If This computer is missing, check Grok Bot’s local connector permissions or your team policy.")
                    .fixedSize(horizontal:false,vertical:true).foregroundStyle(.secondary)
                Spacer(minLength:0)
                Link("Setup guide ↗",destination:URL(string:"https://docs.grok.com/grok-bot/computer-and-apps#connect-an-app")!)
                    .fixedSize()
            }.font(.system(size:12))
        }
    }
    private func example(_ key:String) -> String {
        switch key {
        case "get_inbox": "Show my five most recent unread WhatsApp chats and a preview of each."
        case "list_chats": "Which WhatsApp groups do I have pinned?"
        case "search_messages": "Find the last three mentions of “train tickets” on WhatsApp."
        case "read_chat": "Show my five most recent starred WhatsApp messages."
        case "get_context": "Find my latest WhatsApp message about lunch and show the two messages on each side."
        case "get_message": "Show the complete text of my latest starred WhatsApp message."
        case "chat_summary": "How many messages did I send and receive in my most recent WhatsApp chat this week?"
        case "read_attachment": "Get the original file for my latest WhatsApp voice note and tell me who sent it."
        case "list_attachments": "Which PDF files were shared on WhatsApp this month?"
        case "find_contacts": "Find WhatsApp contacts whose names include Jordan."
        case "group_members": "Who are the admins in my most recently active WhatsApp group?"
        case "list_calls": "Show my missed WhatsApp calls from the last seven days."
        case "send_text": "Ask me which Jordan I mean, then request approval to send “See you at 6” on WhatsApp."
        default: "Use wacli to check when WhatsApp last synced."
        }
    }

    private func toolRow(_ tool:Catalog.Tool) -> some View {
        let open = expandedTool == tool.name
        let prompt = example(tool.name)
        return VStack(alignment:.leading,spacing:0) {
            Button {
                expandedTool = open ? nil : tool.name
            } label: {
                HStack(spacing:10) {
                    Image(systemName:tool.symbol).frame(width:21).foregroundStyle(accent)
                    Text(tool.title).font(.system(size:13,weight:.medium))
                    Spacer(minLength:4)
                    Text(tool.name).font(.system(size:12,design:.monospaced)).foregroundStyle(.secondary)
                    Image(systemName:open ? "chevron.down" : "chevron.right")
                        .font(.system(size:10,weight:.semibold)).foregroundStyle(.secondary).frame(width:13)
                }.frame(height:38).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                VStack(alignment:.leading,spacing:11) {
                    Text(tool.name == "send_text" ? Catalog.sendPurpose + " Choose Ask on this Mac for local approval. Let the agent decide skips the Mac prompt and asks the agent to confirm in chat unless you explicitly waive it." : tool.description).font(.system(size:12.5)).foregroundStyle(.secondary)
                        .lineSpacing(2).fixedSize(horizontal:false,vertical:true)
                    HStack(spacing:6) {
                        Text(prompt).font(.system(size:12.5)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        Spacer(minLength:2)
                        copyButton(prompt,label:"Copy example")
                    }.padding(11).background(muted,in:RoundedRectangle(cornerRadius:10))
                }.padding(.leading,31).padding(.bottom,12)
            }
        }
    }
    private var server: some View {
        VStack(alignment:.leading,spacing:14) {
            if let problem = state.testError {
                banner("exclamationmark.circle","Server check",problem,.orange)
            } else if state.testing {
                banner("clock","Testing local server…","Checking access to the archive and search index.",accent)
            } else if !state.passed {
                banner("lock","Local access only",model.linked ? "Choose Test server to check the archive and available tools." : "Link WhatsApp from the menu bar before connecting a client.",accent)
            } else {
                banner("checkmark.circle","Local test passed",
                       "Verified MCP discovery, \(Catalog.tools.count) read tools and the search index without reading messages or sending anything. " + (model.online ? "WhatsApp is syncing." : "WhatsApp status is " + model.status.lowercased() + "."),accent)
            }
            Text("Select a tool for an example. Local URLs use 127.0.0.1 on this Mac. Your AI client may share results with its provider.")
                .font(.system(size:12.5)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            VStack(alignment:.leading,spacing:1) {
                Text("Optional  ·  Enable per client").font(.system(size:12,weight:.semibold)).foregroundStyle(accent)
                toolRow(Catalog.attachment)
                Divider()
                toolRow(Catalog.send)
            }.padding(.horizontal,12).padding(.top,10).padding(.bottom,3)
                .background(accent.opacity(0.065),in:RoundedRectangle(cornerRadius:11))
            Text("Read-only tools").font(.system(size:12,weight:.semibold)).foregroundStyle(.secondary)
            VStack(spacing:0) {
                ForEach(Catalog.tools,id:\.name) { tool in
                    toolRow(tool)
                    if tool.name != Catalog.tools.last?.name { Divider() }
                }
            }
        }
    }
}
