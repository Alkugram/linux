import AlkuCalls
import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import LoomUILinux
import TDClient

private(set) var groupCallUI: GroupCallUI?

func installGroupCalls(_ app: AppContext, _ parts: GroupCallParts, shot: Bool) {
    let demo = app.demo != nil
    var engine: GroupCallEngine?, problem = ""
    let fake = FakeGroupEngine()
    // As with private calls: nothing of a real account's video chats runs in a shot.
    if demo { engine = fake } else if !shot {
        do { engine = try TgcallsGroupEngine() } catch { problem = "\(error)" }
    }
    let server = ScriptedGroupServer(id: 7, ownId: app.account.store.myId ?? 1000)
    let send: (TDObject, ((TDObject) -> Void)?) -> Void = { request, completion in
        if demo { server.send(request, completion); return }
        app.account.client.send(request) { result in DispatchQueue.main.async { completion?(result) } }
    }
    let controller = GroupCallController(engine: engine, cameras: parts.cameras, engineProblem: problem, ownId: app.account.store.myId ?? 0, send: send)
    controller.isAllowed = demo || !shot
    controller.answer = demo ? { _ in nil } : { app.account.client.answer($0, timeout: 1) }
    let ui = GroupCallUI(app: app, parts: parts, controller: controller) { send($0, $1) }
    groupCallUI = ui
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in
        raw?(update)
        controller.handle(update)
    }
    app.pane.onJoinCall = { ui.open($0) }
    linkOpener?.openVideoChat = { chat, hash in ui.openLink(chat, inviteHash: hash) }
    installConferences(app, ui, shot: shot)
    if demo { GroupCallDemo(app, ui, server, fake).install() }
}

extension GroupCallUI {
    /// The call's window with its open menus.
    func snapshot() -> (png: [UInt8], width: Int, height: Int)? {
        guard let window, let canvas = window.snapshot() else { return nil }
        let scale = Double(canvas.width) / Double(max(1, window.contentSize.width))
        for case let popup as LoomLinuxWindow in menus?.windows ?? [] {
            guard let picture = popup.snapshot() else { continue }
            canvas.paint(picture.snapshot(), at: Double(popup.frame.minX - window.frame.minX) * scale, Double(popup.frame.minY - window.frame.minY) * scale)
        }
        return (canvas.png(), canvas.width, canvas.height)
    }
}

/// `--group-demo`: a video chat with invented people. Without it a click on Join in demo mode opens the same one.
final class GroupCallDemo {
    private let app: AppContext, ui: GroupCallUI, server: ScriptedGroupServer, engine: FakeGroupEngine
    private let chat: Int64 = 3001
    private var timer: Timer?

    init(_ app: AppContext, _ ui: GroupCallUI, _ server: ScriptedGroupServer, _ engine: FakeGroupEngine) {
        self.app = app
        self.ui = ui
        self.server = server
        self.engine = engine
    }

    private var others: [Int64] { app.account.store.users.values.filter { $0.id != app.account.store.myId && $0.type == "userTypeRegular" }.map(\.id).sorted() }

    func install() {
        let controller = ui.controller
        server.onUpdate = { controller.handle($0) }
        server.onJoined = { [self] in
            fill()
            DispatchQueue.main.async { self.engine.media?.emit(.network(connected: true)); LoomTransaction.flush() }
        }
        if let size = app.option("--group-size")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 { ui.initialSize = CGSize(width: size[0], height: size[1]) }
        PointerScript.views["group"] = { [ui] in [ui.root?.content].compactMap { $0 } + (ui.modals.top.map { [$0.view, $0.chromeView] } ?? []) }
        controller.messageLife = 60
        guard let name = app.option("--group-demo") else { return }
        if app.flag("--group-log") {
            let send = server.onRequest
            server.onRequest = { print("group: \($0)"); send?($0) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.play(name); LoomTransaction.flush() }
    }

    private func fill() {
        let bios = ["Designs the icons", "", "Tests on three desktops", "", "Writes the docs", ""]
        for (i, id) in others.prefix(6).enumerated() {
            server.person(id, ["bio": bios[i], "is_muted_for_all_users": i % 3 == 2, "can_unmute_self": i % 3 == 2])
        }
    }

    private func show(_ endpoint: String, hue: Int, width: Int = 640, height: Int = 480) {
        engine.media?.frames(endpoint: endpoint).push(CallFrame.pattern(width: width, height: height, hue: hue))
    }

    private func speak(_ ids: [Int64], own: Bool = false) {
        timer?.invalidate()
        let sources = ids.map { UInt32(abs($0) % 100_000) }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [engine] _ in
            engine.media?.emit(.levels(sources.map { GroupCallLevel(source: $0, level: 0.6, voice: true) } + (own ? [GroupCallLevel(source: 0, level: 0.5, voice: true)] : [])))
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func play(_ name: String) {
        let ids = others, controller = ui.controller, me = app.account.store.myId ?? 1000
        func join() { ui.open(chat) }
        func later(_ seconds: Double = 0.5, _ body: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { body(); LoomTransaction.flush() } }
        func manage() { server.call["can_be_managed"] = true; server.call["can_toggle_mute_new_participants"] = true; server.call["can_toggle_are_messages_allowed"] = true }
        func own(_ rights: String) {
            app.account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 1, "member_count": 4567, "is_channel": false, "status": ["@type": rights, "is_member": true]]]))
        }
        func videos(_ count: Int) {
            for i in 0..<count {
                server.person(ids[i], ["video_info": ScriptedGroupServer.video("cam\(i)", base: Int64(9000 + i * 100))])
            }
            later(0.2) { for i in 0..<count { self.show("cam\(i)", hue: i) } }
        }
        switch name {
        case "idle": break
        case "connecting": server.onJoined = nil; join()
        case "muted": join()
        case "active": join(); later { controller.toggleMute(); self.speak([ids[0]], own: true) }
        case "speakers": join(); later { self.speak(Array(ids.prefix(2))) }
        case "locked", "hand":
            server.call["mute_new_participants"] = true
            join()
            if name == "hand" { later { controller.toggleMute() } }
        case "video": join(); later { videos(3); controller.toggleCamera(); self.speak([ids[4]]); later(0.3) { controller.camera?.frames.push(CallFrame.pattern(width: 320, height: 240, hue: 4)) } }
        case "video1": join(); later { videos(1) }
        case "pinned": join(); later { videos(3); later(0.3) { self.ui.screen.pin("cam1") } }
        case "screen":
            join()
            later {
                videos(2)
                self.server.person(ids[2], ["screen_sharing_video_info": ScriptedGroupServer.video("desk", base: 9900), "screen_sharing_audio_source_id": 77])
                later(0.2) { self.show("desk", hue: 5, width: 960, height: 540) }
            }
        case "messages":
            join()
            later {
                for (i, text) in ["Can everyone hear me?", "Yes, loud and clear 👍", "Starting in a minute"].enumerated() {
                    self.server.onUpdate?(TDObject("updateNewGroupCallMessage", ["group_call_id": 7, "message": [
                        "@type": "groupCallMessage", "message_id": 500 + i, "sender_id": GroupParticipant.sender(ids[i]), "date": 0,
                        "text": ["@type": "formattedText", "text": text, "entities": []]] as [String: Any]]))
                }
            }
        case "admin": manage(); join()
        case "recording": manage(); join(); later { self.server.change(["record_duration": 65]) }
        case "stream", "waiting":
            server.call["is_rtmp_stream"] = true
            join()
            if name == "stream" {
                later {
                    let frames = CallFrames()
                    self.ui.screen.setStream(frames)
                    later(0.2) { frames.push(CallFrame.pattern(width: 1280, height: 720, hue: 3)) }
                }
            }
        case "scheduled", "scheduled-admin":
            if name == "scheduled-admin" { manage() }
            server.call["scheduled_start_date"] = Int64(Date().timeIntervalSince1970) + 5025
            server.call["is_active"] = false
            join()
        case "new", "new-creator", "rtmp":
            own(name == "new" ? "chatMemberStatusAdministrator" : "chatMemberStatusCreator")
            app.account.store.apply(TDObject("updateChatVideoChat", ["chat_id": chat, "video_chat": ["@type": "videoChat", "group_call_id": 0, "has_participants": false]]))
            server.speakers = [me, chat]
            ui.start(chat)
            if name == "rtmp" { later { self.app.modals.top?.view.handle("cancel") } }
        case "joinas": server.speakers = [me, chat, 3002]; join()
        case "settings": manage(); own("chatMemberStatusCreator"); join(); server.speakers = [me, chat]; later { self.ui.openSettings() }
        case "settings-member": join(); later { self.ui.openSettings() }
        case "settings-stream": manage(); own("chatMemberStatusCreator"); server.call["is_rtmp_stream"] = true; join(); later { self.ui.openSettings() }
        case "menu", "menu-admin":
            if name == "menu-admin" { manage() }
            join()
            later { videos(1); self.ui.menuPoint = CGPoint(x: 120, y: 330); self.ui.openPeerMenu(ids[0]) }
        case "invite": manage(); server.call["mute_new_participants"] = true; join(); later { self.ui.invite() }
        case "leave": manage(); join(); later { _ = self.ui.root?.content.handle("leave"); self.ui.window?.closeRequested() }
        case "conference", "conference-key":
            ui.controller.join(.link("https://t.me/call/example"))
            server.onUpdate?(TDObject("updateGroupCallParticipants", ["group_call_id": 7, "participant_user_ids": ([me] + ids.prefix(6)).map { String($0) } + ["555"]]))
            if name == "conference-key" { later { _ = self.ui.root?.content.handle("toggleConferenceKey") } }
        case "conference-link": ui.openLinkModal("https://t.me/call/example", id: 7, owned: true)
        case "conference-join": server.speakers = Array(ids.prefix(5)); ui.openConference(link: "https://t.me/call/example")
        case "conference-new": ui.newConference()
        case "conference-ring", "conference-message":
            app.demo?.server.push(TDObject("updateNewMessage", ["message": [
                "@type": "message", "id": 990_001, "chat_id": 2001, "sender_id": GroupParticipant.sender(2001), "is_outgoing": false, "date": Int64(Date().timeIntervalSince1970),
                "content": ["@type": "messageGroupCall", "unique_id": "77", "is_active": false, "was_missed": false, "is_video": false, "duration": 0, "other_participant_ids": []] as [String: Any],
            ] as [String: Any]]))
        case "link": ui.openLink(chat, inviteHash: "")
        default: fail("unknown --group-demo \(name)")
        }
    }
}
