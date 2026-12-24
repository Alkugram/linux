import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The name of a new bot (the Mac's CreateBotUsername): "bot" is added when the typed text has none of the allowed endings.
struct BotUsername: Equatable {
    enum Problem: String { case invalid, startsWithNumber, tooShort, tooLong }
    static let longest = 32

    let typed: String
    let ending: String
    /// Added to the typed text.
    let suffix: String

    init(_ typed: String, premium: [String]) {
        self.typed = typed
        let lower = typed.lowercased()
        let found = (["bot"] + premium).sorted { $0.count > $1.count }.first { lower.count > $0.count && lower.hasSuffix($0) }
        ending = found ?? "bot"
        suffix = found == nil ? "bot" : ""
    }

    var name: String { typed + suffix }
    var needsPremium: Bool { ending != "bot" }

    var problem: Problem? {
        guard name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }) else { return .invalid }
        if let first = name.utf8.first, (48...57).contains(first) { return .startsWithNumber }
        return name.count < 5 ? .tooShort : name.count > Self.longest ? .tooLong : nil
    }
}

/// Making what a bot asks for: a bot it will manage, a group or a channel. Nothing is made before the button of a window
/// that names the bot.
extension BotActions {
    /// The premium endings, without "bot" itself.
    private var endings: [String] { account.store.botSuffixes.map { $0.lowercased() }.filter { !$0.isEmpty && $0 != "bot" } }
    private var isPremium: Bool { account.store.myId.flatMap { account.store.users[$0]?.isPremium } ?? false }

    // MARK: A bot

    /// The Mac's window (compose.createbot): name and username, then the bot. The new bot's id; nil when it was not made.
    public func createBot(manager: Int64, name: String, username: String, viaLink: Bool = false, open: Bool = true) async -> Int64? {
        guard active else { log("create bot: not opened"); return nil }
        let user = account.store.users[manager]
        let state: [String: Value] = ["managerUsername": .string(user?.username.flatMap { $0.isEmpty ? nil : $0 } ?? user?.name ?? ""), "botName": .string(String(name.prefix(64))),
                                      "botUsername": .string(String(username.prefix(BotUsername.longest))), "openAutomatically": .bool(open)]
        let made = await modals.present("compose.createbot", state: state, libraries: ["account", "createBot", "navigate"]) { [self] libraries in
            libraries.implementSource("account.isPremium") { [self] _, _, update in update(.bool(isPremium)); return {} }
            libraries.implementSource("createBot.managerAvatar") { [self] _, _, update in update(.string(avatar(manager, 70))); return {} }
            libraries.implement("createBot.suffix") { [self] args in .string(BotUsername(args[0].text, premium: endings).suffix) }
            libraries.implementSource("createBot.username") { [self] args, _, update in
                let typed = args[0].text, premium = args[1].isTruthy, username = BotUsername(typed, premium: endings)
                @MainActor func show(_ issue: String?) {
                    update(.record(["text": .string(typed), "premium": .bool(premium), "available": .bool(issue == nil),
                                    "issue": self.issue(issue ?? "hint", username), "error": .bool(issue != nil && issue != "hint")]))
                }
                if let problem = username.problem { show(problem.rawValue); return {} }
                if username.needsPremium, !premium { show("premiumRequired"); return {} }
                show("hint")
                let task = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard !Task.isCancelled else { return }
                    let answer = await self.request(TDObject("checkBotUsername", ["username": username.name.lowercased(), "is_secondary": false]))
                    guard !Task.isCancelled else { return }
                    switch answer?.type {
                    case "checkChatUsernameResultOk": show(nil)
                    case "checkChatUsernameResultUsernameOccupied": show("taken")
                    default: show("invalid")
                    }
                }
                return { task.cancel() }
            }
            libraries.implementAction("createBot.create") { [self] args, call in
                let name = args[0].text, username = BotUsername(args[1].text, premium: endings)
                Task { @MainActor in
                    do {
                        let user = try await self.account.client.request(TDObject("createBot", ["manager_bot_user_id": manager, "name": name, "username": username.name, "via_link": viaLink]))
                        call.send("created", [.string("\(user.int("id") ?? 0)"), .null])
                    } catch {
                        self.log("createBot: \(error)")
                        call.send("created", [.null, self.failure("\(error)", username)])
                    }
                }
            }
            libraries.implementAction("createBot.successNotice") { [self] args, _ in
                modals.toast([args[0].text, args[1].text].filter { !$0.isEmpty }.joined(separator: "\n"))
            }
            // No Premium is sold here.
            libraries.implementAction("createBot.openPremiumLimits") { [self] _, _ in showPremium() }
            libraries.implementAction("navigate.premium") { [self] _, _ in showPremium() }
            libraries.implementAction("navigate.chat") { [self] args, _ in
                guard let user = Int64(args[0].text) else { return }
                Task { @MainActor in if let chat = await self.pickers.chat(for: user) { self.openChat(chat, "") } }
            }
        }
        return (made?.asString).flatMap { Int64($0) }.flatMap { $0 == 0 ? nil : $0 }
    }

    private func issue(_ kind: String, _ username: BotUsername) -> Value {
        let premium = Value.list(endings.map { .string($0) })
        switch kind {
        case "hint" where !endings.isEmpty: return .record(["kind": .string("premiumHint"), "freeEnding": .string("bot"), "endings": premium])
        case "tooLong": return .record(["kind": .string(kind), "limit": .int(BotUsername.longest)])
        case "premiumRequired": return .record(["kind": .string(kind), "ending": .string(username.ending)])
        case "suffixLimit": return .record(["kind": .string(kind), "limit": .int(2), "endings": premium])
        default: return .record(["kind": .string(kind)])
        }
    }

    private func failure(_ error: String, _ username: BotUsername) -> Value {
        func failed(_ kind: String) -> Value { .record(["kind": .string("failed"), "issue": issue(kind, username)]) }
        if error.contains("BOT_CREATE_LIMIT_EXCEEDED") {
            // TDLib tells the account's own limit only; the others are the server's usual ones.
            let own = (account.store.options["owned_bot_count_max"] as? NSNumber)?.intValue
            return .record(["kind": .string("limitExceeded"), "premium": .bool(isPremium), "standardLimit": .int(isPremium ? 20 : own ?? 20), "premiumLimit": .int(isPremium ? own ?? 40 : 40)])
        }
        if error.contains("USERNAME_OCCUPIED") { return failed("taken") }
        if error.contains("USERNAME_INVALID") { return failed("invalid") }
        if error.contains("PREMIUM") { return failed("premiumRequired") }
        return failed("failed")
    }

    func showPremium() {
        openPremium?()
    }

    // MARK: A group or a channel

    /// A new chat that meets the button's requirements: its name, a link when it must be public. The form says what the bot gets.
    func createChat(_ request: ReplyMarkup.ChatRequest, bot: String) async -> Int64? {
        let channel = request.channel, public_ = request.username == true
        var rows: [ModalForm.Row] = [.text("name", placeholder: strings(channel ? "Channel.ChannelNameHolder" : "PeerInfo.GroupName.Placeholder", fallback: "Name"), limit: 128)]
        if public_ { rows.append(.text("link", placeholder: "t.me/" + strings("CreateGroup.Requires.Username.Placeholder", fallback: "link"), limit: 32)) }
        let about = strings.filled("AlkuGram.Bot.ShareNewChat", [bot], fallback: "The new chat will be shared with %@: the bot will get its name, username and photo.") + botPart(request)
        var form = ModalForm(title: createTitle(channel), sections: [.init(footer: about, rows: rows)], ok: strings("Compose.Create", fallback: "Create"))
        var made: Int64?
        form.check = { [self] values in
            let name = values.text("name").trimmingCharacters(in: .whitespacesAndNewlines), link = values.text("link")
            if name.isEmpty { return .init("name") }
            if public_, made == nil {
                let status = await account.checkUsername(link)
                if status != "available" { return .init("link", usernameError(status)) }
            }
            do {
                // Once made, a second press only tries the link again.
                let chat: Int64
                if let made { chat = made } else { chat = try await account.createSupergroup(title: name, channel: channel, about: "", autoDelete: 0) }
                made = chat
                if public_ { try await account.setUsername(chat, link) }
                if request.forum == true, let group = account.store.chats[chat]?.raw.object("type")?.int("supergroup_id") {
                    _ = try await account.client.request(TDObject("toggleSupergroupIsForum", ["supergroup_id": group, "is_forum": true, "has_forum_tabs": false, "has_forum_sidebar": false]))
                }
                return nil
            } catch {
                log("new chat for a bot: \(error)")
                return .init(public_ && made != nil ? "link" : "name", strings("UnknownError", fallback: "An error occurred, please try again later."))
            }
        }
        return await modals.form(form) == nil ? nil : made
    }

    func createTitle(_ channel: Bool) -> String {
        channel ? strings("ChoosePeer.Requirements.Channel.Create", fallback: "Create a New Channel for This") : strings("ChoosePeer.Requirements.Group.Create", fallback: "Create a New Group for This")
    }

    /// Sharing may also bring the bot in (shareChatWithBot adds and promotes it by itself), so the dialogs say so.
    func botPart(_ request: ReplyMarkup.ChatRequest) -> String {
        if !request.botRights.isEmpty {
            let rights = request.botRights.compactMap { Self.rightNames[$0].map { strings($0) } }
            return "\n\n" + strings("AlkuGram.Bot.ShareChat.Admin", fallback: "The bot will become an administrator there.") + (rights.isEmpty ? "" : " " + rights.joined(separator: ", ") + ".")
        }
        return request.botIsMember ? "\n\n" + strings("AlkuGram.Bot.ShareChat.Member", fallback: "The bot will be added there.") : ""
    }
}
