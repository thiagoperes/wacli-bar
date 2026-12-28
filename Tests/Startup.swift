#if MCP_TEST && LOCAL_HTTP
import SwiftUI
import AppKit

@main @MainActor struct Startup {
    static func main() async throws {
        let home = Access.local.home
        precondition(home.lastPathComponent.hasPrefix("wa-ui-"))
        let setup = SetupState()
        let client = Client(executable:home.appendingPathComponent("unavailable"),store:home.appendingPathComponent(".wacli"))
        let model = Model(client:client,prefs:UserDefaults(suiteName:"local.waclibar.startup.test")!)
        model.onStatus = { _ in setup.account(linked:model.linked) }
        model.check(autoStart:true)
        model.opened()
        precondition(model.issue == nil && !model.linked && !model.checking && model.job == nil)
        precondition(!setup.testing && setup.http.port == 0 && !FileManager.default.fileExists(atPath:Access.local.directory.path))
        print("PASS fresh launch with no helper, server, grants or network")
        _ = NSApplication.shared
        func render<V:View>(_ view:V,_ name:String) throws {
            let frame = NSHostingView(rootView:view.environment(\.colorScheme,.light))
            frame.appearance = NSAppearance(named:.aqua)
            frame.setFrameSize(frame.fittingSize)
            frame.layoutSubtreeIfNeeded()
            guard let bitmap = frame.bitmapImageRepForCachingDisplay(in:frame.bounds) else { fatalError() }
            frame.cacheDisplay(in:frame.bounds,to:bitmap)
            try bitmap.representation(using:.png,properties:[:])!.write(to:home.appendingPathComponent(name+".png"))
        }
        try render(Panel(model:model,close:{}),"welcome")
        let access = Access.local
        try access.allow(.other)
        precondition(!access.mediaAllowed(.other))
        try access.setMedia(.other,enabled:true)
        let token = Permission(.other,access:access,media:true)!
        precondition(token.valid && access.mediaAllowed(.other))
        let data = Data("private attachment".utf8)
        let temporary = try MediaFiles.expose(data,mime:"text/plain",profile:.other,token:RequestState())
        let second = try MediaFiles.expose(data,mime:"text/plain",profile:.grok,token:RequestState())
        MediaFiles.clean(revoke:.other)
        precondition(!FileManager.default.fileExists(atPath:temporary.path))
        precondition(FileManager.default.fileExists(atPath:second.path))
        MediaFiles.clean(revoke:.grok)
        try access.revoke(.other)
        try access.allow(.other)
        precondition(!token.valid && !access.mediaAllowed(.other))
        try access.revoke(.other)
        print("PASS attachment grant is opt-in and does not survive reconnection")
        let note = home.appendingPathComponent("voice.ogg")
        if FileManager.default.fileExists(atPath:note.path) {
            let sound = try MediaAudio.playback(note,start:0,token:RequestState())
            precondition(sound.0["text"] == nil && sound.1["mimeType"] as? String == "audio/wav")
            let decoded = Data(base64Encoded:sound.1["data"] as! String)!
            precondition(decoded.prefix(4)==Data("RIFF".utf8) && decoded.count > 44)
            print("PASS local Ogg player decoding and per-client file cleanup")
        }
        model.linked = true
        model.online = true
        model.job = .sync
        model.messages = ["image","audio","document","video"].enumerated().map { n,kind in
            Message(ChatJID:"sample",MsgID:"m" + String(n),ChatName:["Hiking club","Lucia","Design team","Mina"][n],SenderName:"",Timestamp:Date().ISO8601Format(),FromMe:false,DisplayText:"",Text:"",MediaType:kind,MediaCaption:["Trail map for Saturday","","","Sunrise"][n],Filename:n == 2 ? "Brief.pdf" : "",Revoked:false)
        }
        try render(Panel(model:model,close:{}),"recent")
        try access.allow(.grok)
        setup.account(linked:true)
        setup.section = .grok
        try render(SetupPage(state:setup,model:model).frame(width:834,height:640),"setup")
        try access.revoke(.grok)
        model.onStatus = nil
    }
}
#endif
