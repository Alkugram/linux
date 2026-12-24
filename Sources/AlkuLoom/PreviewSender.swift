import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// `previewSender`: the Mac's preview before sending (media.preview_sender.loom, run as it is). Holds the files being
/// sent, how they go (compressed, as files, as an archive; grouped; under a spoiler; the caption above) and the
/// caption; draws the rows and the caption field with documents of our own (alkugram.preview.row / .caption), which
/// the Mac draws with AppKit. The host shows it (Preview+Host.swift) and gets the messages to send.
public final class PreviewSender {
    public enum Mode: String { case media, file, archive }

    /// What the chat allows and asks for.
    public struct Chat {
        public var isSelf = false, isSecret = false, isChannel = false
        /// A private chat with somebody whose online status shows.
        public var canSendWhenOnline = false
        /// Every send asks for a date (the scheduled messages' page).
        public var schedules = false
        public var slowModeActive = false, slowModeLocked = false
        /// A channel that may ask for Stars for its media.
        public var takesPaidMedia = false
        public var captionLimit = 1024, isPremium = false
        public init() {}
    }

    public private(set) var files: [OutgoingFile]
    public private(set) var mode: Mode
    public private(set) var grouped = true
    public private(set) var captionAbove = false
    public private(set) var largePhotos: Bool
    /// Stars to see the media.
    public private(set) var price: Int64?
    public let caption = ComposerField()
    public let chat: Chat
    let strings: Strings
    let scale: CGFloat
    /// The window's height, which bounds a single picture's.
    var windowHeight: CGFloat
    private var captionHeight: CGFloat = 40
    private var preparing = true
    private var sending = false
    private var emitters: [UUID: (Value) -> Void] = [:]
    private var images: [String: LoomCGImage] = [:]
    private var pictures: [String: OutgoingFile.Picture] = [:]
    private var rowViews: [String: LoomView] = [:]
    private var embedded: [String: EmbeddedView] = [:]

    /// Set by the host. `onSend` gets the messages, the send menu's choices and must say whether they went.
    public var onSend: (_ batches: [ChatPaneLibrary.Batch], _ change: @escaping (inout SendOptions) -> Void) -> Bool = { _, _ in false }
    /// Why the chat takes no such message (nil: it does).
    public var refusal: (_ contents: [[String: Any]]) -> String? = { _ in nil }
    public var pickSchedule: (_ done: @escaping (SendOptions.Schedule?) -> Void) -> Void = { $0(nil) }
    public var confirmDiscard: (_ done: @escaping () -> Void) -> Void = { $0() }
    public var onLargePhotos: (Bool) -> Void = { _ in }
    public var onSlowMode: (String) -> Void = { _ in }
    public var onSent: () -> Void = {}
    /// Asks for the price of paid media.
    public var pickPrice: (_ done: @escaping (Int64) -> Void) -> Void = { _ in }
    /// The caption's emoji button (nil: there is none).
    public var onEmoji: (() -> Void)?
    public var makeRow: () -> LoomView? = { nil }
    /// Opens the editor for a photo or a video, at its drawing when `paint`; `done` gets the file that takes its place.
    public var onEdit: (_ file: OutgoingFile, _ paint: Bool, _ done: @escaping (OutgoingFile) -> Void) -> Void = { _, _, _ in }
    public var captionView: LoomView?

    public init(files: [OutgoingFile], asMedia: Bool, chat: Chat, strings: Strings, scale: CGFloat, windowHeight: CGFloat, largePhotos: Bool = false) {
        self.files = files
        self.chat = chat
        self.strings = strings
        self.scale = scale
        self.windowHeight = windowHeight
        self.largePhotos = largePhotos
        mode = asMedia && files.contains { $0.isVisual } ? .media : .file
        grouped = OutgoingMedia.canGroup(files, asMedia: mode == .media)
        load()
    }

    // MARK: Files

    /// More files, dropped or pasted on the preview.
    public func add(_ new: [OutgoingFile]) {
        files += new
        if !new.contains(where: \.isVisual), !files.contains(where: \.isVisual) { mode = .file }
        preparing = true
        load()
        publish()
    }

    /// Whether the editor takes it: what goes out as a photo or a video.
    func canEdit(_ file: OutgoingFile) -> Bool { mode == .media && (file.kind == .photo || file.kind == .video || file.film != nil) }

    func edit(_ id: String, paint: Bool) {
        guard !sending, let file = files.first(where: { $0.id == id }), canEdit(file) else { return }
        onEdit(file, paint) { [weak self] new in
            guard let self, let index = self.files.firstIndex(where: { $0.id == id }) else { return }
            new.spoiler = file.spoiler
            if new.kind == .video { new.cover = file.cover }
            self.files[index] = new
            self.preparing = true
            self.load()
            self.publish()
        }
    }

    /// Asks for a picture and its part for the cover of the only video; `done` gets a JPEG.
    public var onCover: (_ file: OutgoingFile, _ done: @escaping (String) -> Void) -> Void = { _, _ in }
    func editCover() {
        guard !sending, files.count == 1, files[0].kind == .video else { return }
        let id = files[0].id
        onCover(files[0]) { [weak self] path in if self?.files.first?.id == id { self?.setCover(path) } }
    }
    func setCover(_ path: String?) {
        guard !sending, let file = files.first, file.kind == .video else { return }
        file.cover = path
        file.id = UUID().uuidString
        load()
        publish()
    }

    /// For checks.
    public func edit(first paint: Bool) { if let file = files.first { edit(file.id, paint: paint) } }

    func remove(_ id: String) {
        files.removeAll { $0.id == id }
        if mode == .media, !files.contains(where: \.isVisual) { mode = .file }
        if mode == .archive, files.count < 2 { mode = files.contains(where: \.isVisual) ? .media : .file }
        publish()
    }

    /// Decodes the pictures away from the main thread, then shows the rows.
    private func load() {
        let missing = files.filter { pictures[$0.id] == nil && $0.hasPicture }
        let box = Int(600 * scale)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let loaded = missing.compactMap { file in file.picture(box: box).map { (file.id, $0) } }
            DispatchQueue.main.async {
                guard let self else { return }
                for (id, picture) in loaded { self.pictures[id] = picture }
                self.preparing = false
                self.publish()
                LoomTransaction.flush()
            }
        }
    }

    /// `outgoing:<file>` and `outgoing:<file>:blur`, for the rows' images.
    public func image(_ name: String) -> LoomCGImage? {
        if let image = images[name] { return image }
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count > 1, let picture = pictures[parts[1]] else { return nil }
        var pixels = picture.pixels, width = picture.width, height = picture.height
        if parts.count > 2 { (pixels, width, height) = Self.blurred(picture) }
        let image = LoomCGImage.bgra(pixels, width: width, height: height)
        images[name] = image
        return image
    }

    /// A tiny copy, smooth when the row stretches it: what a spoiler hides the picture with.
    static func blurred(_ picture: OutgoingFile.Picture) -> ([UInt8], Int, Int) {
        let step = max(1, max(picture.width, picture.height) / 12)
        let w = max(2, picture.width / step), h = max(2, picture.height / step)
        var small = [Double](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let x0 = x * picture.width / w, x1 = max(x0 + 1, (x + 1) * picture.width / w)
                let y0 = y * picture.height / h, y1 = max(y0 + 1, (y + 1) * picture.height / h)
                var sum = [0.0, 0.0, 0.0], n = 0.0
                for py in stride(from: y0, to: y1, by: 2) { for px in stride(from: x0, to: x1, by: 2) {
                    let at = (py * picture.width + px) * 4
                    for c in 0..<3 { sum[c] += Double(picture.pixels[at + c]) }
                    n += 1
                } }
                for c in 0..<3 { small[(y * w + x) * 3 + c] = sum[c] / n }
            }
        }
        // Eight times larger with smooth steps, dimmed a little.
        let up = 16, W = w * up, H = h * up
        var out = [UInt8](repeating: 255, count: W * H * 4)
        for y in 0..<H {
            let fy = min(Double(h - 1), max(0, (Double(y) + 0.5) / Double(up) - 0.5)), y0 = Int(fy), y1 = min(h - 1, y0 + 1), ty = fy - Double(y0)
            for x in 0..<W {
                let fx = min(Double(w - 1), max(0, (Double(x) + 0.5) / Double(up) - 0.5)), x0 = Int(fx), x1 = min(w - 1, x0 + 1), tx = fx - Double(x0)
                for c in 0..<3 {
                    let top = small[(y0 * w + x0) * 3 + c] * (1 - tx) + small[(y0 * w + x1) * 3 + c] * tx
                    let low = small[(y1 * w + x0) * 3 + c] * (1 - tx) + small[(y1 * w + x1) * 3 + c] * tx
                    out[(y * W + x) * 4 + c] = UInt8((top * (1 - ty) + low * ty) * 0.8)
                }
            }
        }
        return (out, W, H)
    }

    // MARK: Rows

    static let width: CGFloat = 320

    struct Row { var key: String; var files: [Int]; var height: CGFloat; var tiles: [Value]; var kind: String }

    private var canGroup: Bool { OutgoingMedia.canGroup(files, asMedia: mode == .media) }
    private var isAlbum: Bool { mode == .media && grouped && canGroup && files.count > 1 }

    func rows() -> [Row] {
        if mode == .archive {
            let total = files.reduce(0) { $0 + $1.size }
            return [Row(key: "archive", files: [], height: 52, tiles: [fileTile(id: "archive", image: "", ext: "zip", title: archiveName, detail: ProfileModel.size(total), removable: false)], kind: "file")]
        }
        if isAlbum, files.allSatisfy({ $0.kind == .photo || $0.kind == .video }) {
            return stride(from: 0, to: files.count, by: 10).map { start in
                let indices = Array(start..<min(files.count, start + 10)), side = Self.width - 20
                let sizes = indices.map { CGSize(width: max(1, files[$0].width), height: max(1, files[$0].height)) }
                if indices.count == 1 { return single(indices[0], key: "group_\(start / 10)") }
                let grid = ChatAlbumGrid(sizes: sizes, maxSize: CGSize(width: side, height: side), spacing: 4, preview: true, scale: scale)
                let tiles = zip(indices, grid.cells).map { index, cell in mediaTile(index, cell.layoutFrame) }
                return Row(key: "group_\(start / 10)", files: indices, height: grid.size.height + 12, tiles: tiles, kind: "media")
            }
        }
        return files.indices.map { index in
            let file = files[index]
            if mode == .media, file.isVisual { return single(index, key: "single_" + file.id) }
            let detail = file.kind == .audio && !file.performer.isEmpty ? file.performer : ProfileModel.size(file.size)
            let title = file.kind == .audio && !file.title.isEmpty ? file.title : file.name
            return Row(key: "single_" + file.id, files: [index], height: 52,
                       tiles: [fileTile(id: file.id, image: pictures[file.id] == nil ? "" : "outgoing:" + file.id, ext: file.kind == .audio ? "♪" : (file.name as NSString).pathExtension.lowercased(),
                                        title: title, detail: file.duration > 0 && file.kind == .audio ? "\(ProfileModel.duration(file.duration)), \(detail)" : detail, removable: true)], kind: "file")
        }
    }

    private var archiveName: String { (files.first.map { ($0.name as NSString).deletingPathExtension } ?? "Archive") + ".zip" }

    private func single(_ index: Int, key: String) -> Row {
        let file = files[index], width = Self.width - 20
        let limit = max(120, min(windowHeight - 130, 900) - (captionHeight + 60) - 44 - 16)
        let natural = width * CGFloat(max(1, file.height)) / CGFloat(max(1, file.width))
        let height = max(60, min(natural, limit).rounded(.down))
        return Row(key: key, files: [index], height: height + 12, tiles: [mediaTile(index, CGRect(x: 0, y: 0, width: width, height: height))], kind: "media")
    }

    private func mediaTile(_ index: Int, _ frame: CGRect) -> Value {
        let file = files[index]
        return .record([
            "id": .string(file.id), "x": .num(Double(frame.minX)), "y": .num(Double(frame.minY)), "w": .num(Double(frame.width)), "h": .num(Double(frame.height)),
            "image": .string(pictures[file.id] == nil ? "" : "outgoing:" + file.id), "blur": .string(pictures[file.id] == nil ? "" : "outgoing:" + file.id + ":blur"),
            "spoiler": .bool(file.spoiler || price != nil), "video": .bool(file.kind == .video), "badge": .string(file.kind == .gif ? "GIF" : file.kind == .video ? ProfileModel.duration(file.duration) : ""),
            "ext": .string(""), "title": .string(file.name), "detail": .string(""), "removable": .bool(true),
            "editable": .bool(canEdit(file)), "drawable": .bool(canEdit(file) && file.kind == .photo),
        ])
    }

    private func fileTile(id: String, image: String, ext: String, title: String, detail: String, removable: Bool) -> Value {
        .record([
            "id": .string(id), "x": .num(0), "y": .num(0), "w": .num(Double(Self.width - 20)), "h": .num(40), "image": .string(image), "blur": .string(""),
            "spoiler": .bool(false), "video": .bool(false), "badge": .string(""), "ext": .string(ext), "title": .string(title), "detail": .string(detail), "removable": .bool(removable),
        ])
    }

    /// The modal document's `Media("previewSender.…")` views.
    public func media(_ name: String) -> LoomNativeControl? {
        if name == "previewSender.caption" {
            guard let captionView else { return nil }
            return control("caption", captionView)
        }
        guard let key = ["previewSender.row:", "previewSender.photo:"].first(where: name.hasPrefix).map({ String(name.dropFirst($0.count)) }) else { return nil }
        if let view = rowViews[key] { return control(key, view) }
        guard let view = makeRow() else { return nil }
        rowViews[key] = view
        view.onEmit = { [weak self] event, args in
            guard let self, let id = args.first?.asString else { return }
            switch event {
            case "remove": self.remove(id)
            case "tool":
                guard args.count > 1, let file = args[1].asString else { return }
                if id == "remove" { self.remove(file) } else { self.edit(file, paint: id == "draw") }
            case "drop": if let to = self.tile(in: key, at: args) { self.move(id, to: to) }
            default: break
            }
        }
        fill(view, rows().first { $0.key == key })
        return control(key, view)
    }

    private func control(_ key: String, _ view: LoomView) -> EmbeddedView {
        if let control = embedded[key], control.view === view { return control }
        let control = EmbeddedView(view)
        embedded[key] = control
        return control
    }

    private func fill(_ view: LoomView, _ row: Row?) {
        guard let row else { return }
        view.runtime.set("kind", .string(row.kind))
        view.runtime.set("tiles", .list(row.tiles))
        view.runtime.set("price", .string(price.map { strings.plural("PaidMedia.UnlockFor", Int($0)).replacingOccurrences(of: "#", with: "★") } ?? ""))
    }

    /// The tile a dragged one was dropped on: [id, x, y] in the row.
    private func tile(in key: String, at args: [Value]) -> String? {
        guard args.count > 2, let x = args[1].asDouble, let y = args[2].asDouble else { return nil }
        return attachment(key, x, y)?.id
    }

    private func attachment(_ key: String, _ x: Double, _ y: Double) -> OutgoingFile? {
        guard let row = rows().first(where: { $0.key == key }) else { return nil }
        for (index, tile) in zip(row.files, row.tiles) {
            guard case let .record(r) = tile else { continue }
            let frame = CGRect(x: 10 + (r["x"]?.asDouble ?? 0), y: 6 + (r["y"]?.asDouble ?? 0), width: r["w"]?.asDouble ?? 0, height: r["h"]?.asDouble ?? 0)
            if frame.contains(CGPoint(x: x, y: y)) { return files[index] }
        }
        return nil
    }

    private func move(_ id: String, to target: String) {
        guard id != target, let from = files.firstIndex(where: { $0.id == id }), let to = files.firstIndex(where: { $0.id == target }) else { return }
        files.insert(files.remove(at: from), at: to)
        publish()
    }

    // MARK: State

    private func canSpoiler(_ file: OutgoingFile) -> Bool { price == nil && mode == .media && !chat.isSecret && file.isVisual }

    /// Only photos and videos sent as such.
    private var canBePaid: Bool { mode == .media && !files.isEmpty && files.allSatisfy { $0.kind == .photo || $0.kind == .video } }

    public func setPrice(_ price: Int64?) {
        guard !sending else { return }
        self.price = price
        if price != nil { for file in files { file.spoiler = false } }
        publish()
    }

    public func record() -> Value {
        let rows = rows(), spoilable = files.filter(canSpoiler), spoiled = !spoilable.isEmpty && spoilable.allSatisfy(\.spoiler)
        let text = caption.content.trimmed
        return .record([
            "ready": .bool(true), "isAppFile": .bool(false), "mode": .string(mode.rawValue), "isCollage": .bool(grouped && canGroup), "isSpoiler": .bool(spoiled),
            "sort": .string(captionAbove ? "up" : "down"), "payAmount": .number(price), "canMedia": .bool(files.contains(where: \.isVisual)), "canCollage": .bool(canGroup),
            "canSpoiler": .bool(!spoilable.isEmpty), "totalCount": .int(files.count), "mediaCount": .int(files.count), "canHaveCaption": .bool(files.count == 1 || (grouped && canGroup)),
            "hasPeer": .bool(true), "isSecretChat": .bool(chat.isSecret), "isChannel": .bool(chat.isChannel), "canMakePaid": .bool(chat.takesPaidMedia && !chat.isSecret && (canBePaid || price != nil)),
            "isSingleVideo": .bool(files.count == 1 && files[0].kind == .video), "hasVideoCover": .bool(files.first?.cover != nil), "sendLargePhotos": .bool(largePhotos), "isPreparing": .bool(preparing || sending),
            "isRenderingEdit": .bool(false), "canCancelRender": .bool(false), "pendingRenderSend": .bool(false), "captionLength": .int(text.length),
            "captionDirty": .bool(!text.isEmpty && text.text != initialCaption), "captionPlaceholder": .string("PreviewSender.CaptionPlaceholder"), "composerHeight": .num(Double(captionHeight)),
            "hasEmojiPicker": .bool(onEmoji != nil), "isPremium": .bool(chat.isPremium), "captionLimit": .int(chat.captionLimit), "paidMessageStars": .int(0), "paidMessageStarsText": .string(""),
            "effectId": .string(""), "sendMode": .string(chat.schedules ? "scheduled" : "normal"), "slowModeLocked": .bool(chat.slowModeLocked), "slowModeActive": .bool(chat.slowModeActive),
            "totalBoostNeed": .int(0), "canSendSilent": .bool(!chat.isSelf), "isSelfChat": .bool(chat.isSelf), "canScheduleWhenOnline": .bool(chat.canSendWhenOnline),
            "canUseSendMenu": .bool(!chat.schedules && !chat.slowModeLocked), "canScheduleInMenu": .bool(!chat.isSecret), "hasMessageEffectsPanel": .bool(false),
            "rows": .list(rows.map { .record(["id": .string($0.key), "key": .string($0.key), "height": .num(Double($0.height)), "isArchive": .bool($0.key == "archive")]) }),
            // The document's own single photo path pads its scroll view, which the modal host measures by its content.
            "singlePhoto": .bool(false), "empty": .bool(files.isEmpty),
        ])
    }

    private var initialCaption = ""
    /// The composer's text becomes the caption, as on the Mac.
    public func start(caption text: FormattedText) {
        initialCaption = text.trimmed.text
        caption.set(text)
    }

    func publish() {
        let rows = rows()
        for row in rows { if let view = rowViews[row.key] { fill(view, row) } }
        for key in rowViews.keys where !rows.contains(where: { $0.key == key }) { rowViews[key] = nil; embedded[key] = nil }
        let several = files.count > 1 && !(grouped && canGroup)
        captionView?.runtime.set("ph", .string(strings(several ? "PreviewSender.CommentPlaceholder" : "PreviewSender.CaptionPlaceholder", fallback: "Add a caption...")))
        let value = record()
        for emit in emitters.values { emit(value) }
    }

    /// The caption document's text height changed.
    public func setCaptionHeight(_ height: CGFloat) {
        let height = min(180, max(40, height.rounded(.up)))
        guard height != captionHeight else { return }
        captionHeight = height
        publish()
    }

    public func captionChanged() { publish() }

    // MARK: Sending

    /// What to send as the preview stands now, as work for another thread (it writes archives and resized photos).
    func work(spoilerForAll: Bool? = nil) -> () -> [ChatPaneLibrary.Batch] {
        if spoilerForAll == true { for file in files where canSpoiler(file) { file.spoiler = true } }
        var media = OutgoingMedia(files)
        media.asMedia = mode == .media
        media.grouped = grouped && canGroup
        media.captionAbove = captionAbove && mode == .media
        media.largePhotos = largePhotos
        media.caption = caption.content
        media.price = price
        guard mode == .archive else { return { media.batches() } }
        let name = archiveName
        return {
            let folder = OutgoingFile.folder.appendingPathComponent(UUID().uuidString)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent(name).path
            guard media.files.allSatisfy(\.isWritten), ZipArchive.write(media.files.map(\.path), to: target), let file = OutgoingFile(path: target) else { return [] }
            media.files = [file]
            media.asMedia = false
            return media.batches()
        }
    }

    private func send(silent: Bool, schedule: SendOptions.Schedule?, spoiler: Bool?, reply: @escaping (String, String) -> Void) {
        guard !sending, !files.isEmpty else { return }
        guard price == nil || canBePaid else { return reply("permissionError", strings("AlkuGram.Pay.MediaOnly", fallback: "Only photos and videos can be sold. Remove the other files or the price.")) }
        sending = true
        let work = work(spoilerForAll: spoiler)
        publish()
        DispatchQueue.global(qos: .userInitiated).async {
            let batches = work()
            DispatchQueue.main.async { [self] in
                sending = false
                if batches.isEmpty {
                    reply("permissionError", strings("Error.AnError", fallback: "An error occurred. Please try again later."))
                } else if let refusal = refusal(batches.flatMap { $0 }) {
                    reply("permissionError", refusal)
                } else if onSend(batches, { options in
                    if silent { options.silent = true }
                    if let schedule { options.schedule = schedule }
                }) {
                    reply("sent", "")
                } else {
                    reply("blocked", "")
                }
                publish()
                LoomTransaction.flush()
            }
        }
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("previewSender.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.record())
            return { [weak self] in self?.emitters.removeValue(forKey: id) }
        }
        func action(_ name: String, _ body: @escaping (PreviewSender, [Value], LoomCall) -> Void) {
            libraries.implementAction("previewSender." + name) { [weak self] args, call in
                if let self { body(self, args, call) }
                call.reply()
            }
        }
        libraries.implement("previewSender.attachmentAt") { [weak self] args in
            guard let self, args.count > 2, let key = args[0].asString, let x = args[1].asDouble, let y = args[2].asDouble, let file = self.attachment(key, x, y) else { return .null }
            return .record(["id": .string(file.id), "spoiler": .bool(file.spoiler), "canSpoiler": .bool(self.canSpoiler(file))])
        }
        action("setMode") { me, args, _ in
            guard let mode = args.first?.asString.flatMap(Mode.init) else { return }
            me.mode = mode
            me.publish()
        }
        action("setCollage") { me, args, _ in me.grouped = args.first?.isTruthy == true; me.publish() }
        action("toggleSpoiler") { me, _, _ in
            let files = me.files.filter(me.canSpoiler), on = !files.allSatisfy(\.spoiler)
            for file in files { file.spoiler = on }
            me.publish()
        }
        action("toggleAttachmentSpoiler") { me, args, _ in
            me.files.first { $0.id == args.first?.asString }?.spoiler.toggle()
            me.publish()
        }
        action("toggleSort") { me, _, _ in me.captionAbove.toggle(); me.publish() }
        action("toggleLargePhotos") { me, _, _ in me.largePhotos.toggle(); me.onLargePhotos(me.largePhotos); me.publish() }
        action("reorder") { me, args, _ in
            guard let from = args.first?.asInt, let to = args.last?.asInt, me.files.indices.contains(from), me.files.indices.contains(to) else { return }
            me.files.insert(me.files.remove(at: from), at: to)
            me.publish()
        }
        action("prepareSend") { _, args, call in if let event = args.first?.asString { call.send(event, [.string("ready"), .string("")]) } }
        action("returnKey") { _, args, call in if let event = args.first?.asString { call.send(event, [.string("returnKey")]) } }
        action("send") { me, args, call in
            // send(event, silent, schedule "" | "pick" | "online", spoiler, via)
            guard args.count > 3, let event = args[0].asString else { return }
            let silent = args[1].isTruthy, spoiler: Bool? = args[3].isNull ? nil : args[3].isTruthy
            let reply = { (status: String, detail: String) in call.send(event, [.string(status), .string(detail)]) }
            switch args[2].asString {
            case "pick": me.pickSchedule { schedule in if let schedule { me.send(silent: silent, schedule: schedule, spoiler: spoiler, reply: reply) } }
            case "online": me.send(silent: silent, schedule: .whenOnline, spoiler: spoiler, reply: reply)
            default: me.send(silent: silent, schedule: nil, spoiler: spoiler, reply: reply)
            }
        }
        action("closeSent") { me, _, _ in me.onSent() }
        action("confirmDiscard") { me, args, call in
            guard let event = args.first?.asString else { return }
            me.confirmDiscard { call.send(event, []) }
        }
        action("openPrimaryEditor") { me, _, _ in if let file = me.files.first { me.edit(file.id, paint: false) } }
        action("editVideoCover") { me, _, _ in me.editCover() }
        action("removeVideoCover") { me, _, _ in me.setCover(nil) }
        action("shakeCaption") { me, _, _ in me.captionView?.shake(id: "preview.caption.box", silent: true) }
        action("showEmoji") { me, _, _ in me.onEmoji?() }
        action("slowModeTooltip") { me, args, _ in me.onSlowMode(args.last?.asString ?? "") }
        action("togglePaid") { me, _, _ in
            guard me.price == nil else { return me.setPrice(nil) }
            DispatchQueue.main.async { me.pickPrice { [weak me] in me?.setPrice($0) } }
        }
        for name in ["cancelRender", "openSendMenu", "openCaptionLimitPremium",
                     "boostToUnrestrict", "trackStep", "prepareClose"] { action(name) { _, _, _ in } }
    }
}
