import AlkuCore
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// Telegram for macOS's media viewer (packages/GalleryUI): a click on a photo, video or GIF in the history opens it over
/// the window. The chat's photos and videos around it (searchChatMessages with searchMessagesFilterPhotoAndVideo, a
/// read) can be stepped through, oldest on the left; a GIF opens alone, as on the Mac. The picture
/// (alkugram.media.viewer.loom) is zoomed with the wheel, a double click, the bottom bar's buttons and the − / = keys
/// (0.25 to 8 times), moved by dragging; the bottom bar is the Mac's gallery.controls.loom (galleryControls,
/// galleryThumbs) and videos get the Mac's gallery.video.loom panel (galleryVideo). Save copies the file to the
/// Downloads folder; "Show in Folder" opens the file manager there.
public final class MediaViewer {
    let account: Account
    let avatars: Avatars
    let strings: Strings
    public var loadsFromServer = true
    public var scale: CGFloat = 2

    /// The viewer document's `v` record changed.
    public var onState: ((Value) -> Void)?
    /// The viewer opened or closed (the host shows or removes its views).
    public var onOpen: ((Bool) -> Void)?
    /// The frames of the video panel changed (the fitted video, in window coordinates; nil without a video).
    public var onVideoFrame: ((CGRect?) -> Void)?
    /// "Show Message": the host scrolls the history to it.
    public var onShowMessage: ((Int64, Int64) -> Void)?
    /// A click on a link in the caption (MessageText's targets).
    public var onTarget: ((String) -> Void)?
    /// The caption's text (MediaViewer+Caption.swift): the viewer document takes its registry.
    public let captionTexts = HostTexts()
    var captionShown = false, captionNonce = 0
    var captionLinks: [String] = []
    var captionFrame: CGRect?
    /// The caption document's `cap` record and its frame; nil without a caption.
    public var onCaption: ((Value, CGRect?) -> Void)?
    /// A click on the author: the host opens their profile.
    public var onOpenInfo: ((Int64) -> Void)?
    /// Share: the host opens the forward picker with the message (Linux has no system sharing sheet).
    public var onShare: ((Int64, Int64) -> Void)?
    /// Whether the message shown may be forwarded.
    var canShare: Bool {
        guard onShare != nil, let item = current, item.id > 0, item.selfDestruct == nil, !item.isPaid, item.deletedAt == nil else { return false }
        return account.store.chats[chatId]?.raw.bool("has_protected_content") != true
    }
    /// The history's pictures (demo mode's invented photo, "photo:<id>:demo").
    public var historyImage: ((String) -> LoomCGImage?)?
    /// Something on screen changed outside a Loom update (a video frame).
    public var onRedraw: (() -> Void)?

    /// Full screen went on or off: the host's window follows.
    public var onFullscreen: ((Bool) -> Void)?
    /// The panel's speed badge was clicked: the host opens the options menu.
    public var onOptions: (() -> Void)?
    /// Whether that menu is open (the panel stays then).
    public var optionsOpen: (() -> Bool)?
    public private(set) var fullscreen = false
    var controlsHidden = false
    var idleNonce = 0

    public internal(set) var isOpen = false
    public internal(set) var chatId: Int64 = 0
    public internal(set) var items: [HistoryMessage] = []
    public internal(set) var index = 0
    public var size = CGSize(width: 800, height: 600) { didSet { if size != oldValue { publish() } } }

    var zoom: CGFloat = 1
    var pan = CGPoint.zero
    var panStart: CGPoint?
    var rotation = 0
    var menuShown = false
    var toast: String?
    var toastNonce = 0
    /// The message `openAlone` shows.
    var aloneId: Int64?
    /// The last file saved to Downloads (Show in Folder points at it).
    var savedPath: String?
    var paths: [Int64: String] = [:]
    var requested = Set<Int64>()
    var images: [String: LoomCGImage] = [:]
    var video: ViewerVideo?
    /// The video goes on in a small window (MediaPip.swift); one coming back from there, for `show()`.
    public var onPip: ((MediaPip) -> Void)?
    var adopted: ViewerVideo?
    /// Which videos demo mode's server gives in parts (DemoVideos.swift).
    public var streamsInDemo: ((HistoryMessage) -> Bool)?
    /// Videos that could not be played in parts.
    var unstreamable: Set<Int64> = []
    /// The panel's loudness, for the next videos too (FastSettings.volumeRate).
    var volume: Double {
        get { min(1, max(0, LocalSettings.shared.string("video.volume").flatMap(Double.init) ?? 0.8)) }
        set { LocalSettings.shared.set("video.volume", String(format: "%.2f", newValue)); video?.volume = newValue }
    }
    /// The advertisements over a channel's video.
    public var ads: VideoAds? { didSet { ads?.onChange = { [weak self] in self?.publishVideo() } } }
    public let videoLayer = ViewerVideoLayer()

    var controlsEmitters: [UUID: (Value) -> Void] = [:]
    var thumbsEmitters: [UUID: (Value) -> Void] = [:]
    var videoEmitters: [UUID: (Value) -> Void] = [:]

    /// A transparent pixel, for pictures drawn blank.
    public static let clearImage = LoomCGImage.bgra([0, 0, 0, 0], width: 1, height: 1)
    static let minZoom: CGFloat = 0.25
    static let maxZoom: CGFloat = 8
    /// The pager's bottom inset (GalleryViewer: the controls' 95 points).
    static let bottomInset: CGFloat = 95

    public init(account: Account, avatars: Avatars, strings: Strings) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
    }

    // MARK: - Opening

    /// Opens a message's photo, video or GIF.
    public func open(chatId: Int64, messageId: Int64) {
        if let message = account.history.messages(chatId).first(where: { $0.id == messageId }) {
            open(message)
        } else if loadsFromServer {
            // Not in the loaded history: getMessage (a read).
            account.client.send(TDObject("getMessage", ["chat_id": chatId, "message_id": messageId])) { [weak self] object in
                guard object.type == "message" else { print("alkugram: viewer: no message \(messageId)"); return }
                self?.open(HistoryMessage(object))
            }
        }
    }

    /// A person's or chat's photos, newest first, as pages of their own (no message behind them).
    public func open(photos: [HistoryMessage], of peer: Int64) {
        guard let first = photos.first, Self.kind(first) != nil else { return }
        chatId = peer
        items = photos
        index = 0
        isOpen = true
        reset()
        onOpen?(true)
        show()
        print("alkugram: viewer: opened \(photos.count) profile photos of \(peer)")
    }
    /// More of them came.
    public func add(photos: [HistoryMessage], of peer: Int64) {
        guard isOpen, chatId == peer, let last = items.last, last.contentType != "", !photos.contains(where: { $0.id == last.id }) else { return }
        items += photos
        publish()
    }
    /// Profile photos have ids below zero: no message to show.
    var isProfilePhoto: Bool { (current?.id ?? 0) < 0 && account.history.messages(chatId).first { $0.id == current?.id } == nil }

    public func open(_ message: HistoryMessage) {
        guard Self.kind(message) != nil else { print("alkugram: viewer: message \(message.id) has no photo or video"); return }
        let chatId = message.chatId
        let messageId = message.id
        self.chatId = chatId
        items = [message]
        aloneId = nil
        index = 0
        isOpen = true
        reset()
        onOpen?(true)
        show()
        print("alkugram: viewer: opened \(chatId):\(messageId)")
        // GIFs open alone (GalleryViewer.tagsForMessage: no tag for animated videos).
        guard Self.kind(message) != "gif" else { return }
        let local = account.history.messages(chatId).filter { ["photo", "video"].contains(Self.kind($0) ?? "") && $0.selfDestruct == nil }
        if local.count > 1 { setItems(local, keeping: messageId) }
        guard loadsFromServer else { return }
        account.client.send(TDObject("searchChatMessages", [
            "chat_id": chatId, "query": "", "from_message_id": messageId, "offset": -25, "limit": 50,
            "filter": ["@type": "searchMessagesFilterPhotoAndVideo"],
        ])) { [weak self] result in
            guard let self, self.isOpen, self.chatId == chatId else { return }
            let found = result.objects("messages").map { HistoryMessage($0) }.filter { ["photo", "video"].contains(Self.kind($0) ?? "") }
            var byId: [Int64: HistoryMessage] = [:]
            for m in local + found { byId[m.id] = m }
            self.setItems(Array(byId.values), keeping: self.items[self.index].id)
        }
    }

    /// Opens pictures that have no neighbours in the chat: one that destroys itself, or a paid message's own.
    public func openAlone(_ list: [HistoryMessage], at place: Int = 0, message id: Int64) {
        guard list.indices.contains(place), Self.kind(list[place]) != nil else { return }
        chatId = list[place].chatId
        items = list.enumerated().map { offset, item in
            // The pictures are kept by id here, and a paid message's all have one.
            var item = item
            item.id += Int64(offset)
            return item
        }
        aloneId = id
        index = place
        isOpen = true
        reset()
        onOpen?(true)
        show()
        print("alkugram: viewer: opened \(chatId):\(id) alone")
    }

    func setItems(_ list: [HistoryMessage], keeping id: Int64) {
        let sorted = list.sorted { $0.id < $1.id }
        guard let at = sorted.firstIndex(where: { $0.id == id }) else { return }
        items = sorted
        index = at
        publish()
    }

    /// About to close, with the picture still there (ViewerZoom).
    public var onClosing: ((_ message: Int64) -> Void)?
    /// The message whose picture is shown.
    public var shownMessage: Int64? { items.indices.contains(index) ? items[index].id : nil }

    public func close() {
        guard isOpen else { return }
        if let id = shownMessage { onClosing?(id) }
        reset()
        isOpen = false
        video?.stop()
        video = nil
        videoLayer.layer.contents = nil
        ads?.opened(nil, in: chatId)
        images.removeAll()
        onOpen?(false)
        publish()
        print("alkugram: viewer: closed")
    }

    public func step(_ delta: Int) {
        let next = index + delta
        guard isOpen, items.indices.contains(next) else { return }
        index = next
        reset()
        show()
    }

    func reset() {
        setFullscreen(false)
        controlsHidden = false
        idleNonce += 1
        zoom = 1; pan = .zero; rotation = 0; menuShown = false
    }

    /// Starts what the current item needs: the file's download, the video.
    func show() {
        video?.stop()
        video = nil
        videoLayer.layer.contents = nil
        ads?.opened(current.flatMap { Self.kind($0) == "video" && aloneId == nil && !isProfilePhoto ? $0.id : nil }, in: chatId)
        if let video = adopted {
            adopted = nil
            self.video = video
            video.layer = videoLayer
            attach(video)
            if let item = current { video.onFailure = { [weak self, weak video] in self?.failed(item, video) } }
        } else if let item = current, let kind = Self.kind(item), kind != "photo" {
            if streams(item) { startStream(item) } else if let path = path(item) { startVideo(path, loop: kind == "gif") }
        }
        showCaption(hidingAfter: 5)
        publish()
    }

    var current: HistoryMessage? { items.indices.contains(index) ? items[index] : nil }

    // MARK: - Media

    /// "photo", "video" or "gif".
    static func kind(_ message: HistoryMessage) -> String? {
        switch message.contentType {
        case "messagePhoto": return "photo"
        case "messageVideo": return "video"
        case "messageAnimation": return "gif"
        default: return nil
        }
    }

    /// The file shown, its size and the thumbnail.
    struct Media {
        var file: TDObject?
        var width: CGFloat
        var height: CGFloat
        var thumbnail: TDObject?
        var mini: String?
    }

    static func media(_ message: HistoryMessage) -> Media? {
        guard let content = message.content else { return nil }
        switch message.contentType {
        case "messagePhoto":
            guard let photo = content.object("photo") else { return nil }
            let sizes = photo.objects("sizes")
            guard let best = sizes.filter({ ($0.int("width") ?? 0) <= 2560 }).max(by: { ($0.int("width") ?? 0) < ($1.int("width") ?? 0) }) ?? sizes.last else { return nil }
            let small = sizes.min(by: { ($0.int("width") ?? 0) < ($1.int("width") ?? 0) })
            return Media(file: best.object("photo"), width: CGFloat(best.int("width") ?? 0), height: CGFloat(best.int("height") ?? 0),
                         thumbnail: small?.object("photo"), mini: photo.object("minithumbnail")?.string("data"))
        case "messageVideo", "messageAnimation":
            guard let media = content.object(message.contentType == "messageVideo" ? "video" : "animation") else { return nil }
            let thumbnail = media.object("thumbnail")
            let picture = ["thumbnailFormatJpeg", "thumbnailFormatPng", "thumbnailFormatWebp"].contains(thumbnail?.object("format")?.type ?? "")
            return Media(file: media.object(message.contentType == "messageVideo" ? "video" : "animation"),
                         width: CGFloat(media.int("width") ?? 0), height: CGFloat(media.int("height") ?? 0),
                         thumbnail: picture ? thumbnail?.object("file") : nil, mini: media.object("minithumbnail")?.string("data"))
        default:
            return nil
        }
    }

    /// A file's local path; asks TDLib for it (a read) when it is not downloaded yet, then shows it.
    func localPath(_ file: TDObject?, priority: Int = 32) -> String? {
        guard let file, let id = file.int("id") else { return nil }
        if let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty { return path }
        if let path = paths[id] { return path }
        guard loadsFromServer, requested.insert(id).inserted else { return nil }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": priority, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let self else { return }
            self.requested.remove(id)
            guard let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return }
            self.paths[id] = path
            guard self.isOpen else { return }
            if let item = self.current, Self.media(item)?.file?.int("id") == id, self.video == nil, Self.kind(item) != "photo" { self.show() } else { self.publish() }
        }
        return nil
    }

    func path(_ item: HistoryMessage) -> String? {
        if !loadsFromServer {
            switch Self.kind(item) {
            case "video": return ChatHistoryLibrary.demoClip("video.mp4")
            case "gif": return ChatHistoryLibrary.demoClip("gif.mp4")
            default: return item.photo?.path
            }
        }
        return localPath(Self.media(item)?.file)
    }

    /// The viewer's pictures ("media:viewer:…"): `p:<rotation>:<path>` the photo, `t:<message>` a thumbnail.
    public func image(_ name: String) -> LoomCGImage? {
        if let image = images[name] { return image }
        var image: LoomCGImage?
        if name.hasPrefix("media:viewer:p:") {
            let rest = name.dropFirst("media:viewer:p:".count)
            guard let colon = rest.firstIndex(of: ":"), let turns = Int(rest[..<colon]) else { return nil }
            let path = String(rest[rest.index(after: colon)...])
            if let data = FileManager.default.contents(atPath: path) {
                image = Self.rotated([UInt8](data), turns: turns)
            } else if path.hasPrefix("demo:") {
                image = ChatHistoryLibrary.demoPicture(String(path.dropFirst(5)))
            }
        } else if name.hasPrefix("media:viewer:t:"), let id = Int64(name.dropFirst("media:viewer:t:".count)),
                  let item = items.first(where: { $0.id == id }), let media = Self.media(item) {
            if let file = media.thumbnail, let local = file.object("local"), local.bool("is_downloading_completed"),
               let path = local.string("path"), let data = FileManager.default.contents(atPath: path) {
                image = ChatHistoryLibrary.decodePicture([UInt8](data))
            }
            if image == nil, let mini = media.mini, let data = Data(base64Encoded: mini) { image = ChatHistoryLibrary.decodePicture([UInt8](data)) }
            if image == nil, !loadsFromServer {
                image = Self.kind(item) == "photo" ? historyImage?("photo:\(item.id):demo") : ChatHistoryLibrary.demoPicture(Self.kind(item) == "video" ? "video" : "gif")
            }
        }
        guard let image else { return nil }
        if images.count > 80 { images.removeAll() }
        images[name] = image
        return image
    }

    /// A picture turned a quarter `turns` times clockwise.
    static func rotated(_ bytes: [UInt8], turns: Int) -> LoomCGImage? {
        let t = ((turns % 4) + 4) % 4
        if t == 0 { return ChatHistoryLibrary.decodePicture(bytes) }
        var pixels: [UInt8], w: Int, h: Int
        if bytes.count > 12, bytes[0] == 0x52, bytes[8] == 0x57, let decoded = WebP.decode(bytes) { (pixels, w, h) = decoded }
        else if let decoded = ImageCodec.decode(bytes) { (pixels, w, h) = (decoded.bgra, decoded.width, decoded.height) }
        else { return nil }
        let ow = t == 2 ? w : h, oh = t == 2 ? h : w
        var out = [UInt8](repeating: 0, count: ow * oh * 4)
        for y in 0..<h {
            for x in 0..<w {
                let (nx, ny): (Int, Int)
                switch t {
                case 1: (nx, ny) = (h - 1 - y, x)
                case 2: (nx, ny) = (w - 1 - x, h - 1 - y)
                default: (nx, ny) = (y, w - 1 - x)
                }
                let s = (y * w + x) * 4, d = (ny * ow + nx) * 4
                out[d] = pixels[s]; out[d + 1] = pixels[s + 1]; out[d + 2] = pixels[s + 2]; out[d + 3] = pixels[s + 3]
            }
        }
        return LoomCGImage.bgra(out, width: ow, height: oh)
    }

    // MARK: - Geometry

    /// The area pictures are fitted into: the window less the controls' 95 points.
    var contentRect: CGRect { fullscreen ? CGRect(origin: .zero, size: size) : CGRect(x: 0, y: 0, width: size.width, height: max(1, size.height - Self.bottomInset)) }

    /// The picture's size at zoom 1: its own, made smaller to fit the content area (never larger).
    var fittedSize: CGSize {
        guard let item = current, let media = Self.media(item) else { return .zero }
        var w = media.width, h = media.height
        if w <= 0 || h <= 0 { w = 640; h = 480 }
        if rotation % 2 != 0 { swap(&w, &h) }
        let area = contentRect
        // In full screen the video fills the screen (the Mac's resizeAspect), larger than its own size too.
        let f = min(fullscreen ? .greatestFiniteMagnitude : 1, area.width / w, area.height / h)
        return CGSize(width: floor(w * f), height: floor(h * f))
    }

    var pictureFrame: CGRect {
        let fit = fittedSize
        let area = contentRect
        let w = fit.width * zoom, h = fit.height * zoom
        return CGRect(x: floor(area.midX - w / 2 + pan.x), y: floor(area.midY - h / 2 + pan.y), width: w, height: h)
    }

    public func setZoom(_ value: CGFloat, around point: CGPoint? = nil) {
        let next = min(Self.maxZoom, max(Self.minZoom, value))
        guard next != zoom else { return }
        if next <= 1 {
            pan = .zero
        } else {
            let frame = pictureFrame
            let p = point ?? CGPoint(x: frame.midX, y: frame.midY)
            // Keep the point under the pointer where it is.
            let rx = p.x - frame.midX, ry = p.y - frame.midY
            pan.x += rx - rx * next / zoom
            pan.y += ry - ry * next / zoom
        }
        zoom = next
        publish()
    }

    // MARK: - Events

    /// The viewer document's `viewer(kind, …)`.
    public func handle(_ args: [Value]) {
        guard let kind = args.first?.asString else { return }
        func num(_ i: Int) -> CGFloat { CGFloat(args.count > i ? args[i].asDouble ?? 0 : 0) }
        switch kind {
        case "dismiss": if !fullscreen { close() }
        case "scroll" where fullscreen, "double" where fullscreen, "pan" where fullscreen: return
        case "prev": step(-1)
        case "next": step(1)
        case "scroll":
            let dy = num(2)
            guard dy != 0 else { return }
            setZoom(zoom * exp(min(0.25, max(-0.25, dy * 0.02))), around: CGPoint(x: num(3), y: num(4)))
        case "double":
            let frame = pictureFrame
            let point = CGPoint(x: frame.minX + num(1), y: frame.minY + num(2))
            if zoom != 1 { setZoom(1) } else {
                // MagnifyView's smart magnify: as many times as fill the window, 2 at most.
                let fit = fittedSize, area = contentRect
                let target = min(max(floor(area.width / max(1, fit.width)), floor(area.height / max(1, fit.height))), 2)
                setZoom(max(2, target), around: point)
            }
        case "pan":
            guard zoom > 1 else { return }
            if panStart == nil { panStart = pan }
            pan = CGPoint(x: panStart!.x + num(1), y: panStart!.y + num(2))
            if args.count > 3, args[3].isTruthy == true { panStart = nil }
            publish()
        case "menu":
            menuShown = false
            let choice = args.count > 1 ? args[1].asString ?? "" : ""
            if choice.hasPrefix("save:") { saveVideo(Int(choice.dropFirst(5))); return }
            switch choice {
            case "folder": showInFolder()
            case "message":
                if let item = current { let chat = chatId; let id = aloneId ?? item.id; close(); onShowMessage?(chat, id) }
            case "save": fastSave()
            default: break
            }
            publish()
        case "menuClose":
            menuShown = false
            publish()
        case "menuToggle":
            menuShown.toggle()
            publish()
        case "toastLink": showInFolder()
        case "captionLink": if args.count > 1, let at = args[1].asInt { captionLink(at) }
        default: break
        }
    }

    /// The keys the viewer takes while it is open (GalleryViewer's key bindings): Escape, ← →, − =, Space.
    public func key(_ code: Int, characters: String) -> Bool {
        guard isOpen else { return false }
        switch code {
        case 53: if menuShown { menuShown = false; publish() } else if fullscreen { setFullscreen(false) } else { close() }
        case 123: step(-1)
        case 124: step(1)
        case 49:
            if let video, current.flatMap(Self.kind) == "video" { video.toggle(); publishVideo() } else { close() }
        default:
            switch characters {
            case "-", "_": if !fullscreen { setZoom(zoom - 0.5) }
            case "=", "+": if !fullscreen { setZoom(zoom + 0.5) }
            case "f", "F", "а", "А": toggleFullscreen()
            case " ":
                if let video, current.flatMap(Self.kind) == "video" { video.toggle(); publishVideo() } else { close() }
            default: return false
            }
        }
        return true
    }

    // MARK: - Speed, full screen, hiding the controls (branch mac5-polish)

    /// FastSettings.playingVideoRate: kept for the next videos.
    public var playbackRate: Double {
        get {
            let kept = LocalSettings.shared.string("video.rate").flatMap(Double.init) ?? 1
            return min(max(kept, 0.2), 2.5)
        }
        set {
            LocalSettings.shared.set("video.rate", String(format: "%.2f", min(max(newValue, 0.2), 2.5)))
            if let video, !video.loop { video.rate = playbackRate }
            publishVideo()
        }
    }

    /// VolumeMenuItemView.updateValue: the slider's values near 1, the least and the most stick to them.
    public static func snappedRate(_ value: Double) -> Double {
        if value <= 0.2 + 0.08 { return 0.2 }
        if value >= 2.5 - 0.08 { return 2.5 }
        return abs(value - 1) < 0.08 ? 1 : value
    }

    public static func rateText(_ rate: Double) -> String { String(format: "%.1fx", rate) }

    /// SVideoController.toggleFullScreen: the video alone, as large as the screen takes, with its panel; F, the
    /// panel's button and Escape leave it.
    public func toggleFullscreen() {
        guard isOpen, let item = current, Self.kind(item) == "video" else { return }
        zoom = 1; pan = .zero; menuShown = false
        setFullscreen(!fullscreen)
        publish()
        publishVideo()
    }

    /// The host's window left full screen by other means.
    public func leftFullscreen() {
        guard fullscreen else { return }
        setFullscreen(false)
        publish()
        publishVideo()
    }

    func setFullscreen(_ on: Bool) {
        guard fullscreen != on else { return }
        fullscreen = on
        print("alkugram: viewer: full screen \(on ? "on" : "off")")
        onFullscreen?(on)
        if !on { publish(); publishVideo() }
    }

    /// The pointer moved (SVideoController.updateIdleTimer, updateControlVisibility): the panel shows, and hides after
    /// a second at rest away from it, or when the pointer leaves the video. `press`: a click beside the panel hides it.
    public func pointer(insideVideo: Bool, insideControls: Bool, press: Bool = false) {
        guard isOpen, video != nil, let item = current, Self.kind(item) == "video" else { return }
        let menu = optionsOpen?() == true
        hideControls(!menu && (!insideVideo || press && fullscreen && !insideControls))
        idleNonce += 1
        let nonce = idleNonce
        guard !insideControls else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.idleNonce == nonce, self.isOpen, self.optionsOpen?() != true else { return }
            self.hideControls(true)
        }
    }

    private func hideControls(_ hide: Bool) {
        guard controlsHidden != hide else { return }
        controlsHidden = hide
        publishVideo()
        onRedraw?()
    }

    // MARK: - Saving

    /// The Downloads folder (XDG_DOWNLOAD_DIR from ~/.config/user-dirs.dirs, else ~/Downloads).
    public static var downloadsFolder: String {
        let home = NSHomeDirectory()
        if let text = try? String(contentsOfFile: home + "/.config/user-dirs.dirs", encoding: .utf8) {
            for line in text.split(separator: "\n") where line.hasPrefix("XDG_DOWNLOAD_DIR=") {
                let value = line.dropFirst("XDG_DOWNLOAD_DIR=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                return value.replacingOccurrences(of: "$HOME", with: home)
            }
        }
        return home + "/Downloads"
    }

    /// GalleryViewer.fastSave: the file copied to Downloads as photo_yyyy-MM-dd HH.mm.ss.jpeg (videos and GIFs keep
    /// their own names), then the "saved to Downloads" notice.
    public func fastSave() {
        // What destroys itself is not kept.
        guard let item = current, let kind = Self.kind(item), item.selfDestruct == nil else { return }
        if streams(item) { return saveVideo(nil) }
        guard let source = path(item) else {
            print("alkugram: viewer: save waits for the download")
            toastText(strings("Gallery.Context.Alert.Downloading", fallback: "Downloading..."))
            return
        }
        save(source, of: item, kind: kind)
    }

    /// Copies a file of a message to Downloads; `quality` when it is not the original.
    func save(_ source: String, of item: HistoryMessage, kind: String, quality: String? = nil) {
        let folder = DownloadFolder.path
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stamp = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(item.date)))
        let ext = (source as NSString).pathExtension.isEmpty ? (kind == "photo" ? "jpeg" : "mp4") : (source as NSString).pathExtension
        let name = Self.media(item)?.file.flatMap { _ in item.content?.object(kind == "video" ? "video" : "animation")?.string("file_name") }
        let plain = ((name?.isEmpty == false ? name : nil) ?? "\(kind == "photo" ? "photo" : kind == "gif" ? "gif" : "video")_\(stamp).\(kind == "photo" ? "jpeg" : ext)") as NSString
        // A sender names the file: nothing but its last part may count.
        let safe = plain.lastPathComponent as NSString
        var target = folder + "/" + (quality.map { "\(safe.deletingPathExtension)_\($0).mp4" } ?? safe as String)
        var n = 1
        while FileManager.default.fileExists(atPath: target) {
            let base = (target as NSString).deletingPathExtension.replacingOccurrences(of: " (\(n - 1))", with: "")
            target = base + " (\(n))." + (target as NSString).pathExtension
            n += 1
        }
        do {
            try FileManager.default.copyItem(atPath: source, toPath: target)
            savedPath = target
            print("alkugram: viewer: saved \(target)")
            let key = kind == "photo" ? "GalleryView.FastSave.Image1" : kind == "gif" ? "GalleryView.FastSave.Gif1" : "GalleryView.FastSave.Video1"
            toastText(strings(key, fallback: "Image saved to\n[Downloads]()"))
        } catch {
            print("alkugram: viewer: could not save: \(error)")
            toastText(strings("UnknownError", fallback: "An error occurred, please try again later."))
        }
    }

    public func toastText(_ text: String) {
        toast = text
        toastNonce += 1
        let nonce = toastNonce
        publish()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.toastNonce == nonce else { return }
            self.toast = nil
            self.publish()
        }
    }

    /// Opens the file manager at the saved copy (or, before a save, the downloaded file).
    func showInFolder() {
        if current?.selfDestruct == nil, let file = savedPath ?? current.flatMap({ path($0) }) { showInFolder(file) }
    }

    /// Copies a file to Downloads under a name not used there yet; its new path.
    public static func saveToDownloads(_ source: String, name: String) throws -> String {
        let folder = downloadsFolder
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        // A sender names the file: nothing but its last part may count.
        var safe = (name as NSString).lastPathComponent
        if safe.isEmpty || safe == "." || safe == ".." || safe == "/" { safe = "file" }
        let base = (safe as NSString).deletingPathExtension, ext = (safe as NSString).pathExtension
        var target = folder + "/" + safe, n = 1
        while FileManager.default.fileExists(atPath: target) {
            target = "\(folder)/\(base) (\(n))" + (ext.isEmpty ? "" : "." + ext)
            n += 1
        }
        try FileManager.default.copyItem(atPath: source, toPath: target)
        return target
    }

    /// Shows a file in the file manager: FileManager1.ShowItems over D-Bus, else xdg-open on its folder.
    public func showInFolder(_ file: String) {
        print("alkugram: viewer: show in folder \(file)")
        let url = URL(fileURLWithPath: file).absoluteString
        if run("/usr/bin/dbus-send", ["--session", "--print-reply", "--dest=org.freedesktop.FileManager1", "--type=method_call",
                                     "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1.ShowItems", "array:string:\(url)", "string:"]) { return }
        _ = run("/usr/bin/xdg-open", [(file as NSString).deletingLastPathComponent])
    }

    @discardableResult
    func run(_ tool: String, _ arguments: [String]) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: tool) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    // MARK: - Video

    func startVideo(_ path: String, loop: Bool) {
        guard let video = ViewerVideo(path: path, loop: loop, layer: videoLayer) else {
            print("alkugram: viewer: cannot decode \(path)"); return
        }
        self.video = video
        attach(video)
        if !loop { video.rate = playbackRate; video.volume = volume }
        video.play()
    }

    /// Whether a video plays while it comes (VideoStream.swift): one with qualities, and any other that is not here yet.
    func streams(_ item: HistoryMessage) -> Bool {
        (loadsFromServer || streamsInDemo?(item) == true) && !unstreamable.contains(item.id) && VideoStream.fits(item, account: account) && paths[Self.media(item)?.file?.int("id") ?? 0] == nil
    }

    func startStream(_ item: HistoryMessage) {
        let stream = VideoStream(item, account: account, quality: VideoQuality(setting: LocalSettings.shared.string("video.quality")))
        let video = ViewerVideo(stream: stream, layer: videoLayer)
        self.video = video
        print("alkugram: viewer: plays while it comes, \(stream.levels.isEmpty ? "the original" : stream.choices.map(\.title).joined(separator: " "))")
        video.onFailure = { [weak self, weak video] in self?.failed(item, video) }
        attach(video)
        video.volume = volume
        video.rate = playbackRate
        video.play()
    }

    private func failed(_ item: HistoryMessage, _ video: ViewerVideo?) {
        guard let video, self.video === video else { return }
        // The old way: the whole file first.
        print("alkugram: viewer: cannot play it in parts")
        unstreamable.insert(item.id)
        show()
    }

    /// The qualities of the video shown, the best first; empty when there is nothing to choose.
    public var qualities: [VideoLevel] { video?.stream?.choices ?? [] }
    public var quality: VideoQuality { video?.stream?.quality ?? .auto }
    /// The options menu's choice, kept for the next videos (FastSettings.videoQuality).
    public func choose(_ quality: VideoQuality) {
        LocalSettings.shared.set("video.quality", quality.setting)
        video?.stream?.choose(quality)
        publishVideo()
    }

    func attach(_ video: ViewerVideo) {
        video.onFrame = { [weak self] in self?.onRedraw?() }
        video.onProgress = { [weak self] in self?.publishVideo() }
        video.pixelSize = { [weak self] in
            guard let self else { return CGSize(width: 640, height: 480) }
            let f = self.pictureFrame
            return CGSize(width: f.width * self.scale, height: f.height * self.scale)
        }
    }

    // MARK: - Publishing

    func publish() {
        guard isOpen, let item = current, let kind = Self.kind(item) else {
            onState?(.record(["open": .bool(false)]))
            onCaption?(.null, nil)
            emitControls()
            onVideoFrame?(nil)
            return
        }
        let frame = pictureFrame
        var picture = "media:viewer:t:\(item.id)"
        var loading = false
        if kind == "photo" {
            // Demo mode's photos are the history's invented picture ("demo").
            if let path = path(item) { picture = path == "demo" ? "photo:\(item.id):demo" : "media:viewer:p:\(rotation):" + path }
            else { loading = true }
        } else if !streams(item), path(item) == nil, loadsFromServer {
            loading = true
        }
        var state: [String: Value] = [
            "open": .bool(true), "img": .string(picture),
            "x": .num(frame.minX), "y": .num(frame.minY), "iw": .num(frame.width), "ih": .num(frame.height),
            "video": .string(video != nil ? "viewer:video" : ""), "loading": .bool(loading),
            "prev": .bool(index > 0 && !fullscreen), "next": .bool(index + 1 < items.count && !fullscreen), "full": .bool(fullscreen),
        ]
        if menuShown {
            let items: [Value] = [
                .record(["id": .string("folder"), "title": .string(strings("AlkuGram.Gallery.ShowInFolder", fallback: "Show in Folder"))]),
            ] + (isProfilePhoto ? [] : [
                .record(["id": .string("message"), "title": .string(strings("Gallery.Context.ShowMessage", fallback: "Show Message"))]),
            ])
            // Over the More button (the bar's last button, 80 from the right edge).
            let all = items + saveItems()
            state["menu"] = .record(["x": .num(max(8, size.width - 80 - 220)), "y": .num(max(8, size.height - 150 + 45 - 8 - 10 - 28 * Double(all.count))), "items": .list(all)])
        }
        if let toast { state["toast"] = .record(["text": .string(toast)]) }
        onState?(.record(state))
        let caption = captionRecord(item)
        onCaption?(caption ?? .null, captionFrame)
        emitControls()
        if kind == "video" {
            let fit = fittedSize, area = contentRect
            onVideoFrame?(fullscreen ? area : CGRect(x: floor(area.midX - fit.width / 2), y: floor(area.midY - fit.height / 2), width: fit.width, height: fit.height))
        } else {
            onVideoFrame?(nil)
        }
        publishVideo()
    }

    func authorRecord(_ item: HistoryMessage) -> Value {
        let id = item.senderUserId ?? item.senderChatId ?? item.chatId
        let title: String
        let avatar: String
        if let user = account.store.users[id] {
            title = user.name
            avatar = avatars.name(forUser: user, id: id, size: 60)
        } else if let chat = account.store.chats[id] {
            title = chat.title
            avatar = avatars.name(for: chat, size: 60)
        } else {
            title = ""
            avatar = avatars.name(forUser: nil, id: id, size: 60)
        }
        return .record(["title": .string(title), "avatar": .string(avatar), "date": .string(Self.dateText(item.date, language: strings.language))])
    }

    /// GalleryControlsLoomLibrary's date: medium date and short time, relative ("Today at …").
    /// (Foundation on Linux has no relative formatting: today and yesterday are written as Apple's formatter does.)
    static func dateText(_ date: Int, language: String, now: Date = Date()) -> String {
        let day = Date(timeIntervalSince1970: TimeInterval(date))
        let locale = TimeFormat.locale(language: language == "ru" ? "ru_RU" : "en_US")
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let calendar = Calendar.current
        let relative: (ru: String, en: String)?
        if calendar.isDate(day, inSameDayAs: now) { relative = ("сегодня", "Today") }
        else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) { relative = ("вчера", "Yesterday") }
        else { relative = nil }
        guard let relative else { return formatter.string(from: day) }
        formatter.dateStyle = .none
        let time = formatter.string(from: day)
        return language == "ru" ? "\(relative.ru), \(time)" : "\(relative.en) at \(time)"
    }

    func controlsState() -> Value {
        guard isOpen, let item = current, let kind = Self.kind(item) else {
            return .record(["phase": .string("hidden"), "entry": .null, "entryCanShare": .bool(false), "galleryCanShare": .bool(false), "author": .null, "zoom": .null])
        }
        return .record([
            "phase": .string("in"),
            "entry": .record([
                "kind": .string("message"), "ad": .bool(false), "secret": .bool(item.selfDestruct != nil), "copyProtected": .bool(false),
                "media": .record(["kind": .string(kind == "photo" ? "image" : "file"), "video": .bool(kind != "photo"), "graphic": .bool(false), "hls": .bool(false)]),
            ]),
            "entryCanShare": .bool(canShare), "galleryCanShare": .bool(canShare),
            "author": authorRecord(item),
            "zoom": .record(["value": .num(zoom), "min": .num(Self.minZoom), "max": .num(Self.maxZoom)]),
        ])
    }

    /// The thumbnails' place in the bottom bar: in the middle, up to 400 wide, as on the Mac, whose viewer has the whole screen.
    /// In a smaller window between the author (150 and some 200 for the name) and the seven buttons; without room, none.
    static func strip(count: Int, width: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let left: CGFloat = 360, right = width - 80 - 7 * 60 - 10, wanted = min(400, CGFloat(count) * 44 + 40), fits = min(wanted, right - left)
        guard count > 1, fits >= 124 else { return (0, 0) }
        return (max(left, min((width - fits) / 2, right - fits)).rounded(), fits.rounded())
    }

    func thumbsState() -> Value {
        guard isOpen else { return .record(["items": .list([]), "selectedKey": .null, "revision": .num(0), "animated": .bool(false), "x": .num(0), "w": .num(0)]) }
        let list: [Value] = items.map { item in
            .record(["id": .string("viewer:t:\(item.id)"), "hasImage": .bool(true), "protected": .bool(false)])
        }
        let strip = Self.strip(count: items.count, width: size.width)
        return .record(["x": .num(Double(strip.x)), "w": .num(Double(strip.width)),
                        "items": .list(list), "selectedKey": current.map { .string("viewer:t:\($0.id)") } ?? .null,
                        "revision": .num(Double(index)), "animated": .bool(true)])
    }

    func emitControls() {
        let controls = controlsState()
        for emit in controlsEmitters.values { emit(controls) }
        let thumbs = thumbsState()
        for emit in thumbsEmitters.values { emit(thumbs) }
    }

    func videoState() -> Value {
        videoState(of: video, current, pip: false, hidden: controlsHidden)
            .merging(ads?.fields(width: Double(fullscreen ? contentRect.width : fittedSize.width)))
    }

    /// The panel's record; `pip` for the small window's controls.
    func videoState(of video: ViewerVideo?, _ item: HistoryMessage?, pip: Bool, hidden: Bool) -> Value {
        let duration = video?.duration ?? Double(item?.content?.object("video")?.int("duration") ?? 0)
        let position = video?.position ?? 0
        func clock(_ seconds: Double) -> Value {
            let text = duration == 0 && seconds == 0 ? "--:--" : ChatHistoryLibrary.duration(Int(seconds))
            let width = max(33, ceil(ChatPaneLibrary.width(text, LoomShapedFont.systemFont(ofSize: 11, weight: .medium))))
            return .record(["width": .num(width), "spans": .list([.record(["text": .string(text)])])])
        }
        return .record([
            "status": .string(video?.isBuffering == true ? "buffering" : video?.playing == true ? "playing" : "paused"), "bufferingWhilePlaying": .bool(video?.playing == true),
            "bufferingSample": video?.isBuffering == true ? .record(["streamable": .bool(true), "status": .string("buffering")]) : .null,
            "timestamp": .num(position), "elapsedClock": clock(position), "durationClock": clock(duration),
            "duration": .num(duration), "generationTimestamp": .num(video == nil ? 0 : 1), "seekId": .num(0), "baseRate": .num(playbackRate),
            "volume": .num(volume), "volumeIconWidth": .num(22), "bufferingRanges": .list((video?.stream?.ranges ?? []).map { .list([.num($0.0), .num($0.1)]) }), "playback": .null,
            "controlsHidden": .bool(hidden), "isControlsLimited": .bool(false), "isPip": .bool(pip), "isPipMode": .bool(pip),
            "isFullscreen": .bool(fullscreen && !pip), "videoRate": .num(playbackRate), "qualityCount": .num(Double(video?.stream?.choices.count ?? 0)), "preferredQuality": (video?.stream?.quality.key).map { .num(Double($0)) } ?? .null,
            "qualityIconSizes": .record(Dictionary(uniqueKeysWithValues: ["Auto", "SD", "HD"].map { ($0, .record(["width": .num(30), "height": .num(30)])) })), "rateSize": .record(["width": .num(30), "height": .num(30)]), "previewFrame": .null,
            "previewFraction": .num(0), "previewDuration": .num(0), "ad": .null, "adTextHeights": .null, "adDeadline": .num(0),
            "adPausedAt": .null, "adClock": .num(0), "adMinDuration": .num(15), "isPremium": .bool(false), "premiumIsBlocked": .bool(false),
        ])
    }

    func publishVideo() {
        if let video, video.playing { ads?.played(video.position) }
        let state = videoState()
        for emit in videoEmitters.values { emit(state) }
    }

    // MARK: - Libraries

    public func install(into libraries: LoomLibraries) {
        func source(_ name: String, _ store: ReferenceWritableKeyPath<MediaViewer, [UUID: (Value) -> Void]>, _ value: @escaping (MediaViewer) -> Value) {
            libraries.implementSource(name) { [weak self] _, _, emit in
                guard let self else { return {} }
                let id = UUID()
                self[keyPath: store][id] = emit
                emit(value(self))
                return { [weak self] in self?[keyPath: store][id] = nil }
            }
        }
        source("galleryControls.state", \.controlsEmitters) { $0.controlsState() }
        source("galleryThumbs.state", \.thumbsEmitters) { $0.thumbsState() }
        source("galleryVideo.state", \.videoEmitters) { $0.videoState() }
        func action(_ name: String, _ body: @escaping (MediaViewer, [Value]) -> Void) {
            libraries.implementAction(name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        action("galleryControls.dismiss") { viewer, _ in viewer.close() }
        action("galleryControls.close") { viewer, _ in viewer.close() }
        action("galleryControls.zoomIn") { viewer, _ in viewer.setZoom(viewer.zoom + 0.5) }
        action("galleryControls.zoomOut") { viewer, _ in viewer.setZoom(viewer.zoom - 0.5) }
        action("galleryControls.rotate") { viewer, _ in
            // ⌘R on the Mac turns left; the button too.
            viewer.rotation = (viewer.rotation + 3) % 4
            viewer.zoom = 1; viewer.pan = .zero
            viewer.publish()
        }
        action("galleryControls.fastSave") { viewer, _ in viewer.fastSave() }
        action("galleryControls.share") { viewer, _ in
            guard viewer.canShare, let item = viewer.current else { return }
            let chat = viewer.chatId
            viewer.close()
            viewer.onShare?(chat, item.id)
        }
        action("galleryControls.more") { viewer, _ in viewer.menuShown.toggle(); viewer.publish() }
        action("galleryControls.openInfo") { viewer, _ in
            guard let item = viewer.current else { return }
            let id = item.senderUserId ?? item.senderChatId ?? item.chatId
            viewer.close()
            viewer.onOpenInfo?(id)
        }
        action("galleryControls.openMessage") { viewer, _ in
            guard let item = viewer.current, !viewer.isProfilePhoto else { return }
            let chat = viewer.chatId
            viewer.close()
            viewer.onShowMessage?(chat, item.id)
        }
        action("galleryThumbs.select") { viewer, args in
            guard let key = args.first?.asString, let id = Int64(key.dropFirst("viewer:t:".count)),
                  let at = viewer.items.firstIndex(where: { $0.id == id }) else { return }
            viewer.step(at - viewer.index)
        }
        action("galleryVideo.playOrPause") { viewer, _ in viewer.video?.toggle(); viewer.publishVideo() }
        action("galleryVideo.seek") { viewer, args in
            if let t = args.first?.asDouble { viewer.video?.seek(t); viewer.publishVideo() }
        }
        action("galleryVideo.setVolume") { viewer, args in
            if let v = args.first?.asDouble { viewer.volume = v; viewer.publishVideo() }
        }
        action("galleryVideo.scrubStart") { viewer, _ in viewer.video?.beginScrub() }
        action("galleryVideo.scrub") { viewer, args in
            guard let video = viewer.video, let f = args.first?.asDouble, args.count > 1, args[1].isTruthy == true else { return }
            video.seek(f * video.duration)
            viewer.publishVideo()
        }
        action("galleryVideo.scrubEnd") { viewer, args in
            if args.first?.isTruthy == true { viewer.video?.endScrub(); viewer.publishVideo() }
        }
        action("galleryVideo.toggleFullscreen") { viewer, _ in viewer.toggleFullscreen() }
        action("galleryVideo.showOptions") { viewer, _ in viewer.onOptions?() }
        action("galleryVideo.togglePip") { viewer, _ in viewer.openPip() }
        for name in ["showAdMenu", "invokeAd", "copyAdInfo", "showAdAbout", "reportAd", "disableAds", "showPremiumNoAds", "nextAd"] {
            action("galleryVideo." + name) { viewer, args in viewer.ads?.press(name, args) }
        }
        for name in ["closePip", "movePipWindow"] { action("galleryVideo." + name) { _, _ in } }
    }
}

/// The viewer's views over the window: the picture (alkugram.media.viewer.loom) filling it, the Mac's video panel
/// over the fitted video, the Mac's bottom bar (gallery.controls.loom, 150 high) along the bottom.
public final class ViewerHost: LoomCoreView {
    let picture: LoomCoreView
    let controls: LoomCoreView
    let video: LoomCoreView
    let caption: LoomCoreView
    public var captionFrame: CGRect? { didSet { if captionFrame != oldValue { layoutViews() } } }
    public var onSize: ((CGSize) -> Void)?
    /// Full screen: no bottom bar.
    public var fullscreen = false { didSet { controls.isHidden = fullscreen } }
    public var videoFrame: CGRect? { didSet { if videoFrame != oldValue { layoutViews() } } }

    public init(picture: LoomCoreView, controls: LoomCoreView, video: LoomCoreView, caption: LoomCoreView) {
        self.caption = caption
        self.picture = picture
        self.controls = controls
        self.video = video
        super.init(frame: .zero)
        for view in [picture, video, controls, caption] { addSubview(view) }
    }

    public required init?(coder: NSCoder) { nil }

    public override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        layoutViews()
        onSize?(newSize)
    }

    func layoutViews() {
        let size = bounds.size
        picture.frame = CGRect(origin: .zero, size: size)
        controls.frame = CGRect(x: 0, y: max(0, size.height - 150), width: size.width, height: min(150, size.height))
        caption.isHidden = captionFrame == nil
        if let captionFrame { caption.frame = captionFrame }
        if let videoFrame {
            video.isHidden = false
            video.frame = videoFrame
        } else {
            video.isHidden = true
        }
    }
}

/// The viewer's video picture: a layer whose contents the video sets frame by frame (`Media("viewer:video")`).
public final class ViewerVideoLayer: LoomHostedLayer {
    public let layer = LoomCALayer()
    init() { layer.contentsGravity = .resizeAspect }
    public func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        layer.contentsScale = scale
    }
}

private extension Value {
    func merging(_ fields: [String: Value]?) -> Value {
        guard let fields, case .record(let record) = self else { return self }
        return .record(record.merging(fields) { $1 })
    }
}
