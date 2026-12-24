import AlkuCore
import Foundation
import LoomPlatform
import LoomUICore
import TDClient

/// What bots say about themselves: their commands, the menu button and the description of an empty chat. Read from the
/// full infos of the bot and of groups with bots (reads only; the bot is not told).
public final class BotInfos {
    public struct Command: Equatable {
        public var bot: Int64
        public var name: String
        public var text: String
    }

    /// The button at the composer's left: the list of commands, or a mini app.
    public enum Menu: Equatable {
        case commands
        case webApp(title: String, url: String)
    }

    let account: Account
    private var infos: [Int64: TDObject] = [:]
    private var groups: [Int64: [Command]] = [:]
    private var asked: Set<Int64> = []
    public var onChange: (() -> Void)?

    public init(account: Account) { self.account = account }

    private func bot(_ chat: Int64) -> Int64? {
        account.store.chats[chat].flatMap { $0.type == "chatTypePrivate" ? $0.userId : nil }.flatMap { account.store.users[$0]?.type == "userTypeBot" ? $0 : nil }
    }

    /// Asks once for a chat's bots.
    public func load(_ chat: Int64) {
        guard let object = account.store.chats[chat] else { return }
        let group = object.type == "chatTypeBasicGroup" || (object.type == "chatTypeSupergroup" && object.raw.object("type")?.bool("is_channel") != true)
        guard bot(chat) != nil || group, asked.insert(chat).inserted else { return }
        Task { @MainActor [weak self] in
            guard let self, let full = await self.account.fullInfo(chat) else { self?.asked.remove(chat); return }
            self.take(full, chat: chat)
        }
    }

    private func take(_ full: TDObject, chat: Int64) {
        if let bot = bot(chat) { infos[bot] = full.object("bot_info") } else { groups[chat] = full.objects("bot_commands").flatMap(Self.commands) }
        onChange?()
    }

    private static func commands(_ list: TDObject) -> [Command] {
        let bot = list.int("bot_user_id") ?? 0
        return list.objects("commands").map { Command(bot: bot, name: $0.string("command") ?? "", text: $0.string("description") ?? "") }
    }

    /// Full infos change by updates.
    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateUserFullInfo":
            guard let user = update.int("user_id"), let info = update.object("user_full_info")?.object("bot_info") else { return }
            infos[user] = info
            onChange?()
        case "updateSupergroupFullInfo", "updateBasicGroupFullInfo":
            let id = update.int("supergroup_id") ?? update.int("basic_group_id")
            let key = update.type == "updateSupergroupFullInfo" ? "supergroup_id" : "basic_group_id"
            guard let full = update.object("supergroup_full_info") ?? update.object("basic_group_full_info") else { return }
            for chat in asked where account.store.chats[chat]?.raw.object("type")?.int(key) == id { take(full, chat: chat) }
        default: break
        }
    }

    public func info(_ chat: Int64) -> TDObject? { bot(chat).flatMap { infos[$0] } }

    public func commands(_ chat: Int64) -> [Command] {
        if let bot = bot(chat) {
            return infos[bot]?.objects("commands").map { Command(bot: bot, name: $0.string("command") ?? "", text: $0.string("description") ?? "") } ?? []
        }
        return groups[chat] ?? []
    }

    public func menu(_ chat: Int64) -> Menu? {
        guard let info = info(chat) else { return nil }
        if let button = info.object("menu_button"), let url = button.string("url"), !url.isEmpty { return .webApp(title: button.string("text") ?? "", url: url) }
        return commands(chat).isEmpty ? nil : .commands
    }

    /// The commands that start with what follows the "/"; nil when the text is not a command being typed.
    public static func query(_ text: String) -> String? {
        guard text.hasPrefix("/") else { return nil }
        let word = text.dropFirst()
        return word.contains(where: \.isWhitespace) || word.contains("@") ? nil : word.lowercased()
    }

    /// The width of a mini app's title in the menu button.
    public static func width(_ title: String) -> CGFloat { ChatPaneLibrary.width(title, LoomShapedFont.systemFont(ofSize: 13, weight: .medium)) }

    /// The text a command is sent as: in a group with the bot's name, so that the others leave it alone.
    public func text(_ command: Command, in chat: Int64) -> String {
        guard bot(chat) == nil, let name = account.store.users[command.bot]?.username, !name.isEmpty else { return "/" + command.name }
        return "/" + command.name + "@" + name
    }
}
