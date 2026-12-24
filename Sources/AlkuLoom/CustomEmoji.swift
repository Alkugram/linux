import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// Telegram's custom emoji for every screen: finds their stickers (`getCustomEmojiStickers`, asked in batches and
/// remembered), fetches the files and draws them still or animated at any size, in the text's colour where the emoji
/// has none of its own.
///
/// Uses:
/// - text the host lays out (`HostTexts`): `TextPiece(…, emoji: CustomEmoji.name(id, alt: "👍"))`; the view needs
///   `view.images = customEmoji.images`
/// - text Loom lays out: `CustomEmoji.span(id, alt: "👍", size: 13)` among the `Text(spans:)`, with the same `images`
/// - `Media` slots: names from `media(id)`, `chat-reaction-emoji:<id>` (reaction chips) or `sticker(_:)`, and
///   `view.hostedLayers = { customEmoji.hostedLayer($0) }`
public final class CustomEmoji {
    let account: Account
    /// Off where nothing may be asked of TDLib.
    public var loadsFromServer = true
    /// Whether emoji and stickers move (the still first frame otherwise).
    public var animates: () -> Bool = { PowerSaving.allows("emoji") }
    /// The same for the gifts in messages, which are stickers there, and whether those start again at their end.
    var animatesStickers: () -> Bool = { PowerSaving.allows("stickers") }
    var loopsStickers: () -> Bool = { LocalSettings.shared.bool("stickers.loop") }
    /// The image source for views whose texts carry custom emoji.
    public let images = LoomImagePipeline()
    /// The colours of statuses beside names, which follow no text.
    private var palette: Palette

    private var stickers: [Int64: TDObject] = [:]
    private var missing = Set<Int64>()
    private var asked = Set<Int64>()
    /// Those TDLib could not be asked for: their plain emoji stand in until something shows them again.
    private var failed = Set<Int64>()
    private var queue: [Int64] = []
    private var paths: [Int64: String] = [:]
    private var files = Set<Int64>()
    private var layers: [WeakLayer] = []
    private struct WeakLayer { weak var layer: StickerLayer? }
    private var glyphs: [String: LoomCGImage] = [:]
    /// Stickers registered for `Media` slots by `sticker(_:)`.
    private var slots: [String: Slot] = [:]
    struct Slot {
        var sticker: TDObject
        var play = StickerPlay.loop
        /// In a gift's place: the Mac's GiftStickerHost.
        var isGift = false
    }

    public init(account: Account, palette: Palette) {
        self.account = account
        self.palette = palette
        images.inlineMediaFactory = { [weak self] id, size, tint in self?.inline(id, size: size, tint: tint) }
    }

    public func setPalette(_ palette: Palette) {
        self.palette = palette
        for entry in layers { entry.layer?.recolor() }
    }

    /// Pictures for the texts' other marks (the Star and TON signs of the Stars pages, StarsLibrary).
    public var marks: ((_ name: String, _ side: Int, _ tint: LoomCGColor) -> LoomCGImage?)?
    private final class Mark: LoomInlineMedia {
        let layer = LoomCALayer()
        let playsMedia = false
        init(_ image: LoomCGImage) { layer.contentsGravity = .resizeAspect; layer.contents = image }
        func setPlayable(_ playable: Bool) {}
        func hosted(in view: LoomPlatformView?) {}
    }

    private func inline(_ id: String, size: CGSize, tint: LoomCGColor) -> LoomInlineMedia? {
        if id.hasPrefix(SpoilerDustLayer.prefix) { return SpoilerDustLayer(id, size: size) }
        if id.hasPrefix(Self.senderPrefix) { return picture?(String(id.dropFirst(Self.senderPrefix.count))).map { SenderPicture($0, size) } }
        if id.hasPrefix(Self.picturePrefix) { return picture?(String(id.dropFirst(Self.picturePrefix.count))).map(InlinePicture.init) }
        if let image = marks?(id, Int(max(size.width, size.height) * 2), tint) { return Mark(image) }
        if slots[id] != nil {
            let layer = makeLayer()
            layer.show(id, size: size, scale: nil, tint: tint)
            return layer
        }
        guard Self.parse(id) != nil else { return nil }
        let layer = makeLayer()
        layer.show(Self.mediaPrefix + id, size: size, scale: nil, tint: Self.color(in: id)?.loom ?? tint)
        return layer
    }

    /// Pictures in a text that are no custom emoji (forum topics' icons, avatars): an "emoji" of this prefix and a name `picture` knows.
    public static let picturePrefix = "picture:"
    public var picture: ((String) -> LoomCGImage?)?
    /// Who wrote a chat's last message, before their name: a picture of 17 points at the left of its place (RowImages.place).
    public static let senderPrefix = "picture:sender:"
    private final class SenderPicture: LoomInlineMedia {
        let layer = LoomCALayer()
        init(_ image: LoomCGImage, _ size: CGSize) {
            let face = LoomCALayer(), side = min(17, size.height)
            face.contentsGravity = .resizeAspect
            face.contents = image
            face.frame = CGRect(x: 0, y: (size.height - side) / 2, width: side, height: side)
            layer.addSublayer(face)
        }
        func setPlayable(_ playable: Bool) {}
    }
    private final class InlinePicture: LoomInlineMedia {
        let layer = LoomCALayer()
        init(_ image: LoomCGImage) { layer.contentsGravity = .resizeAspect; layer.contents = image }
        func setPlayable(_ playable: Bool) {}
    }

    /// A layer with a custom emoji's picture whatever its slot is called (a forum topic's icon).
    public func pictureLayer(_ id: String) -> LoomHostedLayer { NamedStickerLayer(makeLayer(), Self.mediaPrefix + id) }

    private final class NamedStickerLayer: LoomHostedLayer {
        let sticker: StickerLayer, name: String
        init(_ sticker: StickerLayer, _ name: String) { (self.sticker, self.name) = (sticker, name) }
        var layer: LoomCALayer { sticker.layer }
        var playsMedia: Bool { sticker.playsMedia }
        func setPlayable(_ playable: Bool) { sticker.setPlayable(playable) }
        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
            sticker.show(name, size: size, scale: scale, tint: theme.colors["text"])
        }
    }

    func statusColor(selected: Bool) -> LoomCGColor? { (selected ? palette.listSelectionText : palette["accent"]).loom }

    // MARK: - Names

    /// A custom emoji's name in a text: its id and the emoji it stands for, drawn until (or instead of) the sticker.
    /// `color` (#rrggbbaa) paints one-colour emoji where the text's colour is not the view's.
    public static func name(_ id: Int64, alt: String = "", color: String? = nil) -> String { "\(id)" + (color ?? "") + (alt.isEmpty ? "" : "|" + alt) }

    static func parse(_ name: String) -> (id: Int64, alt: String)? {
        let parts = name.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        return Int64(parts[0].prefix { $0 != "#" }).map { ($0, parts.count > 1 ? String(parts[1]) : "") }
    }

    /// The colour in a name, if it carries one.
    static func color(in name: String) -> RGBA? {
        let head = name.prefix { $0 != "|" }
        return head.firstIndex(of: "#").flatMap { RGBA(String(head[$0...])) }
    }

    static let mediaPrefix = "customEmoji:"
    /// An emoji status beside a name, in the accent colour (`Media(…).value(1)`: in the selected chat's row).
    static let statusPrefix = "peerStatus:"
    /// The names `hostedLayer` answers to.
    static let prefixes = [mediaPrefix, statusPrefix, chipPrefix, "sticker:", reactionPrefix, stillReactionPrefix]
    /// An emoji reaction, drawn with Telegram's sticker for it (`emojiReaction.select_animation`); the second one keeps
    /// to its first frame, as the strip's do on the Mac until the pointer is over them.
    /// A chip under a message: a custom emoji by its name, or an emoji reaction, still.
    static let chipPrefix = "chat-reaction-emoji:"
    static let reactionPrefix = "reactions:", stillReactionPrefix = "reactions.still:"

    /// The `Media` name of a custom emoji.
    public static func media(_ id: Int64, alt: String = "") -> String { mediaPrefix + name(id, alt: alt) }

    /// A custom emoji among the span records of a `Text(spans:)`.
    public static func span(_ id: Int64, alt: String, size: CGFloat, color: String? = nil) -> Value {
        var record: [String: Value] = ["text": .string(alt.isEmpty ? "⭐" : alt), "emoji": .string(name(id, alt: alt)), "size": .double(Double(size))]
        if let color { record["color"] = .string(color) }
        return .record(LoomRecord(record))
    }

    /// The id of a custom emoji's sticker; nil for other stickers.
    public static func id(of sticker: TDObject) -> Int64? {
        let type = sticker.object("full_type")
        return type?.type == "stickerFullTypeCustomEmoji" ? type?.int("custom_emoji_id") : nil
    }

    // MARK: - Names and statuses in lists

    /// The name of a chat's or a user's emoji status, "" for none.
    public static func status(_ object: TDObject?) -> String {
        guard let status = object?.object("emoji_status") else { return "" }
        if let until = status.int("expiration_date"), until > 0, until < Int64(Date().timeIntervalSince1970) { return "" }
        guard let type = status.object("type"), let id = type.int("custom_emoji_id") ?? type.int("model_custom_emoji_id"), id != 0 else { return "" }
        return statusPrefix + String(id)
    }

    /// `text` as Loom spans with its custom emoji. `entities` count from `shift` UTF-16 units into the text.
    public static func spans(_ text: String, _ entities: [TDObject], shift: Int = 0) -> [Value] {
        runs(text, entities, shift: shift).map { run in
            run.emoji.map { .record(["text": .string(run.text), "emoji": .string($0)]) } ?? .record(["text": .string(run.text)])
        }
    }

    static func runs(_ text: String, _ entities: [TDObject], shift: Int = 0) -> [(text: String, emoji: String?)] {
        let units = Array(text.utf16)
        var result: [(text: String, emoji: String?)] = []
        var at = 0
        func add(_ from: Int, _ to: Int, _ id: String?) {
            if from < to { result.append((String(decoding: units[from..<to], as: UTF16.self), id)) }
        }
        let sorted = entities.compactMap { entity -> (Int, Int, Int64)? in
            guard entity.object("type")?.type == "textEntityTypeCustomEmoji", let id = entity.object("type")?.int("custom_emoji_id") else { return nil }
            let from = Int(entity.int("offset") ?? 0) + shift
            return (from, from + Int(entity.int("length") ?? 0), id)
        }.sorted { $0.0 < $1.0 }
        for (from, to, id) in sorted where from >= at && to <= units.count && from < to {
            add(at, from, nil)
            add(from, to, name(id, alt: String(decoding: units[from..<to], as: UTF16.self)))
            at = to
        }
        add(at, units.count, nil)
        return result
    }

    /// A message's words in the chat list with what the Mac keeps of their styles: custom emoji, italic, code and struck
    /// through text (bold is not shown).
    public static func styledSpans(_ words: MessagePreview.Words) -> [Value] {
        struct Style: Equatable { var italic = false, mono = false, strike = false, emoji: String? }
        let units = Array(words.text.utf16)
        var styles = Array(repeating: Style(), count: units.count)
        for entity in words.entities {
            let from = max(0, Int(entity.int("offset") ?? 0) + words.shift), to = min(units.count, Int(entity.int("offset") ?? 0) + Int(entity.int("length") ?? 0) + words.shift)
            guard from < to, let type = entity.object("type") else { continue }
            switch type.type {
            case "textEntityTypeItalic": for i in from..<to { styles[i].italic = true }
            case "textEntityTypeCode", "textEntityTypePre", "textEntityTypePreCode": for i in from..<to { styles[i].mono = true }
            case "textEntityTypeStrikethrough": for i in from..<to { styles[i].strike = true }
            case "textEntityTypeCustomEmoji":
                guard let id = type.int("custom_emoji_id") else { continue }
                // Two of one emoji in a row are two runs: the place tells them apart below.
                let emoji = name(id, alt: String(decoding: units[from..<to], as: UTF16.self))
                for i in from..<to { styles[i].emoji = "\(from) " + emoji }
            default: break
            }
        }
        var result: [Value] = [], at = 0
        while at < units.count {
            var end = at + 1
            while end < units.count, styles[end] == styles[at] { end += 1 }
            let style = styles[at]
            var span: [String: Value] = ["text": .string(ColorEmoji.drawn(String(decoding: units[at..<end], as: UTF16.self)))]
            if style.italic { span["italic"] = .bool(true) }
            if style.mono { span["mono"] = .bool(true) }
            if style.strike { span["strike"] = .bool(true) }
            if let emoji = style.emoji { span["emoji"] = .string(String(emoji[emoji.index(after: emoji.firstIndex(of: " ")!)...])) }
            result.append(.record(LoomRecord(span)))
            at = end
        }
        return result
    }

    /// A message's one-line preview as spans: the emoji of its text or caption, when that is what the preview shows.
    public static func previewSpans(_ text: String, _ message: TDObject?) -> [Value] {
        let content = message?.object("content")
        for key in ["text", "caption"] {
            guard let formatted = content?.object(key), let whole = formatted.string("text"), !whole.isEmpty,
                  whole.replacingOccurrences(of: "\n", with: " ").hasPrefix(text) else { continue }
            return spans(text, formatted.objects("entities"))
        }
        return [.record(["text": .string(text)])]
    }

    // MARK: - Stickers

    /// The sticker of a custom emoji, when it is known; asks for it otherwise, and the layers showing it follow.
    public func sticker(_ id: Int64) -> TDObject? {
        if let sticker = stickers[id] { return sticker }
        load([id])
        return nil
    }

    /// Asks for the stickers of these ids ahead of their use. One request carries every id asked for in this turn.
    public func load(_ ids: [Int64]) {
        let new = ids.filter { stickers[$0] == nil && !missing.contains($0) && asked.insert($0).inserted }
        guard loadsFromServer, !new.isEmpty else { return }
        if queue.isEmpty { DispatchQueue.main.async { [weak self] in self?.send() } }
        queue += new
    }

    private func send() {
        let ids = queue
        queue = []
        // TDLib takes at most 200 ids a request.
        for start in stride(from: 0, to: ids.count, by: 200) {
            let chunk = Array(ids[start..<min(ids.count, start + 200)])
            account.client.send(TDObject("getCustomEmojiStickers", ["custom_emoji_ids": chunk.map(String.init)])) { [weak self] result in
                guard let self else { return }
                guard result.type != "error" else {
                    // Not signed in yet, or no connection: asked again when something shows them next.
                    self.asked.subtract(chunk)
                    let new = Set(chunk).subtracting(self.failed)
                    self.failed.formUnion(new)
                    if !new.isEmpty { self.refresh { new.contains($0) } } else { self.askAgain() }
                    return
                }
                self.pause = 2
                self.adopt(result.objects("stickers").map { TDObject(StickerSets.light(sticker: $0.fields)) })
                self.missing.formUnion(chunk.filter { self.stickers[$0] == nil })
                self.refresh { self.missing.contains($0) }
            }
        }
    }

    /// Refused twice: what is still on the screen without its sticker asks again after 2, 4, 8 … 32 seconds.
    private func askAgain() {
        guard !asksAgain else { return }
        asksAgain = true
        DispatchQueue.main.asyncAfter(deadline: .now() + pause) { [weak self] in
            guard let self else { return }
            self.asksAgain = false
            self.pause = min(32, self.pause * 2)
            self.refresh { self.failed.contains($0) && self.stickers[$0] == nil }
        }
    }
    private var asksAgain = false, pause = 2.0

    /// Takes stickers read elsewhere (an emoji pack), so that they are not asked for again.
    public func adopt(_ list: [TDObject]) {
        var new = Set<Int64>()
        for sticker in list {
            guard let id = Self.id(of: sticker), stickers[id] == nil else { continue }
            stickers[id] = sticker
            failed.remove(id)
            new.insert(id)
        }
        if !new.isEmpty { refresh { new.contains($0) } }
    }

    /// Runs `body` with an emoji's sticker, now or when it has been read.
    func whenKnown(_ id: Int64, _ body: @escaping (TDObject) -> Void) {
        if let sticker = sticker(id) { return body(sticker) }
        known[id, default: []].append(body)
    }
    private var known: [Int64: [(TDObject) -> Void]] = [:]

    private func refresh(_ matches: (Int64) -> Bool) {
        for id in known.keys.filter({ stickers[$0] != nil }) { for body in known.removeValue(forKey: id) ?? [] { body(stickers[id]!) } }
        for entry in layers { if let layer = entry.layer, let id = layer.emojiId, matches(id) { layer.refresh() } }
    }

    // MARK: - Files

    /// The local path of a sticker's file; asks TDLib to download it otherwise (`then` runs when it has arrived).
    func path(_ file: TDObject?, then: @escaping () -> Void) -> String? {
        guard let file, let id = file.int("id") else { return nil }
        if let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty { return path }
        if let path = paths[id] { return path }
        waiting[id, default: []].append(then)
        guard loadsFromServer, files.insert(id).inserted else { return nil }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 8, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] result in
            guard let self else { return }
            let waiting = self.waiting.removeValue(forKey: id) ?? []
            self.files.remove(id)
            guard let local = result.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return }
            self.paths[id] = path
            waiting.forEach { $0() }
        }
        return nil
    }
    private var waiting: [Int64: [() -> Void]] = [:]

    // MARK: - Drawing

    /// The `Media` name of any sticker (a pack's, a found one's): `hostedLayer` draws it. `section` tells places apart
    /// that show the same one.
    public func sticker(_ sticker: TDObject) -> String {
        let name = "sticker:" + String(sticker.object("sticker")?.int("id") ?? 0)
        slots[name] = Slot(sticker: sticker)
        return name
    }

    /// Draws a sticker under a name of the caller's own (the sticker panel's cells).
    func register(_ name: String, _ sticker: TDObject?, play: StickerPlay = .loop, isGift: Bool = false) {
        slots[name] = sticker.map { Slot(sticker: $0, play: play, isGift: isGift) }
    }
    func slot(_ name: String) -> Slot? { slots[name] }

    // MARK: Outlines

    private var outlines: [Int64: StickerOutline?] = [:]
    private var outlineWaiters: [Int64: [(StickerOutline?) -> Void]] = [:]
    /// What TDLib knows of a sticker's shape without its file (an offline request), now or in a moment; nil: nothing.
    func outline(_ file: Int64, _ then: @escaping (StickerOutline?) -> Void) {
        if let known = outlines[file] { return then(known) }
        guard loadsFromServer else { return then(nil) }
        outlineWaiters[file, default: []].append(then)
        guard outlineWaiters[file]?.count == 1 else { return }
        account.client.send(TDObject("getStickerOutline", ["sticker_file_id": file, "for_animated_emoji": false, "for_clicked_animated_emoji_message": false])) { [weak self] result in
            guard let self else { return }
            let outline = StickerOutline(result)
            self.outlines[file] = .some(outline)
            for then in self.outlineWaiters.removeValue(forKey: file) ?? [] { then(outline) }
        }
    }

    /// The layer for a `Media` slot with one of this service's names; nil for other names.
    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        if element.style.image == SpoilerDustLayer.media { return SpoilerDustLayer(SpoilerDustLayer.media) }
        if slots[element.style.image] == nil, PeerMarksLayer.handles(element.style.image, account.store) { return PeerMarksLayer(self) }
        guard slots[element.style.image] != nil || Self.prefixes.contains(where: element.style.image.hasPrefix) else { return nil }
        return makeLayer()
    }

    func makeLayer() -> StickerLayer {
        let layer = StickerLayer(self)
        layers.removeAll { $0.layer == nil }
        layers.append(WeakLayer(layer: layer))
        return layer
    }

    /// The stickers of emoji reactions; nil for one TDLib does not know.
    private var reactions: [String: TDObject?] = [:]
    /// `part`: "select_animation" as the strip and the picker show it, "static_icon" in a message's chip.
    private func reaction(_ emoji: String, _ part: String) -> TDObject? {
        if let known = reactions[emoji] { return known?.object(part) ?? known?.object("select_animation") }
        guard loadsFromServer else { return nil }
        reactions[emoji] = .some(nil)
        account.client.send(TDObject("getEmojiReaction", ["emoji": emoji])) { [weak self] result in
            guard let self, result.type == "emojiReaction" else { return }
            self.reactions[emoji] = result
            for entry in self.layers { if let layer = entry.layer, layer.name.hasSuffix(":" + emoji) { layer.refresh() } }
        }
        return nil
    }

    /// A reaction's animation: "around_animation", "center_animation" or "effect_animation"; of a custom emoji's own, those of its emoji (EmojiScreenEffect.addReactionAnimation).
    func reactionFile(_ key: String, _ part: String) -> TDObject? {
        let emoji = MessageReactions.customId(key).map { sticker($0)?.string("emoji") ?? "" } ?? key
        guard !emoji.isEmpty, reaction(emoji, part) != nil else { return nil }
        return reactions[emoji]??.object(part)?.object("sticker")
    }

    /// The sticker behind a `Media` name, with the emoji's id for custom ones.
    func resolve(_ name: String) -> (sticker: TDObject?, id: Int64?, alt: String) {
        if let sticker = slots[name]?.sticker { return (sticker, nil, sticker.string("emoji") ?? "") }
        for prefix in [Self.reactionPrefix, Self.stillReactionPrefix] where name.hasPrefix(prefix) {
            let emoji = String(name.dropFirst(prefix.count))
            return (reaction(emoji, "select_animation"), nil, emoji)
        }
        if name.hasPrefix(Self.chipPrefix), Self.parse(String(name.dropFirst(Self.chipPrefix.count))) == nil {
            let emoji = String(name.dropFirst(Self.chipPrefix.count))
            return (reaction(emoji, "static_icon"), nil, emoji)
        }
        guard let prefix = Self.prefixes.first(where: name.hasPrefix), let (id, alt) = Self.parse(String(name.dropFirst(prefix.count))) else { return (nil, nil, "") }
        let sticker = sticker(id)
        return (sticker, id, sticker?.string("emoji") ?? alt)
    }

    func isMissing(_ id: Int64) -> Bool { missing.contains(id) || failed.contains(id) || !loadsFromServer }

    /// An emoji of the system font, as large as fits the slot.
    func glyph(_ emoji: String, width: Int, height: Int) -> LoomCGImage? {
        let key = "\(emoji)@\(width)x\(height)"
        if let image = glyphs[key] { return image }
        guard let pixels = Self.glyphPixels(emoji, width: width, height: height) else { return nil }
        let image = LoomCGImage.bgra(pixels, width: width, height: height)
        if glyphs.count > 200 { glyphs.removeAll() }
        glyphs[key] = image
        return image
    }

    static func glyphPixels(_ emoji: String, width: Int, height: Int) -> [UInt8]? {
        let side = Double(min(width, height))
        guard !emoji.isEmpty, side >= 4, let face = Self.face else { return nil }
        // The face as wide as in Telegram's stickers, its middle in the slot's middle.
        let size = side * Self.inkShare / face.width
        return draw(MessageReactions.display(emoji), size: size, x: Double(width) / 2 - face.midX * size,
                    baseline: Double(height) / 2 - face.midY * size, width: width, height: height)
    }

    /// How much of its square a face fills in Telegram's emoji stickers: 23.5 of the 30 points of a reaction on the Mac.
    static let inkShare = 0.78

    /// Where the font's emoji really are, for a font size of 1 with the pen at 0: fonts place and size them differently
    /// (Noto Color Emoji's are a sixth larger than Apple's, off the middle of their advance), so 😀 is measured once.
    static let face: CGRect? = {
        let box = 160, size = 100.0, x = 20.0, baseline = 120.0
        guard let pixels = draw("😀", size: size, x: x, baseline: baseline, width: box, height: box) else { return nil }
        var (left, right, top, bottom) = (box, -1, box, -1)
        for row in 0..<box {
            for column in 0..<box where pixels[(row * box + column) * 4 + 3] > 96 {
                left = min(left, column); right = max(right, column); top = min(top, row); bottom = max(bottom, row)
            }
        }
        guard right > left, bottom > top else { return nil }
        return CGRect(x: (Double(left) - x) / size, y: (Double(top) - baseline) / size, width: Double(right - left + 1) / size, height: Double(bottom - top + 1) / size)
    }()

    private static func draw(_ text: String, size: Double, x: Double, baseline: Double, width: Int, height: Int) -> [UInt8]? {
        guard let canvas = Canvas(width: width, height: height), let layout = try? FontSystem.createTextLayout(text) else { return nil }
        // The text font has a heart and a few more signs of its own, in one colour.
        let font = LoomShapedFont(name: ColorEmoji.font, size: CGFloat(size)) == nil ? ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter" : ColorEmoji.font
        try? layout.addSpan(0, layout.length, font, Float(size), 400, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return nil }
        for run in 0..<8 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, x, baseline), LoomLinux.Color(r: 1, g: 1, b: 1, a: 1)) }
        return canvas.pixels()
    }
}

/// One sticker or custom emoji on screen, in a text or a `Media` slot: it plays while Loom says it is visible.
public final class StickerLayer: LoomHostedLayer, LoomInlineMedia {
    public let layer = LoomCALayer()
    private weak var owner: CustomEmoji?
    public private(set) var name = ""
    private(set) var emojiId: Int64?
    /// What the slot shows, for the tests.
    var shows: String { placeholder != nil ? "outline" : layer.contents == nil ? "" : frames?.image == nil ? "glyph" : "picture" }
    private var size = CGSize.zero
    private var scale: CGFloat = 2
    private var tint: LoomCGColor?
    private var playable = false
    private var frames: StickerFrames?
    /// The sticker's picture is here.
    var onPicture: (() -> Void)?

    init(_ owner: CustomEmoji) {
        self.owner = owner
        layer.contentsGravity = .resizeAspect
    }

    deinit { frames?.remove(self) }

    public var playsMedia: Bool { true }

    public func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        if element.style.image.hasPrefix(CustomEmoji.statusPrefix) {
            selected = element.style.value > 0
            return show(element.style.image, size: size, scale: scale, tint: owner?.statusColor(selected: selected))
        }
        show(element.style.image, size: size, scale: scale, tint: CustomEmoji.color(in: element.style.image)?.loom ?? theme.colors["text"])
    }

    private var selected = false
    /// The palette changed.
    func recolor() {
        guard name.hasPrefix(CustomEmoji.statusPrefix) else { return }
        show(name, size: size, scale: scale, tint: owner?.statusColor(selected: selected))
    }

    /// The device's pixels per point, for texts, which do not tell it.
    public static var deviceScale: CGFloat = 2

    func show(_ name: String, size: CGSize, scale: CGFloat?, tint: LoomCGColor?) {
        let scale = scale ?? Self.deviceScale
        guard name != self.name || size != self.size || scale != self.scale || tint != self.tint else { return }
        (self.name, self.size, self.scale, self.tint) = (name, size, scale, tint)
        layer.contentsScale = scale
        refresh()
    }

    /// What the picture shows, without its colour. It stays until the next one of the same emoji is ready: its sticker became known, it got another size or colour.
    private var pictured: String?
    private var subject: String { CustomEmoji.parse(name).map { "\($0.id)" } ?? name }

    /// Finds the picture again: the sticker or its file arrived.
    func refresh() {
        guard let owner, size.width > 0, size.height > 0 else { return }
        if pictured != nil, pictured != subject { set(nil) }
        let (sticker, id, alt) = owner.resolve(name)
        emojiId = id
        let box = (Int((size.width * scale).rounded()), Int((size.height * scale).rounded()))
        let slot = owner.slot(name)
        guard let sticker else {
            use(nil)
            endWait()
            // Only an emoji without a sticker of its own is drawn by the font; one still being asked about leaves its place empty.
            if id.map({ owner.isMissing($0) }) ?? !alt.isEmpty { set(owner.glyph(alt, width: box.0, height: box.1)) } else if id == nil { set(nil) }
            return
        }
        guard let path = owner.path(sticker.object("sticker"), then: { [weak self] in self?.refresh() }) else {
            use(nil)
            wait(sticker, isGift: slot?.isGift == true)
            return
        }
        let w = Double(max(1, sticker.int("width") ?? 512)), h = Double(max(1, sticker.int("height") ?? 512))
        let fit = min(Double(box.0) / w, Double(box.1) / h)
        var color: String?
        if sticker.object("full_type")?.bool("needs_repainting") == true, let c = tint?.components, c.count >= 3 {
            color = RGBA(Double(c[0]), Double(c[1]), Double(c[2]), c.count > 3 ? Double(c[3]) : 1).hex
        }
        var play = slot?.play ?? .loop
        if play == .chat { play = owner.loopsStickers() ? .loop : .once }
        let key = StickerFrames.Key(path: path, width: max(1, Int((w * fit).rounded())), height: max(1, Int((h * fit).rounded())), tint: color, play: play)
        guard frames?.key != key else { return }
        use(StickerFrames.shared(key))
        if frames?.image == nil, frames?.failed != true {
            wait(sticker, isGift: slot?.isGift == true)
        }
    }

    // MARK: Until the picture is here

    private(set) var placeholder: StickerPlaceholder?
    private var awaited: Int64?

    private func wait(_ sticker: TDObject, isGift: Bool) {
        guard let owner, layer.contents == nil, let file = sticker.object("sticker")?.int("id") else { return }
        awaited = file
        owner.outline(file) { [weak self] outline in
            guard let self, self.awaited == file, self.layer.contents == nil else { return }
            let w = CGFloat(max(1, sticker.int("width") ?? 512)), h = CGFloat(max(1, sticker.int("height") ?? 512))
            let fit = min(self.size.width / w, self.size.height / h)
            let shown = isGift ? self.size : CGSize(width: w * fit, height: h * fit)
            let placeholder = self.placeholder ?? StickerPlaceholder()
            placeholder.show(outline, file: file, look: StickerPlaceholder.look(gift: isGift, width: shown.width), size: shown, box: isGift ? CGSize(width: 512, height: 512) : CGSize(width: w, height: h), scale: self.scale)
            LoomCATransaction.begin()
            LoomCATransaction.setDisableActions(true)
            placeholder.layer.frame = CGRect(x: (self.size.width - shown.width) / 2, y: (self.size.height - shown.height) / 2, width: shown.width, height: shown.height)
            if placeholder.layer.superlayer == nil { self.layer.addSublayer(placeholder.layer) }
            LoomCATransaction.commit()
            placeholder.setMoving(self.playable)
            self.placeholder = placeholder
        }
    }

    private func endWait() {
        awaited = nil
        placeholder?.leave()
        placeholder = nil
    }

    private func use(_ new: StickerFrames?) {
        frames?.remove(self)
        frames = new
        guard let new else { return }
        new.add(self) { [weak self] in
            guard let self else { return }
            if let image = $0.image {
                self.set(image)
                self.endWait()
                self.onPicture?()
            } else if $0.failed, let owner = self.owner, owner.slot(self.name)?.isGift != true {
                self.endWait()
                self.set(owner.glyph(owner.resolve(self.name).alt, width: Int(self.size.width * self.scale), height: Int(self.size.height * self.scale)))
            }
        }
        if playable, moves { new.play(self, true) }
    }

    private func set(_ image: LoomCGImage?) {
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.contents = image
        LoomCATransaction.commit()
        pictured = image == nil ? nil : subject
    }

    public func setPlayable(_ playable: Bool) {
        guard playable != self.playable else { return }
        self.playable = playable
        placeholder?.setMoving(playable)
        frames?.play(self, playable && moves)
    }

    private var moves: Bool { (owner?.slot(name)?.play == .chat ? owner?.animatesStickers() : owner?.animates()) == true && !name.hasPrefix(CustomEmoji.stillReactionPrefix)
        && !(emojiId == nil && name.hasPrefix(CustomEmoji.chipPrefix)) }

    public func hosted(in view: LoomPlatformView?) {}
}
