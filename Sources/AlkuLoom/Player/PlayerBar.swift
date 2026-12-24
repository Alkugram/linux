import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The player bar over the chat (InlineAudioPlayerView, audio.playerbar.loom) and the playlist behind its list button
/// (AudioPlayerListLoomLibrary, audio.playerlist.loom), both showing one VoicePlayback.
public final class PlayerBar {
    public let playback: VoicePlayback
    let strings: Strings
    let palette: () -> Palette
    let icons: IconStore
    let scale: Double

    /// The bar's height with the 12 points above it.
    public static let height: CGFloat = 52
    /// The pointer over the line makes it thicker: 0 to 1, over 0.2 s.
    public private(set) var expansion = 0.0
    private var expands = false, expandedAt = 0.0
    public var hovered: Double?

    public var onExpansion: (() -> Void)?
    // Asked by the playlist.
    public var onSearchArtist: ((String) -> Void)?
    public var onSave: ((PlayerTrack) -> Void)?
    /// The user's own profile: a song taken out, or put after another (nil: first).
    public var onRemove: ((PlayerTrack) -> Void)?
    public var onMove: ((PlayerTrack, PlayerTrack?) -> Void)?
    public var onSendToSelf: ((PlayerTrack) -> Void)?
    /// Scrolls the playlist (offset, or the track to centre).
    public var onScroll: ((Double, String?) -> Void)?
    /// Tells the playlist's document that a step went to a track.
    public var onStepped: ((String) -> Void)?

    public init(playback: VoicePlayback, strings: Strings, palette: @escaping () -> Palette, icons: IconStore, scale: Double) {
        self.playback = playback
        self.strings = strings
        self.palette = palette
        self.icons = icons
        self.scale = scale
    }

    // MARK: The bar

    static func rateText(_ rate: Double) -> String { String(format: "%.1fx", rate) }

    /// `playerbar:rate:<text>:<dim or on>`, drawn as the Mac's optionsRateImage.
    public func image(_ name: String) -> LoomCGImage? {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count == 4, parts[1] == "rate" else { return nil }
        return RateBadge.image(parts[2], icons: icons, scale: scale, color: palette()[parts[3] == "dim" ? "darkGrayText" : "text"])
    }

    /// The bar's `chrome` event.
    public func chrome() -> Value? {
        guard let track = playback.track else { return nil }
        let queue = playback.queue, colors = palette(), rate = playback.rate, muted = playback.volume == 0
        func icon(_ id: String, _ image: String, x: Double, label: String, value: String = "", enabled: Bool = true, hover: Bool = false, menu: Bool = false) -> Value {
            let size = id == "rate" ? icons.size("icon.playspeed") : icons.size(image)
            return .record(["id": .string(id), "image": .string(image), "w": .double(Double(size.width)), "h": .double(Double(size.height)), "x": .double(x),
                            "label": .string(label), "value": .string(value), "enabled": .bool(enabled), "hover": .bool(hover), "menu": .bool(menu)])
        }
        func width(_ name: String) -> Value { .double(Double(icons.size(name).width)) }
        let previous = queue.previousEnabled ? "icon.player.previous" : "icon.player.previousOff", next = queue.nextEnabled ? "icon.player.next" : "icon.player.nextOff"
        let volume = muted ? "icon.player.volumeOff" : "icon.player.volume"
        var controls = [
            icon("previous", previous, x: 10, label: strings("VoiceOver.Common.Previous"), enabled: queue.previousEnabled),
            icon("next", next, x: 54 + Double(icons.size(previous).width), label: strings("VoiceOver.Common.Next"), enabled: queue.nextEnabled),
            icon("close", "icon.player.close", x: 0, label: strings("VoiceOver.Common.Close")),
        ]
        if track.isMusic { controls.append(icon("mode", "icon.player.list", x: 0, label: strings("VoiceOver.Common.Playlist"))) }
        controls.append(icon("volume", volume, x: 0, label: strings("VoiceOver.Common.Volume"), value: muted ? strings("VoiceOver.Common.Muted") : "", hover: true))
        controls.append(icon("rate", "playerbar:rate:\(Self.rateText(rate)):\(rate == 1 ? "dim" : "on")", x: 0, label: strings("VoiceOver.Common.PlaybackSpeed"),
                             value: Self.rateText(rate), menu: true))
        func hex(_ color: RGBA, _ alpha: Double = 1) -> Value { .string(color.withAlpha(color.a * alpha).hex) }
        return .record([
            "title": .string(track.title.isEmpty ? track.artist : track.title), "artist": .string(track.title.isEmpty ? "" : track.artist), "animated": .bool(false),
            "artistColor": hex(colors["darkGrayText"]), "canOpen": .bool(true), "controls": .list(controls), "previous": width(previous), "next": width(next),
            "dismiss": width("icon.player.close"), "mode": track.isMusic ? width("icon.player.list") : .double(0), "volume": width(volume), "rate": width("icon.playspeed"),
            "playLabel": .string(strings(playback.isPlaying ? "VoiceOver.Common.Pause" : "VoiceOver.Common.Play")), "fetchTint": hex(colors["grayTransparent"]),
            "rangeColor": hex(colors["text"], 0.3), "previewColor": hex(colors["text"], 0.25),
        ])
    }

    /// The bar's `size` event (InlineAudioPlayerView.layout): the line is 2 points, 6 under the pointer.
    public func size(width: Double) -> Value {
        let e = expansion, height = 40 + 14 * e, t = 2 + 4 * e, line = t + 2 * (t + 2) * e
        return .record(["width": .double(max(0, width - 24)), "height": .double(height), "lineY": .double(height - line), "lineHeight": .double(line),
                        "thickness": .double(t), "expansion": .double(e)])
    }

    /// Whether a point of the bar's view is over its line.
    public func isOverLine(_ point: CGPoint, width: Double) -> Bool {
        let height = 40 + 14 * expansion, t = 2 + 4 * expansion, line = t + 2 * (t + 2) * expansion
        return CGRect(x: 32, y: 12 + height - line - 6, width: max(0, width - 64), height: line + 12).contains(point)
    }

    public func setExpanded(_ on: Bool) {
        guard on != expands else { return }
        expands = on
        expandedAt = MediaClock.now()
        MediaClock.shared.add(self) { [weak self] now in
            guard let self else { return }
            let from = self.expansion, step = (now - self.expandedAt) / 0.2
            self.expandedAt = now
            self.expansion = max(0, min(1, from + (self.expands ? step : -step)))
            if self.expansion == (self.expands ? 1 : 0) { MediaClock.shared.remove(self) }
            self.onExpansion?()
        }
    }

    /// The time under the pointer, beside the line.
    public func tooltip() -> Value {
        guard let hovered, playback.duration > 0 else { return .null }
        let text = ChatHistoryLibrary.duration(Int(playback.duration * hovered)) + " / " + ChatHistoryLibrary.duration(Int(playback.duration))
        let font = LoomShapedFont.systemFont(ofSize: 12)
        return .record(["spans": .list([.record(["text": .string(text), "size": .double(12), "color": .string(palette()["text"].hex)])]),
                        "width": .double(Double(ceil(ChatPaneLibrary.width(text, font))) + 1), "fraction": .double(hovered), "label": .string(text)])
    }

    private struct WeakTransport { weak var layer: TransportLayer? }
    private var transports: [WeakTransport] = []
    /// The player changed: the play buttons turn, wherever they stand.
    public func transportChanged() { for entry in transports { entry.layer?.tick() } }

    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        switch element.style.image {
        case "playerbar:play", "audioPlaylist:playPause":
            let layer = TransportLayer(bar: self)
            transports.removeAll { $0.layer == nil }
            transports.append(WeakTransport(layer: layer))
            return layer
        default: return nil
        }
    }

    /// Play turning into pause and back (AudioTransportPlayback: playlist_play_pause.tgs, playlist_pause_play.tgs).
    final class TransportLayer: LoomHostedLayer {
        let layer = LoomCALayer()
        private unowned let bar: PlayerBar
        private var size = CGSize.zero, scale: CGFloat = 2
        private var showsPause: Bool?, turned = -Double.infinity, frame = 0, shown = ""

        init(bar: PlayerBar) {
            self.bar = bar
            layer.contentsGravity = .resizeAspect
        }

        deinit { MediaClock.shared.remove(self) }

        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
            self.size = size
            self.scale = scale
            layer.contentsScale = scale
            shown = ""
            tick()
        }

        /// The player started, stopped, or a picture of the turn is due. The clock runs only while the button turns.
        func tick() {
            let pause = bar.playback.isPlaying || bar.playback.status == .loading
            guard size.width > 0, let lottie = TintedLottie(pause ? "playlist_play_pause" : "playlist_pause_play", "tgs") else { return }
            let now = MediaClock.now()
            // By the time, not by the ticks: a slow computer still ends it in its 60 pictures a second.
            if showsPause != pause { turned = showsPause == nil ? -.infinity : now; showsPause = pause }
            frame = turned.isFinite ? min(lottie.frames - 1, Int((now - turned) * 60)) : lottie.frames - 1
            if frame < lottie.frames - 1 { if !MediaClock.shared.moves(self) { MediaClock.shared.add(self, quiet: true) { [weak self] _ in self?.tick() } } } else { MediaClock.shared.remove(self) }
            let color = bar.palette()["text"], name = "\(pause) \(frame) \(color.hex)"
            guard name != shown else { return }
            shown = name
            layer.setPicture(lottie.image(frame: frame, side: size.width, scale: scale, color: color))
            MediaClock.shared.changed()
        }
    }

    // MARK: The playlist

    private var emitters: [UUID: (kind: String, emit: (Value) -> Void)] = [:]
    private var anchor = ""
    private var last: [String: Value] = [:]

    public func installPlaylist(into libraries: LoomLibraries) {
        anchor = playback.track?.id ?? ""
        for kind in ["tracks", "playback", "savedIds"] {
            libraries.implementSource("audioPlaylist." + kind) { [weak self] _, _, emit in
                guard let self else { return {} }
                let id = UUID()
                self.emitters[id] = (kind, emit)
                emit(self.record(kind))
                return { [weak self] in self?.emitters[id] = nil }
            }
        }
        libraries.implementSource("audioPlaylist.scrollPosition") { args, _, emit in emit(args.first ?? .num(0)); return {} }
        libraries.implementAction("audioPlaylist.scrollToTrack") { [weak self] args, _ in self?.onScroll?(args.first?.asDouble ?? 0, args.count > 1 ? args[1].asString : nil) }
        libraries.implementAction("audioPlaylist.control") { [weak self] args, _ in
            guard let self else { return }
            switch args.first?.asString {
            case "previous": self.playback.previous()
            case "next": self.playback.next()
            case "playPause": self.playback.togglePause()
            case "order": self.playback.nextOrder()
            case "repeat": self.playback.nextRepeat()
            default: return
            }
            if args.count > 1, args[1].isTruthy, let id = self.playback.track?.id { self.onStepped?(id) }
        }
        libraries.implementAction("audioPlaylist.seek") { [weak self] args, _ in if let x = args.first?.asDouble { self?.playback.seek(x) } }
        libraries.implementAction("audioPlaylist.page") { [weak self] args, _ in self?.playback.page(args.first?.asString ?? "") }
        libraries.implementAction("audioPlaylist.searchArtist") { [weak self] args, _ in if let artist = args.first?.asString { self?.onSearchArtist?(artist) } }
        libraries.implementAction("audioPlaylist.setSaved") { [weak self] args, _ in
            // A row is named by its track, the playing song by its file.
            guard let self, args.count > 1, let track = self.track(args[0]) ?? self.playback.track.flatMap({ self.saveId($0) == args[0].text ? $0 : nil }) else { return }
            if args[1].isTruthy { self.onSave?(track) } else if self.isOwn { self.onRemove?(track) }
        }
        libraries.implementAction("audioPlaylist.sendToSelf") { [weak self] args, _ in if let self, let first = args.first, let track = self.track(first) { self.onSendToSelf?(track) } }
        libraries.implementAction("audioPlaylist.move") { [weak self] args, _ in
            guard let self, self.isOwn, let first = args.first, let track = self.track(first) else { return }
            let after = args.count > 1 ? self.track(args[1]) : nil
            if after?.id != track.id { self.onMove?(track, after) }
        }
        libraries.implementAction("media.playOrPause") { [weak self] args, _ in
            guard let self, let id = args.first?.asString else { return }
            self.playback.toggle(id)
        }
    }

    private var isOwn: Bool { playback.queue.profile != nil && playback.queue.profile == playback.account.store.myId }
    private func saveId(_ track: PlayerTrack) -> String { isOwn ? String(-track.messageId) : "" }

    private func track(_ id: Value) -> PlayerTrack? { playback.queue.tracks.first { $0.id == id.asString } }

    /// Tells the playlist what changed.
    public func publishPlaylist() {
        guard !emitters.isEmpty else { return }
        var fresh: [String: Value] = [:]
        for (kind, emit) in emitters.values {
            let value = fresh[kind] ?? record(kind)
            fresh[kind] = value
            if last[kind] != value { emit(value) }
        }
        last = fresh
    }

    private func cover(_ track: PlayerTrack) -> String? {
        guard let audio = track.audio else { return nil }
        // The history's own thumbnail loader: `thumbnail` and `minithumbnail` under the song's names.
        var fields: [String: Any] = [:]
        if let picture = audio.object("album_cover_thumbnail") { fields["thumbnail"] = picture.fields }
        if let mini = audio.object("album_cover_minithumbnail") { fields["minithumbnail"] = mini.fields }
        guard !fields.isEmpty else { return nil }
        return playback.history.visualThumbnail(TDObject(fields), key: "cover:" + track.id)
    }

    func record(_ kind: String) -> Value {
        let queue = playback.queue
        switch kind {
        case "tracks":
            let owner = queue.profile.map { playback.account.store.users[$0]?.name ?? "" }
            // A profile's songs from the first one, as the profile has them.
            return .record([
                "items": .list((owner == nil ? queue.tracks : queue.tracks.reversed()).map { track in
                    let length = ChatHistoryLibrary.duration(Int(track.duration))
                    return .record(["id": .string(track.id), "saveId": .string(saveId(track)), "title": .string(track.title.isEmpty ? track.artist : track.title), "artist": .string(track.artist),
                                    "subtitle": .string(length + " • " + track.artist), "length": .string(length), "artwork": .string(cover(track) ?? "")])
                }),
                "mode": .string(isOwn ? "own" : owner == nil ? "chat" : "profile"), "title": .string(owner ?? ""), "anchor": .string(anchor), "movable": .bool(isOwn), "hasEarlier": .bool(queue.hasEarlier), "hasLater": .bool(queue.hasLater),
            ])
        case "playback":
            guard let track = playback.track else { return .null }
            let position = playback.position.rounded(.down), duration = playback.duration.rounded(.down)
            return .record([
                "trackId": .string(track.id), "saveId": isOwn ? .string(saveId(track)) : .null, "title": .string(track.title), "artist": .string(track.artist), "cover": cover(track).map { .string($0) } ?? .null,
                "playing": .bool(playback.isPlaying), "canPause": .bool(playback.isPlaying), "stopped": .bool(playback.status == .loading), "previous": .bool(queue.previousEnabled),
                "next": .bool(queue.nextEnabled), "order": .string(queue.order.rawValue), "repeat": .string(queue.repeats.rawValue), "progress": .double(playback.progress),
                "played": .double(position), "remaining": .double(position - duration),
                "ranges": .list(playback.status == .loading ? [.list([.double(0), .double(playback.fetched)])] : []), "profileCover": .bool(false),
            ])
        default: return isOwn ? .list(queue.tracks.map { .string(saveId($0)) }) : .null // savedIds
        }
    }
}

extension IconStore {
    /// An icon's size in points.
    func size(_ name: String) -> CGSize { image(name).map { CGSize(width: Double($0.width) / scale, height: Double($0.height) / scale) } ?? CGSize(width: 24, height: 24) }
}
