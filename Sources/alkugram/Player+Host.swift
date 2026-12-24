import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// The player bar at the top of the chat, with its volume slider, speed menu and playlist (docs/parity.md, P7).
///   --player <message id|last|music>   demo: plays it by a click on its row's button, then --player-do <steps>, comma separated:
///       wait:<s>, click:<previous|play|next|close|mode|volume|rate|track>, seek:<0…1>, hover:<0…1>, hover:volume, rate:<speed>, volume:<0…1>, item:<n>
///       (a row of the playlist), list:<previous|next|playPause|order|repeat>
func installPlayer(_ app: AppContext, voice: VoicePlayback, theme: AppTheme) {
    let bar = PlayerBar(playback: voice, strings: app.strings, palette: { app.palette }, icons: theme.icons, scale: theme.scale)
    theme.generated["playerbar"] = { bar.image($0) }
    theme.generated["playlist-cover"] = { app.history.image(String($0.dropFirst("playlist-cover:".count))) }
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { raw?($0); voice.handle($0) }
    voice.topic = { chat in app.pane.writeChatId == chat ? app.pane.sendDefaults.topic : nil }
    if app.demo != nil { voice.demoFile = { DemoSound.file(for: $0) } }
    let rows = app.history.onRows
    app.history.onRows = { rows?($0); voice.republish() }

    // MARK: The bar
    let view: LoomView, volumeView: LoomView
    let volumeLibraries = Screens.declarations(["audioVolume", "ui"])
    volumeLibraries.implementAction("audioVolume.apply") { args, _ in if let value = args.first?.asDouble { voice.volume = value } }
    do {
        view = try app.makeView("audio.playerbar", libraries: Screens.declarations([]))
        volumeView = try app.makeView("media.volume", libraries: volumeLibraries)
    } catch { fail("audio.playerbar.loom: \(error)") }
    view.hostedLayers = { bar.hostedLayer($0) }
    view.passesThroughUnpainted = true
    LiveRestyle.apply(theme.loomTheme, to: view)
    /// Over the chat, or over a page that covers it.
    func column() -> CGRect {
        let chat = app.shell.chatFrame
        return app.shell.detail == nil ? chat : CGRect(x: chat.minX, y: 0, width: app.shell.bounds.width - chat.minX, height: chat.height)
    }
    let host = FloatingHost(view) { _ in CGRect(x: column().minX, y: 0, width: column().width, height: 110) }
    host.isHidden = true
    app.addOverlay(host)
    func place(_ id: String) -> CGRect? { view.element(id: id).map { view.convert(view.rect(of: $0), to: app.shell) } }
    let volumeHost = FloatingHost(volumeView) { _ in
        let icon = place("volume") ?? .zero
        return CGRect(x: icon.midX - 15, y: 12 + 40 + 6, width: 30, height: 100)
    }
    volumeHost.isHidden = true
    app.addOverlay(volumeHost)

    var chrome = Value.null, width = 0.0
    var playlist: Modal?
    func resize() {
        host.relayout()
        width = Double(column().width)
        view.handle("size", [bar.size(width: width)])
    }
    func publish() {
        let shown = voice.track != nil
        if host.isHidden == shown {
            host.isHidden = !shown
            app.shell.playerHeight = shown ? PlayerBar.height : 0
            layoutChatActions()
            if !shown { volumeHost.isHidden = true; bar.setExpanded(false); bar.hovered = nil }
        }
        if let next = bar.chrome() {
            if width != Double(column().width) { resize() }
            if next != chrome { chrome = next; view.handle("chrome", [next]) }
            if !volumeHost.isHidden { volumeView.runtime.set("volume", .double(voice.volume)) }
            view.runtime.set("progress", .double(voice.progress))
            view.runtime.set("fetching", .bool(voice.status == .loading))
            view.runtime.set("ranges", .list(voice.status == .loading ? [.list([.double(0), .double(voice.fetched)])] : []))
            view.runtime.set("tooltip", bar.tooltip())
            view.runtime.set("preview", bar.hovered.map { .double($0) } ?? .null)
        } else {
            chrome = .null
            if let playlist { app.modals.cancel(playlist) }
        }
        bar.publishPlaylist()
        bar.transportChanged()
    }
    voice.onChange = { publish(); mediaPlayback.soundChanged() }
    bar.onExpansion = { resize(); LoomTransaction.flush() }
    app.onChatLayout { if voice.track != nil { resize(); publish() } }
    let size = app.shell.onChatSize
    app.shell.onChatSize = { size?($0); if voice.track != nil { resize() } }
    app.onTheme { _ in chrome = .null; publish() }

    func openRates() {
        let icon = place("rate") ?? .zero
        if !inWindowMenus {
            // The Mac's menu: a slider from 0.2 to 2.5, the speed, Set to Default.
            nativeMenus.fields = ["playerRate": ["kind": .string("slider"), "value": .double(voice.rate), "min": .double(0.2), "max": .double(2.5)]]
            nativeMenus.onSlide = { value in
                let rate = MediaViewer.snappedRate(value)
                voice.rate = rate
                nativeMenus.update("playerRate", ["value": .double(rate)])
                nativeMenus.update("playerSpeed", ["title": .string(MediaViewer.rateText(rate))])
                LoomTransaction.flush()
            }
            var items = [MenuItem("playerRate", "", "", kind: .info), MenuItem("playerSpeed", "", MediaViewer.rateText(voice.rate), kind: .info)]
            if voice.rate != 1 { items += [.separator, MenuItem("reset", "PlaybackSpeed.SetToDefault", "Set to Default", icon: "menu_reset")] }
            app.showMenu(items, at: CGPoint(x: icon.minX, y: icon.maxY + 8)) { if $0 == "reset" { voice.rate = 1 } }
            return
        }
        // Without native menus: the usual speeds.
        var items = [0.5, 0.8, 1, 1.2, 1.5, 1.7, 2, 2.5].map { MenuItem("\($0)", "", String(format: "%.1fx", $0), icon: abs(voice.rate - $0) < 0.01 ? "menu_check" : "") }
        if voice.rate != 1 { items.append(MenuItem("1.0", "PlaybackSpeed.SetToDefault", "Set to Default")) }
        app.showMenu(items, at: CGPoint(x: icon.minX, y: icon.maxY + 8)) { if let rate = Double($0) { voice.rate = rate } }
    }
    func openPlaylist() {
        playlist = app.modals.open("audio.playerlist", libraries: ["audioPlaylist", "media"], implement: { bar.installPlaylist(into: $0) }) { _ in playlist = nil }
        guard let list = playlist?.view else { return }
        list.hostedLayers = { bar.hostedLayer($0) }
        bar.onScroll = { [weak list] offset, id in
            guard let list, let scroll = list.firstScroll() else { return }
            // A track is brought to the middle of the list.
            let y = id == nil ? offset : max(0, offset - Double(scroll.frame.height) / 2 + 25)
            list.scroll(scroll, toOffset: CGFloat(y), animated: id != nil)
        }
        bar.onStepped = { [weak list] id in list?.handle("steppedToTrack", [.string(id)]) }
        LoomTransaction.flush()
    }
    func openMessage() {
        guard let track = voice.track else { return }
        if let user = voice.queue.profile { app.openProfile(user); return }
        if app.pane.chatId != track.chatId { app.openChat(track.chatId) }
        app.revealMessage(track.messageId)
    }
    view.onEmit = { name, args in
        switch name {
        case "message": openMessage()
        case "control":
            switch args.first?.asString {
            case "play": if voice.status == .loading { voice.stop() } else { voice.togglePause() }
            case "previous": voice.previous()
            case "next": voice.next()
            case "close": voice.stop()
            case "volume": voice.toggleMute()
            case "rate": openRates()
            case "mode": openPlaylist()
            default: break
            }
        case "hover" where args.first?.asString == "volume":
            volumeView.runtime.set("volume", .double(voice.volume))
            volumeHost.relayout()
            volumeHost.isHidden = false
        case "seek": if let x = args.first?.asDouble { voice.seek(x) }
        case "scrub": bar.hovered = args.first?.asDouble; publish()
        default: break
        }
    }
    let pointer = app.window.onPointer
    app.window.onPointer = { event in
        pointer?(event)
        guard voice.track != nil, [.mouseMoved, .leftMouseDragged, .leftMouseUp].contains(event.type) else { return }
        let point = event.locationInWindow, inBar = CGPoint(x: point.x - column().minX, y: point.y)
        let over = bar.isOverLine(inBar, width: width)
        if event.type != .leftMouseDragged {
            bar.setExpanded(over)
            if !over, bar.hovered != nil { bar.hovered = nil; publish() }
        }
        // The slider stays while the pointer is on it or on its button.
        if !volumeHost.isHidden, event.type == .mouseMoved, let icon = place("volume") {
            let zone = CGRect(x: icon.midX - 21, y: icon.minY - 4, width: 42, height: 58 + 106 - icon.minY)
            if !zone.contains(point) { volumeHost.isHidden = true }
        }
    }
    bar.onSearchArtist = { artist in
        app.modals.closeAll()
        setSearch(artist)
    }
    func inputAudio(_ track: PlayerTrack, _ file: Int64) -> [String: Any] {
        ["@type": "inputAudio", "audio": ["@type": "inputFileId", "id": file] as [String: Any], "duration": Int(track.duration), "title": track.audio?.string("title") ?? "",
         "performer": track.audio?.string("performer") ?? ""]
    }
    bar.onSendToSelf = { track in
        guard app.demo != nil || shot == nil, let me = app.account.store.myId else { return }
        if voice.queue.profile != nil {
            // A profile's song is in no message to forward.
            guard let file = track.file?.int("id") else { return }
            app.account.client.send(TDObject("sendMessage", ["chat_id": me, "input_message_content": ["@type": "inputMessageAudio", "audio": inputAudio(track, file)] as [String: Any]])) {
                if $0.type == "error" { app.modals.toast($0.string("message") ?? "") }
            }
            return
        }
        for request in SendOptions().forward([track.messageId], from: track.chatId, to: me, asCopy: true) { app.account.client.send(request) }
    }
    bar.onSave = { track in
        guard app.demo != nil || shot == nil, let file = track.file?.int("id") else { return }
        app.account.client.send(TDObject("addProfileAudio", ["audio": inputAudio(track, file)])) { if $0.type == "error" { app.modals.toast($0.string("message") ?? "") } }
    }
    /// The user's own profile. The list is asked for again when TDLib did it, or said no.
    func edit(_ request: TDObject) {
        guard app.demo != nil || shot == nil, let me = app.account.store.myId else { return }
        app.account.client.send(request) { answer in
            if answer.type == "error" { app.modals.toast(answer.string("message") ?? "") }
            voice.loadProfile(me)
        }
    }
    bar.onRemove = { track in
        guard let file = track.file?.int("id") else { return }
        // The last one: nothing is left to play.
        if voice.queue.tracks.count == 1 { voice.stop() }
        edit(TDObject("removeProfileAudio", ["file_id": file]))
    }
    bar.onMove = { track, after in
        guard let file = track.file?.int("id") else { return }
        edit(TDObject("setProfileAudioPosition", ["file_id": file, "after_file_id": after?.file?.int("id") ?? 0]))
    }
    publish()

    // MARK: Demo
    guard app.demo != nil, let which = app.option("--player") else { return }
    app.after(1.2) {
        func send(_ type: LoomInputEvent.EventType, _ point: CGPoint) {
            app.window.sendEvent(LoomInputEvent(type: type, locationInWindow: point, timestamp: ProcessInfo.processInfo.systemUptime, window: app.window))
            LoomTransaction.flush()
        }
        func click(_ point: CGPoint) { send(.mouseMoved, point); send(.leftMouseDown, point); send(.leftMouseUp, point) }
        func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        func report(_ step: String) {
            guard let track = voice.track else { print("alkugram: player \(step): stopped"); return }
            print("alkugram: player \(step): \(voice.status) \(track.id) “\(track.title)” \(voice.queue.index + 1)/\(voice.queue.tracks.count) at \(String(format: "%.1f of %.1f", voice.position, voice.duration)) rate \(voice.rate) volume \(voice.volume) \(voice.queue.order) \(voice.queue.repeats)")
        }
        guard let chat = app.pane.chatId else { return }
        let types = which == "music" ? ["messageAudio"] : ["messageVoiceNote", "messageAudio"]
        guard let id = Int64(which) ?? app.account.history.messages(chat).last(where: { types.contains($0.contentType) })?.id else { print("alkugram: player: no such message"); return }
        app.revealMessage(id)
        await wait(0.6)
        // A real click on the row's round button.
        func rowButton() -> CGPoint? {
            for key in app.history.rows(forMessage: id) {
                guard let row = historyView.element(id: "m\(key)").map({ historyView.rect(of: $0) }), case let .record(record)? = app.history.presentations[key],
                      case let .record(audio)? = record["audio"], let x = audio["cx"]?.asDouble, let y = audio["cy"]?.asDouble else { continue }
                return historyView.convert(CGPoint(x: row.minX + x + 20, y: row.minY + y + 20), to: app.shell)
            }
            return nil
        }
        if let point = rowButton() { click(point); print("alkugram: player: clicked the row at \(Int(point.x)),\(Int(point.y))") } else { voice.toggle(chatId: chat, messageId: id) }
        await wait(0.4)
        report("start")
        for step in (app.option("--player-do") ?? "").split(separator: ",") {
            let parts = step.split(separator: ":").map(String.init), text = parts.count > 1 ? parts[1] : "", value = Double(text)
            func middle(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
            switch parts[0] {
            case "wait": await wait(value ?? 0)
            case "click": if let r = place(text) { click(middle(r)) } else { print("alkugram: player: no \(text)") }
            case "seek", "hover":
                if text == "volume", let r = place("volume") { send(.mouseMoved, middle(r)); break }
                guard let r = place("progress"), let value else { continue }
                send(.mouseMoved, CGPoint(x: r.minX + 1, y: r.midY))
                await wait(0.4)
                let line = place("progress") ?? r, point = CGPoint(x: line.minX + line.width * CGFloat(value), y: line.midY)
                if parts[0] == "seek" { click(point) } else { send(.mouseMoved, point) }
            case "rate": voice.rate = value ?? 1
            case "volume": voice.volume = value ?? 1
            case "item", "list":
                guard let list = playlist?.view else { print("alkugram: player: no playlist"); continue }
                let name = parts[0] == "list" ? text : voice.queue.tracks[min(voice.queue.tracks.count - 1, Int(value ?? 0))].id
                if let e = list.element(id: name) { click(middle(list.convert(list.rect(of: e), to: app.shell))) } else { print("alkugram: player: no \(name)") }
            default: print("alkugram: player: unknown step \(step)")
            }
            await wait(0.35)
            report(String(step))
        }
    }
}
