import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// The mini apps Telegram shows in Settings (attachmentMenuBot.show_in_side_menu), @wallet among them. AlkuGram leaves that
/// one out unless Hide Wallet is off (AccountViewController on the Mac).
public final class SideMenuBots {
    private let account: Account
    private let emoji: CustomEmoji
    private var bots: [TDObject] = []
    public var onChange: () -> Void = {}

    public init(account: Account, emoji: CustomEmoji) {
        self.account = account
        self.emoji = emoji
    }

    public func apply(_ update: TDObject) {
        guard update.type == "updateAttachmentMenuBots" else { return }
        bots = update.objects("bots")
        onChange()
    }

    var shown: [TDObject] {
        bots.filter { bot in
            guard bot.bool("show_in_side_menu"), let id = bot.int("bot_user_id") else { return false }
            return !(AlkuGramSwitch.hideWallet.isOn && isWallet(id, bot))
        }
    }

    private func isWallet(_ id: Int64, _ bot: TDObject) -> Bool {
        let names = account.store.users[id]?.raw.object("usernames")
        let active = (names?.fields["active_usernames"] as? [String] ?? []) + [names?.string("editable_username") ?? ""]
        return active.contains { $0.lowercased() == "wallet" } || bot.string("name")?.lowercased() == "wallet"
    }

    /// settings.root.loom's rows.
    public var rows: Value {
        .list(shown.map { bot in
            let id = bot.int("bot_user_id") ?? 0
            return .record(["id": .string("bot:\(id)"), "title": .string(bot.string("name") ?? ""), "icon": .string("bot\(id)" + (file(bot) == nil ? "w" : "")), "notActivated": .bool(!bot.bool("is_added")), "disclaimer": .bool(bot.bool("show_disclaimer_in_side_menu"))])
        })
    }

    /// The bot behind a row, and whether the account has it already: adding one is a change that is not made here.
    public func bot(_ row: String) -> (id: Int64, name: String, isAdded: Bool)? {
        guard row.hasPrefix("bot:"), let id = Int64(row.dropFirst(4)), let bot = shown.first(where: { $0.int("bot_user_id") == id }) else { return nil }
        return (id, bot.string("name") ?? "", bot.bool("is_added") && !bot.bool("show_disclaimer_in_side_menu"))
    }

    private func file(_ bot: TDObject) -> String? { bot.object("macos_side_menu_icon").flatMap { emoji.path($0) { [weak self] in self?.onChange() } } }

    /// Its icon ("bot<id>"; "bot<id>w" while the file is on its way, as pictures are kept by name), in the text's colour as the Mac has it.
    public func icon(_ name: String, _ palette: Palette) -> LoomCGImage? {
        guard name.hasPrefix("bot"), let id = Int64(name.dropFirst(3).prefix { $0.isNumber }), let bot = bots.first(where: { $0.int("bot_user_id") == id }),
              let path = file(bot), let data = FileManager.default.contents(atPath: path),
              let (pixels, width, height) = StickerPixels.decode([UInt8](data)) else { return nil }
        let small = StickerPixels.fit(pixels, width, height, into: (48, 48))
        return LoomCGImage.bgra(StickerPixels.repaint(small.0, palette.accent), width: small.1, height: small.2)
    }
}
