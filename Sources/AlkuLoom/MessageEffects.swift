import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Effects sent with messages (EmojiScreenEffect.addPremiumEffect): the effect's emoji beside the time, and its
/// animation, 200 points large, over the chat: once when the message comes, and on a click on the emoji.
public final class MessageEffects {
    let account: Account
    unowned let history: ChatHistoryLibrary
    /// By id; an effect TDLib does not know is kept as nil.
    private var known: [Int64: TDObject?] = [:]
    private var started: Set<String> = []
    public struct Playing: Equatable {
        public let id: String
        public let message: Int64
        /// The slot's name for `Media`.
        public let slot: String
        public let mirrored: Bool
        /// An effect of a premium sticker is half as large again as the sticker.
        public var isSticker = false
        /// The effect of an emoji that was clicked (EmojiClicks.swift).
        public var isEmoji = false
        /// The reaction that has landed, and whether it is a large one; `center`: in the icon's place (ReactionLanding).
        public var reaction: String?
        public var big = false, center = false
    }
    public private(set) var playing: [Playing] = [] { didSet { if playing != oldValue { onChange?() } } }
    public var onChange: (() -> Void)?
    private var runs = 0
    /// EmojiClicks.swift: the last effect of each message, and what each emoji answered.
    var lastEmoji: [Int64: Date] = [:]
    var answers: [String: TDObject] = [:]
    var now: () -> Date = { Date() }
    private var clicked: Set<Int64> = []

    public init(account: Account, history: ChatHistoryLibrary) {
        self.account = account
        self.history = history
    }

    /// getMessageEffect, a read, asked once.
    func effect(_ id: Int64) -> TDObject? {
        if let effect = known[id] { return effect }
        known[id] = .some(nil)
        account.client.send(TDObject("getMessageEffect", ["effect_id": String(id)])) { [weak self] effect in
            guard let self, effect.type == "messageEffect" else { return }
            self.known[id] = effect
            self.history.setNeedsUpdate()
        }
        return nil
    }

    /// The animation's file: a reaction's effect, or a premium sticker's own.
    static func animation(_ effect: TDObject) -> TDObject? {
        let type = effect.object("type")
        if let sticker = type?.object("effect_animation") { return sticker.object("sticker") }
        let full = type?.object("sticker")?.object("full_type")
        return full?.object("premium_animation")
    }

    /// A row with an effect was laid out: one that has just come plays.
    func shown(_ message: HistoryMessage, _ effect: TDObject) {
        let key = "\(message.chatId):\(message.id)"
        guard !started.contains(key), history.isFresh(message, "effect" + key) else { return }
        if play(message, effect) { started.insert(key) }
    }

    /// A click on "effect:<chat>:<message>".
    @discardableResult
    public func tap(_ target: String) -> Bool {
        guard target.hasPrefix("effect:") else { return false }
        let ids = target.split(separator: ":").dropFirst().compactMap { Int64($0) }
        guard ids.count == 2, let message = account.history.messages(ids[0]).first(where: { $0.id == ids[1] }), let id = message.effectId, let effect = effect(id) else { return true }
        play(message, effect)
        return true
    }

    // MARK: Premium stickers

    /// The animation of a premium sticker's effect.
    static func premium(_ message: HistoryMessage) -> TDObject? {
        guard message.contentType == "messageSticker", let content = message.content else { return nil }
        return content.object("sticker")?.object("full_type")?.object("premium_animation")
    }

    /// A premium sticker was laid out: one that has just been sent or has come plays its effect.
    func shownSticker(_ message: HistoryMessage) {
        let key = "\(message.chatId):\(message.id)"
        guard message.delivery == .sent, message.content?.bool("is_premium") == true, !started.contains(key), history.isFresh(message, "effect" + key),
              let file = Self.premium(message) else { return }
        if play(message, file: file, isSticker: true) { started.insert(key) }
    }

    /// A click on a premium sticker plays its effect; the next one opens its set (ChatCompactStickerItem.activateStaticSticker).
    public func tapSticker(_ message: HistoryMessage) -> Bool {
        guard message.content?.bool("is_premium") == true, let file = Self.premium(message) else { return false }
        guard clicked.remove(message.id) == nil else { return false }
        clicked.insert(message.id)
        play(message, file: file, isSticker: true)
        return true
    }

    @discardableResult
    private func play(_ message: HistoryMessage, _ effect: TDObject) -> Bool { play(message, file: Self.animation(effect), isSticker: false) }

    @discardableResult
    private func play(_ message: HistoryMessage, file: TDObject?, isSticker: Bool) -> Bool {
        guard PowerSaving.allows("emoji_effects") else { return true }
        // One at a time for a message, as on the Mac.
        guard !playing.contains(where: { $0.message == message.id }) else { return true }
        let path = history.loadsFromServer ? file.flatMap { history.animationPath($0) } : ChatHistoryLibrary.demoClip("sticker.tgs")
        guard let path else { return false } // comes with the next update, once it is here
        start(message, path: path, isSticker: isSticker)
        return true
    }

    func start(_ message: HistoryMessage, path: String, isSticker: Bool = false, isEmoji: Bool = false) {
        runs += 1
        let id = "effect\(runs)", mirrored = message.isIncoming
        DispatchQueue.main.async {
            self.playing.append(Playing(id: id, message: message.id, slot: "anim:\(mirrored ? "onceflip" : "once"):\(id)|\(path)", mirrored: mirrored, isSticker: isSticker, isEmoji: isEmoji))
        }
    }

    /// The animation of a reaction that has landed on the message's chip.
    func start(_ message: HistoryMessage, path: String, reaction: String, big: Bool, center: Bool) {
        runs += 1
        let id = "effect\(runs)"
        playing.append(Playing(id: id, message: message.id, slot: "anim:once:\(id)|\(path)", mirrored: false, reaction: reaction, big: big, center: center))
    }

    /// Over the chip's icon: 80 points round it, twice the icon in its place; a large one 320, three tenths of that towards the middle of the window
    /// (EmojiScreenEffect.updateScroll, PeerMediaUIHooksInstall.swift:166).
    static func reactionFrame(_ icon: CGRect, big: Bool, center: Bool, room: CGFloat) -> CGRect {
        let side = center ? (big ? 120 : icon.width * 2) : big ? 320 : 80
        let x = big && !center ? (icon.midX < room / 2 ? 1 : -1) * side * 0.3 : 0
        return CGRect(x: icon.midX - side / 2 + x, y: icon.midY - side / 2, width: side, height: side)
    }

    /// An animation reached its end, or its message left the screen.
    public func finished(_ id: String) { playing.removeAll { $0.id == id } }

    /// Where an effect goes over the message's bubble or its sticker: 200 × 200 at the tail's side, 18 past it, centred 10 above the middle.
    public static func frame(_ bubble: CGRect, mirrored: Bool, isSticker: Bool = false, isEmoji: Bool = false) -> CGRect {
        // addAnimation's: 350 × 350, 10 to the left and 5 above the middle.
        if isEmoji { return CGRect(x: (mirrored ? bubble.minX : bubble.maxX - 350) - 10, y: bubble.midY - 350 / 2 - 5, width: 350, height: 350) }
        let size = isSticker ? CGSize(width: bubble.width * 1.5, height: bubble.height * 1.5) : CGSize(width: 200, height: 200)
        return CGRect(x: mirrored ? bubble.minX - 18 : bubble.maxX - size.width + 18, y: bubble.midY - size.height / 2 - 10, width: size.width, height: size.height)
    }
}
