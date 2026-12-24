import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient

extension ChatSummary {
    /// The keyboard (or the forced reply) a bot asked for: TDLib's `reply_markup_message`, already narrowed to the user.
    public var replyKeyboard: (message: Int64, markup: ReplyMarkup)? {
        guard let message = raw.object("reply_markup_message"), let id = message.int("id"), id != 0,
              let markup = ReplyMarkup(message.object("reply_markup")), markup.kind != .inline, markup.kind != .remove else { return nil }
        return (id, markup)
    }
}

/// The bot's keyboard under the composer (ChatInputKeyboardLoomLibrary, `isKeyboardShown`): which one shows, whether the
/// user has hidden it, and what the document draws. What its buttons do is in BotActions+Keyboard.swift.
public final class BotKeyboard {
    static let buttonHeight: CGFloat = 34
    static let gap: CGFloat = 2
    /// Five rows and a half (ChatInputView.maxBottomHeight).
    static let maxHeight: CGFloat = 36 * 5 + 17
    static let inset: CGFloat = 3
    static let side: CGFloat = 13

    let account: Account
    let pane: ChatPaneLibrary
    /// The keyboard the user hid, by chat; a new one shows again.
    private var closed: [Int64: Int64] = [:]
    /// Messages whose forced reply has already been set, so that cancelling it holds.
    private var answered: Set<String> = []

    public init(account: Account, pane: ChatPaneLibrary) {
        self.account = account
        self.pane = pane
    }

    /// The open chat's keyboard, where a message can be written.
    public var current: (chat: Int64, message: Int64, markup: ReplyMarkup)? {
        guard let chat = pane.writeChatId, pane.place == nil, pane.editing == nil, pane.canWrite,
              let keyboard = account.store.chats[chat]?.replyKeyboard else { return nil }
        return (chat, keyboard.message, keyboard.markup)
    }

    /// The button beside the emoji: only a keyboard that is not persistent can be hidden.
    public var canToggle: Bool {
        guard let markup = current?.markup, case .keyboard(persistent: false, _, _) = markup.kind else { return false }
        return !markup.rows.isEmpty
    }

    public var isShown: Bool {
        guard let current, !current.markup.rows.isEmpty else { return false }
        return closed[current.chat] != current.message
    }

    public func toggle() {
        guard let current else { return }
        if closed[current.chat] == current.message { closed[current.chat] = nil } else { closed[current.chat] = current.message }
        update()
    }

    static func height(rows: Int) -> CGFloat { rows == 0 ? 0 : CGFloat(rows) * buttonHeight + CGFloat(rows - 1) * gap }

    /// The glass around the keys: 3 points on each side, no taller than five rows and a half.
    public var glassHeight: CGFloat {
        isShown ? min(Self.maxHeight, Self.height(rows: current?.markup.rows.count ?? 0) + Self.inset * 2) : 0
    }

    /// Tells the composer how much room the keyboard takes, its placeholder, and sets a forced reply once.
    public func update() {
        let height = glassHeight == 0 ? 0 : glassHeight + 12
        let placeholder = current?.markup.placeholder ?? ""
        if pane.botPlaceholder != placeholder { pane.botPlaceholder = placeholder; pane.publishComposer() }
        if pane.keyboardHeight != height { pane.keyboardHeight = height; pane.onLayout?() }
        if let current, current.markup.kind == .forceReply, answered.insert("\(current.chat):\(current.message)").inserted, pane.replyTo == nil {
            pane.setReply(current.message)
        }
    }

    /// deleteChatReplyMarkup: a one-time keyboard or a forced reply that was used goes away (TDLib asks for this; the bot does not see it).
    public func used(_ chat: Int64, _ message: Int64) {
        guard account.store.chats[chat]?.replyKeyboard?.message == message else { return }
        account.client.send(TDObject("deleteChatReplyMarkup", ["chat_id": chat, "message_id": message]))
    }

    /// A message went out: a forced reply it answers is used.
    public func sent(_ options: SendOptions, chat: Int64) {
        guard let keyboard = account.store.chats[chat]?.replyKeyboard, keyboard.markup.kind == .forceReply else { return }
        if case .message(keyboard.message, _, _)? = options.reply { used(chat, keyboard.message) }
    }

    /// The composer's `kbd` state.
    public func record(width: CGFloat, scale: Double, palette: Palette) -> Value {
        guard let current, isShown || canToggle else { return .record(["on": .bool(false), "has": .bool(false)]) }
        func swatch(_ name: String) -> Value {
            let color = palette[name]
            return .record(["fill": .string(color.hex), "lightness": .double((max(color.r, color.g, color.b) + min(color.r, color.g, color.b)) / 2)])
        }
        let ink = palette["text"].hex
        let rows: [Value] = current.markup.rows.map { row in
            .list(row.map { button in
                .record(["title": .string(button.text), "style": button.style == .normal ? .null : .string(button.style.rawValue),
                         "emojiFileId": button.emoji.map { .string(String($0)) } ?? .null,
                         "action": .string({ if case .webApp = button.action { return "openWebApp" } else { return "" } }()), "singleEmojiURL": .bool(false)])
            })
        }
        let content: Value = .record([
            "rows": .list(rows), "track": .string("track"), "text": .string("text"),
            "styles": .record(["primary": swatch("accent"), "danger": swatch("redUI"), "success": swatch("greenUI")]),
            "iconPrefix": .string("markup:\(ink):"), "icons": .record(["webapp": .record(["width": .double(10), "height": .double(10)])]),
        ])
        return .record([
            "on": .bool(isShown), "has": .bool(canToggle), "h": .double(Double(glassHeight)),
            "kb": .record(["width": .double(Double(max(0, width - Self.side * 2 - Self.inset * 2))), "scale": .double(scale), "radius": .double(16),
                           "content": content, "revision": .string("\(current.chat):\(current.message)")]),
        ])
    }
}
