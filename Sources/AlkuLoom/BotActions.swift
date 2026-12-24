import AlkuCore
import Foundation
import LoomCore
import TDClient

/// What the buttons of bots do (the Mac's `messageButtonInteractions` and `requestMessageActionCallback`).
///
/// Bots are strangers: whatever gives one the user's account, phone, location or chats, opens an address outside the app
/// or signs in somewhere waits for a click on a confirmation, whatever the server says about skipping it. The tests in
/// BotTests.swift check that no such request goes out before that click.
@MainActor
public final class BotActions {
    let account: Account
    let strings: Strings
    let modals: ModalHost
    let pickers: PeerPicker

    // Set by the app.
    /// A link of Telegram's own (LinkOpener confirms what it does).
    public var openLink: (String) -> Void = { _ in }
    /// Gives a web address to the desktop; only what the user confirmed comes here.
    public var openOutside: (String) -> Void = { _ in }
    public var openProfile: (Int64) -> Void = { _ in }
    public var copy: (String) -> Void = { _ in }
    /// Puts a text in the open chat's composer and focuses it.
    public var setField: (String) -> Void = { _ in }
    /// Opens a chat with a text in its composer, unsent.
    public var openChat: (_ chat: Int64, _ text: String) -> Void = { _, _ in }
    /// A mini app's button.
    /// The Premium page.
    public var openPremium: (() -> Void)?
    public var openWebApp: ((WebAppRequest) -> Void)?
    /// Sends a content to the open chat through the composer (`pane.send`): slow mode and refusals hold.
    public var sendContent: (_ content: [String: Any], _ reply: SendOptions.Reply?) -> Bool = { _, _ in false }
    /// The poll editor: a quiz, a regular poll, or either.
    public var openPoll: ((_ quiz: Bool?) -> Void)?
    /// The place picker.
    public var openPlace: ((_ done: @escaping (PickedPlace?) -> Void) -> Void)?
    /// False in screenshots of a real account: nothing a bot could notice is sent.
    public var active = true
    /// A picture name for a bot's photo.
    public var avatar: (_ user: Int64, _ size: Int) -> String = { id, _ in "peer:\(id)" }
    /// Words for a refused link (`Account.checkUsername`).
    public var usernameError: (String) -> String = { _ in "" }
    public var log: (String) -> Void = { _ in }
    /// Pays a message's invoice, or shows its receipt (Payments+Host.swift).
    public var onPay: ((HistoryMessage) -> Void)?

    /// The callback waiting for its answer: one at a time per message, as pressing again would ask the bot twice.
    private var waiting: Set<String> = []

    public init(account: Account, strings: Strings, modals: ModalHost, pickers: PeerPicker) {
        self.account = account
        self.strings = strings
        self.modals = modals
        self.pickers = pickers
    }

    // MARK: - Buttons under a message

    /// A click on a button under a message, by its target "markup:<message>:<row>:<column>".
    public func press(_ target: String, chat: Int64) async {
        guard let place = HistoryMarkup.parse(target),
              let message = account.history.messages(chat).first(where: { $0.id == place.message }),
              let button = message.inlineMarkup?.button(place.row, place.column) else { return }
        await press(button, of: message)
    }

    public func press(_ button: ReplyMarkup.Button, of message: HistoryMessage) async {
        guard active, message.delivery == .sent, message.deletedAt == nil else { log("bot button: not pressed"); return }
        let bot = message.viaBotId ?? message.senderUserId ?? 0
        switch button.action {
        case let .url(url): await openAddress(url)
        case let .login(url, id): await login(url, id, message)
        case let .callback(data):
            if let error = await callback(TDObject("callbackQueryPayloadData", ["data": data]), message) { account.client.tell(error) }
        case let .callbackWithPassword(data): await callbackWithPassword(data, message)
        case .game: await game(message, bot: bot)
        case let .switchInline(query, target): await switchInline(query, target, bot: bot)
        case .pay:
            onPay?(message)
        case let .user(id): await profile(id)
        case let .copy(text):
            copy(text)
            modals.toast(strings("Share.Link.Copied", fallback: "Copied to Clipboard"))
        case let .webApp(url): webApp(WebAppRequest(bot: bot, chat: message.chatId, url: url, title: button.text, source: .inlineButton))
        case .disabled: break
        default: unsupported()
        }
    }

    func unsupported() { modals.toast(strings("AlkuGram.Bot.Unsupported", fallback: "This button is not supported yet.")) }

    public func webApp(_ request: WebAppRequest) {
        if let openWebApp { openWebApp(request) } else { unsupported() }
    }

    // MARK: Addresses

    /// Opens an address from a bot: Telegram's own in the app, others outside after the user has seen where they lead.
    public func openAddress(_ url: String) async {
        if LinkAction.isTelegram(url) { openLink(url); return }
        guard let address = LinkAction.external(url) else {
            modals.toast(strings("AlkuGram.Link.Invalid", fallback: "This link doesn't work."))
            return
        }
        guard Lockdown.rule(.links) == .allow else { Lockdown.openLink(address) { [weak self] in self?.openOutside(address) }; return }
        guard await modals.confirm(title: strings("InAppLinks.Confirm.OpenExternal.Header", fallback: "Open Link"), text: question(address),
                                   ok: strings("InAppLinks.Confirm.OpenExternal.OK", fallback: "Open")) else { return }
        openOutside(address)
    }

    /// "Do you want to open …?", with the real host when the shown one has letters of other alphabets.
    func question(_ address: String) -> String {
        var text = strings("InAppLinks.Confirm.OpenExternalNew", fallback: "Do you want to open \"%@\"?").replacingFirst("%@", with: address)
        if let host = URLComponents(string: address)?.encodedHost, host.contains("xn--") {
            text += "\n\n" + strings.filled("InAppLinks.IDNWarning", [Self.host(address), host], fallback: "This link may be deceptive.\nDisplayed: %1$@\nActual: %2$@")
        }
        return text
    }

    /// The host as it is written in an address.
    static func host(_ address: String) -> String {
        let rest = address.range(of: "://").map { address[$0.upperBound...] } ?? address[...]
        let authority = rest.prefix { !"/?#".contains($0) }
        return String(authority.split(separator: "@").last ?? authority)
    }

    // MARK: Signing in on a site

    /// getLoginUrlInfo only asks what the button opens; the signed address (getLoginUrl) is made after the click.
    private func login(_ url: String, _ id: Int64, _ message: HistoryMessage) async {
        let ask: [String: Any] = ["chat_id": message.chatId, "message_id": message.id, "button_id": id]
        guard let info = await request(TDObject("getLoginUrlInfo", ask)) else { await openAddress(url); return }
        // `skip_confirmation` is for addresses already allowed; this client asks about those too.
        guard info.type == "loginUrlInfoRequestConfirmation" else { await openAddress(info.string("url") ?? url); return }
        let address = info.string("url") ?? url, domain = info.string("domain") ?? Self.host(url)
        let bot = account.store.users[info.int("bot_user_id") ?? 0]?.name ?? "", me = account.store.users[account.store.myId ?? 0]?.name ?? ""
        var options = [(text: strings.filled("Bot.InlineAuth.Option.Login", [domain, me], fallback: "Log in to %@ as %@"), on: true)]
        let writes = info.bool("request_write_access")
        if writes { options.append((text: strings.filled("Bot.InlineAuth.Option.AllowSendMessages", [bot], fallback: "Allow %@ to send me messages"), on: false)) }
        let answer = await modals.alert(title: strings("Bot.InlineAuth.Header", fallback: "Open Link"),
                                        text: strings.filled("Bot.InlineAuth.Title", [address], fallback: "Do you want to open\n%@?"), options: options,
                                        buttons: [.init("ok", strings("Bot.InlineAuth.Open", fallback: "Open"), .accent), .init("cancel", strings("Alert.Cancel", fallback: "Cancel"))])
        guard answer.button == "ok" else { return }
        var target = address
        if answer.options.first == true {
            let signed = await request(TDObject("getLoginUrl", ask.merging(["allow_write_access": writes && answer.options.last == true]) { $1 }))
            // "If an error is returned, then the button must be opened as an ordinary URL."
            target = signed?.string("url") ?? url
        }
        if LinkAction.isTelegram(target) { openLink(target) } else if let target = LinkAction.external(target) { openOutside(target) }
    }

    // MARK: Callbacks

    /// Asks the bot (getCallbackQueryAnswer) and shows its answer: a notice, an alert or an address.
    @discardableResult
    private func callback(_ payload: TDObject, _ message: HistoryMessage) async -> Error? {
        let key = "\(message.chatId):\(message.id):\(payload.string("data") ?? "")"
        guard waiting.insert(key).inserted else { return nil }
        defer { waiting.remove(key) }
        modals.toast(strings("Chat.InlineRequest.Loading", fallback: "Loading..."), seconds: 60)
        do {
            let answer = try await account.client.request(TDObject("getCallbackQueryAnswer", ["chat_id": message.chatId, "message_id": message.id, "payload": payload.fields]))
            await show(answer)
            return nil
        } catch {
            modals.hideToast()
            log("bot button: \(error)")
            return error
        }
    }

    func show(_ answer: TDObject) async {
        let text = answer.string("text") ?? "", url = answer.string("url") ?? ""
        if !text.isEmpty, answer.bool("show_alert") {
            modals.hideToast()
            modals.info(text: text)
        } else if !text.isEmpty {
            modals.toast(text)
        } else {
            modals.hideToast()
        }
        if !url.isEmpty { await openAddress(url) }
    }

    /// A callback that needs the 2-step verification password (handing over a bot in @BotFather).
    private func callbackWithPassword(_ data: String, _ message: HistoryMessage) async {
        if let state = await request(TDObject("canTransferOwnership")), state.type != "canTransferOwnershipResultOk" {
            modals.info(title: strings("Bot.TransferOwner.Error.Title", fallback: "Security Check"), text: strings("Bot.TransferOwner.Error.Text"))
            return
        }
        var form = ModalForm(title: strings("Bot.TransferOwnership.Password.Title", fallback: "Two-Step Verification"), sections: [
            .init(footer: strings("Bot.TransferOwnership.Password.Desc", fallback: "Please enter your 2-Step verification password to complete this action."),
                  rows: [.text("password", secure: true)]),
        ])
        form.check = { [weak self] values in
            guard let self, !values.text("password").isEmpty else { return .init("password") }
            let payload = TDObject("callbackQueryPayloadDataWithPassword", ["password": values.text("password"), "data": data])
            return await self.callback(payload, message) == nil ? nil : .init("password")
        }
        _ = await modals.form(form)
    }

    private func game(_ message: HistoryMessage, bot: Int64) async {
        guard let game = message.content?.object("game"), let name = game.string("short_name"), openWebApp != nil else { unsupported(); return }
        modals.toast(strings("Chat.InlineRequest.Loading", fallback: "Loading..."), seconds: 60)
        let answer = await request(TDObject("getCallbackQueryAnswer", ["chat_id": message.chatId, "message_id": message.id,
                                                                      "payload": ["@type": "callbackQueryPayloadGame", "game_short_name": name] as [String: Any]]))
        modals.hideToast()
        guard let url = answer?.string("url"), !url.isEmpty else { return }
        var app = WebAppRequest(bot: bot, chat: message.chatId, url: url, title: game.string("title") ?? "", source: .game)
        (app.app, app.message) = (name, message.id)
        webApp(app)
    }

    // MARK: Inline mode and profiles

    func switchInline(_ query: String, _ target: ReplyMarkup.InlineTarget, bot: Int64) async {
        guard let name = account.store.users[bot]?.username, !name.isEmpty else { unsupported(); return }
        let text = "@\(name) \(query)"
        switch target {
        case .current: setField(text)
        case .link(let link): openLink(link)
        case let .chosen(users, bots, groups, channels):
            var kinds: PeerPickerRequest.Kinds = []
            if users { kinds.formUnion([.users, .me]) }
            if bots { kinds.insert(.bots) }
            if groups { kinds.insert(.groups) }
            if channels { kinds.insert(.channels) }
            var pick = PeerPickerRequest(source: .chats, kinds: kinds)
            pick.canPost = true
            guard let peer = await pickers.pickOne(pick), let chat = await pickers.chat(for: peer) else { return }
            openChat(chat, text)
        }
    }

    private func profile(_ user: Int64) async {
        // createPrivateChat only makes the chat known here (nothing is sent).
        guard let chat = await pickers.chat(for: user) else { return }
        openProfile(chat)
    }

    func request(_ request: TDObject) async -> TDObject? {
        do { return try await account.client.request(request) } catch { log("\(request.type): \(error)"); return nil }
    }
}

/// A mini app to open: whose, where from, and the address its button has.
public struct WebAppRequest: Equatable {
    public enum Source: Equatable {
        case inlineButton, keyboardButton, menuButton, inlineQuery, game, link, sideMenu
        /// A guard bot's page, which decides whether the user joins a chat.
        case joinGuard
    }
    public var bot: Int64
    public var chat: Int64
    public var url: String
    public var title: String
    public var source: Source
    /// A link's app (its short name; empty for the bot's main one) and start parameter; a game's short name.
    public var app = ""
    /// A game's message.
    public var message: Int64 = 0
    public var start = ""
    /// The join a guard bot decides about.
    public var query: Int64 = 0

    public init(bot: Int64, chat: Int64, url: String, title: String, source: Source) {
        self.bot = bot
        self.chat = chat
        self.url = url
        self.title = title
        self.source = source
    }
}
