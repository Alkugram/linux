import Foundation
import TDClient

/// The buttons a bot puts under its message (`replyMarkupInlineKeyboard`) or in place of the keyboard
/// (`replyMarkupShowKeyboard`), read from a message's `reply_markup`.
public struct ReplyMarkup: Equatable {
    public enum Kind: Equatable {
        /// Buttons under the message.
        case inline
        /// Buttons under the composer.
        case keyboard(persistent: Bool, resize: Bool, oneTime: Bool)
        /// The composer replies to the message.
        case forceReply
        case remove
    }

    public enum Style: String { case normal, primary, danger, success }

    /// Whose chats "switch inline" offers.
    public enum InlineTarget: Equatable {
        case current
        case chosen(users: Bool, bots: Bool, groups: Bool, channels: Bool)
        case link(String)
    }

    /// Who a "choose users" button asks for.
    public struct UserRequest: Equatable {
        public var id: Int
        public var bot: Bool?
        public var premium: Bool?
        public var limit: Int
    }

    /// Which chat a "choose a chat" button asks for.
    public struct ChatRequest: Equatable {
        public var id: Int
        public var channel: Bool
        public var forum: Bool?
        public var username: Bool?
        public var created: Bool
        public var botIsMember: Bool
        /// The rights the user must have, by their TDLib names.
        public var userRights: [String]
        /// The rights the bot gets in the chat: the user promotes it by sharing.
        public var botRights: [String]
    }

    public enum Action: Equatable {
        // Under a message
        case url(String)
        case login(url: String, id: Int64)
        case callback(String)
        case callbackWithPassword(String)
        case game
        case switchInline(query: String, InlineTarget)
        case pay
        case user(Int64)
        case copy(String)
        case disabled
        // In the keyboard
        case text
        case requestPhone
        case requestLocation
        case requestPoll(regular: Bool, quiz: Bool)
        case requestUsers(UserRequest)
        case requestChat(ChatRequest)
        case createBot(id: Int, name: String, username: String)
        // Both
        case webApp(String)
        case unknown(String)
    }

    public struct Button: Equatable {
        public var text: String
        public var emoji: Int64?
        public var style: Style
        public var action: Action

        public init(text: String, emoji: Int64? = nil, style: Style = .normal, action: Action) {
            self.text = text
            self.emoji = emoji
            self.style = style
            self.action = action
        }
    }

    public var kind: Kind
    public var rows: [[Button]]
    public var placeholder: String
    /// Only for the user the message answers (or mentions).
    public var personal: Bool

    /// Buttons the app puts under a message itself.
    public init(rows: [[Button]]) {
        kind = .inline
        self.rows = rows
        placeholder = ""
        personal = false
    }

    public init?(_ markup: TDObject?) {
        guard let markup else { return nil }
        placeholder = markup.string("input_field_placeholder") ?? ""
        personal = markup.bool("is_personal")
        rows = []
        switch markup.type {
        case "replyMarkupInlineKeyboard": kind = .inline
        case "replyMarkupShowKeyboard":
            kind = .keyboard(persistent: markup.bool("is_persistent"), resize: markup.bool("resize_keyboard"), oneTime: markup.bool("one_time"))
        case "replyMarkupForceReply": kind = .forceReply
        case "replyMarkupRemoveKeyboard": kind = .remove
        default: return nil
        }
        rows = (markup["rows"] as? [Any] ?? []).map { row in
            (row as? [Any] ?? []).compactMap { ($0 as? [String: Any]).map { Button(TDObject($0)) } }
        }.filter { !$0.isEmpty }
        if rows.isEmpty, kind == .inline { return nil }
    }

    public func button(_ row: Int, _ column: Int) -> Button? {
        rows.indices.contains(row) && rows[row].indices.contains(column) ? rows[row][column] : nil
    }
}

extension ReplyMarkup.Button {
    public init(_ button: TDObject) {
        text = (button.string("text") ?? "").replacingOccurrences(of: "\n", with: " ")
        emoji = button.int("icon_custom_emoji_id").flatMap { $0 == 0 ? nil : $0 }
        switch button.object("style")?.type {
        case "buttonStylePrimary": style = .primary
        case "buttonStyleDanger": style = .danger
        case "buttonStyleSuccess": style = .success
        default: style = .normal
        }
        action = ReplyMarkup.Action(button.object("type"))
    }
}

extension ReplyMarkup.Action {
    init(_ type: TDObject?) {
        guard let type else { self = .unknown(""); return }
        func maybe(_ restrict: String, _ value: String) -> Bool? { type.bool(restrict) ? type.bool(value) : nil }
        func rights(_ name: String) -> [String] {
            (type.object(name)?.fields ?? [:]).filter { $0.value as? Bool == true }.map(\.key).sorted()
        }
        switch type.type {
        case "inlineKeyboardButtonTypeUrl": self = .url(type.string("url") ?? "")
        case "inlineKeyboardButtonTypeLoginUrl": self = .login(url: type.string("url") ?? "", id: type.int("id") ?? 0)
        case "inlineKeyboardButtonTypeWebApp", "keyboardButtonTypeWebApp": self = .webApp(type.string("url") ?? "")
        case "inlineKeyboardButtonTypeCallback": self = .callback(type.string("data") ?? "")
        case "inlineKeyboardButtonTypeCallbackWithPassword": self = .callbackWithPassword(type.string("data") ?? "")
        case "inlineKeyboardButtonTypeCallbackGame": self = .game
        case "inlineKeyboardButtonTypeSwitchInline":
            let target = type.object("target_chat")
            let place: ReplyMarkup.InlineTarget
            switch target?.type {
            case "targetChatChosen":
                let types = target?.object("types")
                place = .chosen(users: types?.bool("allow_user_chats") ?? true, bots: types?.bool("allow_bot_chats") ?? true,
                                groups: types?.bool("allow_group_chats") ?? true, channels: types?.bool("allow_channel_chats") ?? true)
            case "targetChatInternalLink": place = .link(target?.string("link") ?? "")
            default: place = .current
            }
            self = .switchInline(query: type.string("query") ?? "", place)
        case "inlineKeyboardButtonTypeBuy": self = .pay
        case "inlineKeyboardButtonTypeUser": self = .user(type.int("user_id") ?? 0)
        case "inlineKeyboardButtonTypeCopyText": self = .copy(type.string("text") ?? "")
        case "inlineKeyboardButtonTypeDisabled": self = .disabled
        case "keyboardButtonTypeText": self = .text
        case "keyboardButtonTypeRequestPhoneNumber": self = .requestPhone
        case "keyboardButtonTypeRequestLocation": self = .requestLocation
        case "keyboardButtonTypeRequestPoll": self = .requestPoll(regular: type.bool("force_regular"), quiz: type.bool("force_quiz"))
        case "keyboardButtonTypeRequestUsers":
            self = .requestUsers(.init(id: Int(type.int("id") ?? 0), bot: maybe("restrict_user_is_bot", "user_is_bot"),
                                       premium: maybe("restrict_user_is_premium", "user_is_premium"), limit: max(1, Int(type.int("max_quantity") ?? 1))))
        case "keyboardButtonTypeRequestChat":
            self = .requestChat(.init(id: Int(type.int("id") ?? 0), channel: type.bool("chat_is_channel"), forum: maybe("restrict_chat_is_forum", "chat_is_forum"),
                                      username: maybe("restrict_chat_has_username", "chat_has_username"), created: type.bool("chat_is_created"),
                                      botIsMember: type.bool("bot_is_member"), userRights: rights("user_administrator_rights"),
                                      botRights: rights("bot_administrator_rights")))
        case "keyboardButtonTypeRequestManagedBot":
            self = .createBot(id: Int(type.int("id") ?? 0), name: type.string("suggested_name") ?? "", username: type.string("suggested_username") ?? "")
        default: self = .unknown(type.type)
        }
    }
}

extension HistoryMessage {
    /// The buttons under the message; nil without any. Keyboards that replace the user's are the chat's (`Store.replyKeyboard`).
    public var inlineMarkup: ReplyMarkup? {
        markupJSON.flatMap(TDObject.parse).flatMap(ReplyMarkup.init)
    }

    /// `reply_markup` as the history keeps it: only the buttons under a message.
    static func inlineMarkup(_ markup: TDObject?) -> String? {
        markup?.type == "replyMarkupInlineKeyboard" ? markup?.json() : nil
    }
}
