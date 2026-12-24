import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import TDClient

/// A voice or video message that can be played once plays alone over the window (SingleTimeMediaViewer, chat.view_once.loom),
/// not in its row or in the player.
public final class SingleTimeMedia {
    private let account: Account
    private let history: ChatHistoryLibrary
    private let modals: ModalHost
    /// Playing files without a server: the demo's sounds.
    public var demoFile: ((HistoryMessage) -> String?)?
    /// The media falls to dust as it closes: its frame in the modals' view, and the corner radius.
    public var onDust: ((CGRect, CGFloat) -> Void)?
    /// The video's sound started or ended.
    public var onSound: (() -> Void)?
    public var palette: () -> Palette

    private var modal: Modal?
    private var player: SoundPlayer?
    private var key = "", began = false
    /// Keeps the file readable: Telegram deletes it as soon as the message counts as opened.
    private var file: FileHandle?
    private var waiting: (message: HistoryMessage, file: Int64)?
    private var exists: ((Value) -> Void)?

    public init(account: Account, history: ChatHistoryLibrary, modals: ModalHost, palette: @escaping () -> Palette) {
        self.account = account
        self.history = history
        self.modals = modals
        self.palette = palette
    }

    public var isOpen: Bool { modal != nil }
    /// Draws the video message (MediaPlayback).
    public var layers: ((Element) -> LoomHostedLayer?)?
    /// Where the open video message's sound is.
    public func sound(of key: String) -> Double? { key == self.key ? player?.position : nil }

    /// Only these; a secret chat's play in their rows, and their own timer ends them.
    public static func plays(_ message: HistoryMessage) -> Bool {
        message.isOnce && message.delivery == .sent && message.deletedAt == nil && !HistoryStore.isSecret(message.chatId)
            && ["messageVoiceNote", "messageVideoNote"].contains(message.contentType)
    }

    static func media(_ message: HistoryMessage) -> TDObject? {
        message.content?.object("voice_note")?.object("voice") ?? message.content?.object("video_note")?.object("video")
    }

    public func open(_ message: HistoryMessage) {
        guard modal == nil, Self.plays(message) else { return }
        let media = Self.media(message)
        if let path = media.flatMap({ account.files.state($0).path }).flatMap({ FileManager.default.fileExists(atPath: $0) ? $0 : nil }) ?? demoFile?(message) {
            waiting = nil
            show(message, path)
        } else if demoFile == nil, let id = media?.int("id") {
            // It is loaded first, and opens when it is here.
            waiting = (message, id)
            account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 32, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] _ in
                guard let self, let waiting = self.waiting, waiting.file == id else { return }
                self.waiting = nil
                if self.account.files.state(media).path != nil, self.history.chatId == message.chatId { self.open(message) }
            }
        }
    }

    private func show(_ message: HistoryMessage, _ path: String) {
        file = FileHandle(forReadingAtPath: path)
        let readable = file.map { "/proc/self/fd/\($0.fileDescriptor)" } ?? path
        guard let player = SoundPlayer(path: readable) ?? SoundPlayer(path: path) else {
            print("alkugram: one-time message: cannot decode the file")
            file = nil
            return
        }
        let voice = message.contentType == "messageVoiceNote", colors = palette()
        key = "\(message.chatId):\(message.id)"
        began = false
        self.player = player
        let ink = colors["fileActivityForegroundBubble_outgoing"].hex, disc = colors["fileActivityBackgroundBubble_outgoing"].hex
        let samples = ChatHistoryLibrary.waveformSamples(message.content?.object("voice_note")?.string("waveform"))
        let wave = "media:files:wave:150x20:\(disc):" + samples.map { String($0 >> 4, radix: 16) + String($0 & 15, radix: 16) }.joined()
        let clip = demoFile == nil ? readable : ChatHistoryLibrary.demoClip("round.mp4") ?? ""
        let still = message.content?.object("video_note").flatMap { history.visualThumbnail($0, key: key) } ?? ""
        let state: [String: Value] = [
            "audioVoiceFlags": .list(voice ? [.bool(true)] : []), "incoming": .bool(message.isIncoming),
            "look": .record(["disc": .string(disc), "ink": .string(ink), "fill": .string(ChatHistoryLibrary.blended(colors.outgoingBubble).hex),
                             "wave": .string(voice ? wave : ""), "player": .string(voice ? "" : "round:\(key)|\(clip)|\(still)")]),
            "play": play(started: false),
        ]
        let account = account
        modal = modals.open("chat.view_once", state: state, libraries: ["viewOnce"], implement: { [weak self] libraries in
            libraries.implementSource("viewOnce.exists") { _, _, emit in
                self?.exists = emit
                emit(.bool(true))
                return { self?.exists = nil }
            }
            libraries.implementAction("viewOnce.consume") { _, call in
                account.client.send(TDObject("openMessageContent", ["chat_id": message.chatId, "message_id": message.id]))
                call.reply()
            }
            libraries.implementAction("viewOnce.stop") { _, call in self?.finished(); call.reply() }
            libraries.implementAction("viewOnce.dust") { _, call in self?.dust(voice); call.reply() }
        }) { [weak self] _ in self?.close() }
        guard let modal else { close(); return }
        let own = modal.view.hostedLayers
        modal.view.hostedLayers = { [weak self] element in
            guard element.style.image.hasPrefix(OnceSparksLayer.prefix) else { return self?.layers?(element) ?? own?(element) }
            return OnceSparksLayer { self?.progress ?? 1 }
        }
        player.play()
        onSound?()
        MediaClock.shared.add(self) { [weak self] _ in self?.tick() }
        tick()
    }

    private var progress: Double {
        guard let player, player.duration > 0 else { return 0 }
        return max(0, min(1, player.position / player.duration))
    }

    private func play(started: Bool) -> Value {
        let duration = player?.duration ?? 0, left = max(0, duration - (player?.position ?? 0))
        if started, !began { began = true; deadline = Date().timeIntervalSince1970 + left }
        return .record(["left": .string(ChatHistoryLibrary.duration(Int(left.rounded(.up)))), "progress": .num(progress),
                        "deadline": .num(began ? deadline : .infinity), "duration": .num(max(0.1, duration))])
    }
    private var deadline = 0.0

    private func tick() {
        guard let modal, let player else { return }
        modal.view.runtime.set("play", play(started: player.isPlaying))
        if player.ended { finished() }
    }

    /// The document says goodbye (`dust`) and closes.
    private func finished() {
        MediaClock.shared.remove(self)
        player?.pause()
        if let modal { _ = modal.view.handle("finish") }
    }

    private func dust(_ voice: Bool) {
        guard let view = modal?.view, Motion.allowed, let element = view.element(id: "media") else { return }
        onDust?(view.convert(view.rect(of: element), to: modals.view), voice ? 20 : 125)
    }

    private func close() {
        MediaClock.shared.remove(self)
        player?.pause()
        player = nil
        modal = nil
        key = ""
        file = nil
        exists = nil
        onSound?()
    }

    /// The other side, or another device, deleted it.
    public func handle(_ update: TDObject) {
        guard modal != nil, update.type == "updateDeleteMessages", update.bool("is_permanent"), !update.bool("from_cache"), let chat = update.int("chat_id") else { return }
        let ids = (update["message_ids"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value ?? ($0 as? Int64) }
        if ids.contains(where: { key == "\(chat):\($0)" }) { exists?(.bool(false)) }
    }
}

/// SparksView: the sparks at the end of a one-time voice's waveform, as it burns down.
final class OnceSparksLayer: LoomHostedLayer {
    static let prefix = "viewOnce:sparks:"
    struct Spark { var x, y, dx, dy, speed, life, born: Double }
    let layer = LoomCALayer()
    private let progress: () -> Double
    private var sparks: [Spark] = [], height = 0.0, pending = 0.0, last: Double?
    private var size = CGSize.zero, scale = 2.0, color = RGBA(1, 1, 1), playable = false

    init(progress: @escaping () -> Double) { self.progress = progress }
    deinit { MediaClock.shared.remove(self) }

    var playsMedia: Bool { true }
    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        self.size = size
        self.scale = Double(scale)
        layer.contentsScale = scale
        if let own = RGBA(String(element.style.image.dropFirst(Self.prefix.count))) { color = own }
    }
    func setPlayable(_ playable: Bool) {
        guard playable != self.playable else { return }
        self.playable = playable
        if playable, Motion.allowed { MediaClock.shared.add(self) { [weak self] now in self?.tick(now) } } else { MediaClock.shared.remove(self) }
    }

    var count: Int { sparks.count }

    func step(_ now: Double) {
        let dt = min(1.0 / 20, max(0, now - (last ?? now - 1.0 / 60)))
        last = now
        let keep = pow(0.9, dt * 60)
        height = height * keep + 5 * (1 - keep)
        let x = 5 + Double(size.width) * (1 - progress()) - 4, y = 18 + 1 - height * Double.random(in: 0..<1)
        sparks.removeAll { now - $0.born > $0.life }
        for i in sparks.indices {
            sparks[i].x += sparks[i].dx * sparks[i].speed * dt
            sparks[i].y += sparks[i].dy * sparks[i].speed * dt
        }
        pending += 3 * dt * 60
        let count = Int(pending)
        pending -= Double(count)
        for _ in 0..<count {
            let angle = (Double.random(in: 0..<100) - 65) * .pi / 180
            sparks.append(Spark(x: x, y: y, dx: cos(angle), dy: sin(angle), speed: 40 + Double.random(in: 0...2), life: 0.65 + Double.random(in: 0..<1), born: now))
        }
    }

    private func tick(_ now: Double) {
        guard size.width > 0 else { return }
        step(now)
        let w = Int(Double(size.width) * scale), h = Int(Double(size.height) * scale)
        guard let canvas = Canvas(width: w, height: h) else { return }
        for spark in sparks {
            let t = min(1, (now - spark.born) / spark.life), alpha = (1 - t) * (1 - t)
            let dot = PathBuilder(), radius = 0.7 * scale
            for i in 0..<10 {
                let angle = Double(i) / 10 * 2 * .pi, x = spark.x * scale + radius * cos(angle), y = spark.y * scale + radius * sin(angle)
                if i == 0 { dot.moveTo(x, y) } else { dot.lineTo(x, y) }
            }
            dot.close()
            canvas.fillPath(dot, false, color.withAlpha(color.a * alpha).canvas)
        }
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.contents = LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
        LoomCATransaction.commit()
    }
}
