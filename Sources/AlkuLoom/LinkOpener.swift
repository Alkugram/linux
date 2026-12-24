import AlkuCore
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// Opens links: Telegram's own inside the app, through getInternalLinkType, and web addresses outside. Whatever joins,
/// starts a bot, sends or adds a proxy waits for a click on a confirmation; the rest are reads.
public final class LinkOpener {
    let account: Account
    let avatars: Avatars
    let strings: Strings
    let modals: ModalHost
    let pickers: PeerPicker

    // Where the links lead, set by the app.
    public var openChat: (Int64) -> Void = { _ in }
    /// The window that makes a bot for another one.
    public var createBot: ((_ manager: Int64, _ name: String, _ username: String) -> Void)?
    public var openWebApp: ((WebAppRequest) -> Void)?
    /// Opens a guard bot's page, which decides about a join.
    public var openGuard: ((_ bot: Int64, _ query: Int64) -> Void)?
    private var guarded: (bot: Int64, query: Int64)?
    /// Shows Start in the bot's chat for a link with a parameter; without it a dialog asks.
    public var prepareStart: ((_ chat: Int64, _ parameter: String) -> Void)?
    public var openProfile: (Int64) -> Void = { _ in }
    /// Shows a message of a chat, in its topic when it has one.
    public var openMessage: (_ chat: Int64, _ message: Int64?, _ topic: SendOptions.Topic?) -> Void = { _, _, _ in }
    /// Puts a text in the open chat's composer, unsent.
    public var setDraft: (String) -> Void = { _ in }
    public var openTab: (String) -> Void = { _ in }
    public var openSettings: (String) -> Void = { _ in }
    /// The window of a shared folder.
    public var folderSharing: FolderSharing?
    public var openLanguage: (String) -> Void = { _ in }
    public var focusSearch: () -> Void = {}
    /// Gives an address to the desktop. Only what `LinkAction.external` lets through comes here.
    public var openOutside: (String) -> Void = { _ in }
    /// An Instant View page (and the address to open when Telegram has no page for it).
    public var openPaid: ((LinkAction.Paid) -> Void)?
    /// Joins a channel that is paid by the month; answers whether it was paid.
    public var subscribe: ((_ link: String, _ info: TDObject, _ picture: String, _ done: @escaping (Bool) -> Void) -> Void)?
    /// (chat, story)
    public var openStory: ((Int64, Int) -> Void)?
    /// (chat, album)
    public var openStoryAlbum: ((Int64, Int) -> Void)?
    /// Shows a `background` in the wallpaper preview.
    public var openBackground: ((TDObject) -> Void)?
    /// The page of the least active groups and channels, for an account that is in too many.
    public var openTooMany: (() -> Void)?
    public var openInstantView: ((_ url: String, _ fallback: String) -> Void)?
    /// The sticker set window (its name); a toast while nobody shows one.
    public var openStickers: ((_ name: String, _ emoji: Bool) -> Void)?
    /// The proxy list has changed (mac7-privacy).
    public var onProxyAdded: (() -> Void)?
    /// A link to a video chat, with its invite hash (GroupCall+Host.swift).
    public var openVideoChat: ((Int64, String) -> Void)?
    public var openGroupCall: ((_ link: String) -> Void)?
    public var log: (String) -> Void = { _ in }

    /// The invite preview's pictures by their document names.
    private var pictures: [String: String] = [:]
    private var generation = 0

    public init(account: Account, avatars: Avatars, strings: Strings, modals: ModalHost, pickers: PeerPicker) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        self.modals = modals
        self.pickers = pickers
    }

    public func open(_ url: String) {
        guard LinkAction.isTelegram(url) else {
            if let address = LinkAction.external(url) { Lockdown.openLink(address) { [weak self] in self?.openOutside(TonExplorer.replaced(address)) } } else { toast("AlkuGram.Link.Unsupported", "This kind of link is not supported yet.") }
            return
        }
        Task { @MainActor in await self.route(url) }
    }

    /// Reads a Telegram link and does what it asks.
    @MainActor
    public func route(_ url: String) async {
        generation += 1
        let current = generation
        guard let type = try? await account.client.request(TDObject("getInternalLinkType", ["link": url])) else {
            toast("AlkuGram.Link.Invalid", "This link doesn't work.")
            return
        }
        // A link clicked since then is the one to open.
        guard current == generation else { return }
        let action = LinkAction(type, url: url)
        log("link: \(type.type)")
        await perform(action)
    }

    @MainActor
    public func perform(_ action: LinkAction) async {
        switch action {
        case let .publicChat(username, draft, profile):
            guard let chat = await publicChat(username) else { return }
            show(chat, draft: draft, profile: profile || draft.isEmpty && isPerson(chat))
        case .message(let url): await message(url)
        case .invite(let url): await invite(url)
        case .folder(let url): await folder(url)
        case let .stickers(name, emoji):
            if let openStickers { openStickers(name, emoji) } else { unsupported() }
        case let .bot(username, parameter): await startBot(username, parameter)
        case let .createBot(manager, username, name):
            guard let createBot, let (_, bot, _) = await self.bot(manager) else { return }
            guard account.store.users[bot]?.raw.object("type")?.bool("can_manage_bots") == true else { toast("AlkuGram.Link.Invalid", "This link doesn't work."); return }
            createBot(bot, name, username)
        case let .botInGroup(username, parameter): await addBot(username, parameter)
        case let .phone(number, draft, profile):
            guard let user = await request(TDObject("searchUserByPhoneNumber", ["phone_number": number, "only_local": false]))?.int("id") else {
                toast("Contacts.PhoneNumber.NotRegistred", "The person with this phone number is not registered on Telegram yet.")
                return
            }
            await showUser(user, draft: draft, profile: profile || draft.isEmpty && isPerson(user))
        case .contact(let token):
            guard let user = await request(TDObject("searchUserByToken", ["token": token]))?.int("id") else { noUser(); return }
            await showUser(user)
        case .share(let text):
            var pick = PeerPickerRequest(source: .chats)
            pick.canPost = true
            guard let peer = await pickers.pickOne(pick), let chat = await pickers.chat(for: peer) else { return }
            show(chat, draft: text)
        case .proxy(let proxy):
            guard let proxy else { toast("AlkuGram.Link.Invalid", "This link doesn't work."); return }
            await addProxy(proxy.object)
        case .business(let name):
            guard let info = await request(TDObject("getBusinessChatLinkInfo", ["link_name": name])), let chat = info.int("chat_id") else { expired(); return }
            show(chat, draft: info.object("text")?.string("text") ?? "")
        case let .story(username, id):
            guard let openStory else { unsupported(); return }
            if let chat = await publicChat(username) { openStory(chat, id) }
        case let .storyAlbum(username, id):
            guard let openStoryAlbum else { unsupported(); return }
            if let chat = await publicChat(username) { openStoryAlbum(chat, id) }
        case let .videoChat(username, hash):
            guard let openVideoChat else { unsupported(); return }
            guard let chat = await publicChat(username) else { return }
            openVideoChat(chat, hash)
        case .groupCall(let link): if let openGroupCall { openGroupCall(link) } else { unsupported() }
        case .savedMessages: if let me = account.store.myId { openChat(me) }
        case .myProfile: if let me = account.store.myId { openProfile(me) }
        case .search: focusSearch()
        case .tab(let tab): openTab(tab)
        case .settings(let page): openSettings(page)
        case .language(let pack): openLanguage(pack)
        case .background(let name):
            guard let openBackground else { unsupported(); return }
            guard let found = await request(TDObject("searchBackground", ["name": name])) else { toast("AlkuGram.Link.Invalid", "This link doesn't work."); return }
            openBackground(found)
        case .unknown(let link):
            if let text = await request(TDObject("getDeepLinkInfo", ["link": link]))?.object("text")?.string("text"), !text.isEmpty { modals.info(text: text) } else { unsupported() }
        case .web(let url):
            if let address = LinkAction.external(url) { openOutside(TonExplorer.replaced(address)) } else { unsupported() }
        case let .botApp(username, name, parameter):
            guard let openWebApp else { unsupported(); return }
            guard let (chat, bot, title) = await self.bot(username) else { return }
            if !name.isEmpty {
                guard await request(TDObject("searchWebApp", ["bot_user_id": bot, "web_app_short_name": name])) != nil else { toast("AlkuGram.Link.Invalid", "This link doesn't work."); return }
            }
            var app = WebAppRequest(bot: bot, chat: chat, url: "", title: title, source: .link)
            (app.app, app.start) = (name, parameter)
            openWebApp(app)
        case .instantView(let url, let fallback):
            if let openInstantView { openInstantView(url, fallback) } else if let address = LinkAction.external(url) { openOutside(address) }
        case .unsupported("internalLinkTypeQrCodeAuthentication"):
            // A sign-in code sent as a link would give the account away with one click: only Settings ▸ Devices takes it.
            modals.info(text: strings("AlkuGram.Link.Clicked"))
        case .paid(let page): if let openPaid { openPaid(page) } else { unsupported() }
        case .unsupported(let type):
            log("link: \(type) is not supported yet")
            unsupported()
        }
    }

    // MARK: - Chats and users

    /// Opens "@name" (a mention, or a t.me link).
    public func openUsername(_ name: String, message: Int64? = nil) {
        generation += 1
        Task { @MainActor in
            guard let chat = await self.publicChat(name) else { return }
            if let message { self.openMessage(chat, message, nil) } else { self.show(chat, profile: self.isPerson(chat)) }
        }
    }

    /// The name or number of a person leads to their profile, that of a bot, group or channel to its chat
    /// (InAppLinks.swift, openResolvedLinkPeer).
    private func isPerson(_ chat: Int64) -> Bool {
        let user = account.store.chats[chat]?.userId ?? chat
        return account.store.users[user].map { $0.raw.object("type")?.type != "userTypeBot" } ?? false
    }

    @MainActor
    private func publicChat(_ username: String) async -> Int64? {
        let name = username.hasPrefix("@") ? String(username.dropFirst()) : username
        guard let chat = await request(TDObject("searchPublicChat", ["username": name]))?.int("id") else { noUser(); return nil }
        return chat
    }

    private func show(_ chat: Int64, draft: String = "", profile: Bool = false) {
        if profile { openProfile(chat); return }
        openChat(chat)
        if !draft.isEmpty { setDraft(draft) }
    }

    @MainActor
    private func showUser(_ user: Int64, draft: String = "", profile: Bool = false) async {
        // createPrivateChat only makes the chat known here; nothing is sent.
        guard let chat = await pickers.chat(for: user) else { noUser(); return }
        show(chat, draft: draft, profile: profile)
    }

    // MARK: - Messages

    @MainActor
    private func message(_ url: String) async {
        guard let info = await request(TDObject("getMessageLinkInfo", ["url": url])), let chat = info.int("chat_id"), chat != 0 else {
            toast("Alert.PrivateChannel.AccessError", "Unfortunately, you can't access this message. You aren't a member of the chat where it was posted.")
            return
        }
        openMessage(chat, info.object("message")?.int("id"), SendOptions.Topic(info.object("topic_id")))
    }

    // MARK: - Invite links

    @MainActor
    private func invite(_ url: String) async {
        let info: TDObject
        do { info = try await account.client.request(TDObject("checkChatInviteLink", ["invite_link": url])) } catch {
            if Self.status(error) == "flood" { toast("JoinLink.FloodError", "Limit exceeded. Please try again later.") } else { expired() }
            return
        }
        let chat = info.int("chat_id") ?? 0
        // `accessible_for` is set while a private chat may be looked at without joining.
        if chat != 0, (info.int("accessible_for") ?? 0) == 0 { openChat(chat); return }
        if let subscription = info.object("subscription_info"), !subscription.bool("can_reuse") {
            // Joining costs Stars every month: the payment card asks. Once paid, the channel is joined.
            guard let subscribe else { unsupported(); return }
            let picture = avatars.name(title: info.string("title") ?? "", accent: info.int("accent_color_id") ?? 0, photo: info.object("photo"), size: 80)
            subscribe(url, info, picture) { [weak self] paid in
                guard paid, let self else { return }
                Task { @MainActor in
                    if let chat = await self.request(TDObject("checkChatInviteLink", ["invite_link": url]))?.int("chat_id"), chat != 0 { self.openChat(chat) }
                }
            }
            return
        }
        if let destination = await info.bool("creates_join_request") ? requestJoin(url, info) : joinPreview(url, info) { openChat(destination) }
    }

    /// The picture of a name in the invite documents ("joinLinkPreview:group").
    public func picture(_ name: String) -> LoomCGImage? { avatars.image(pictures[name] ?? name) }

    /// invite.joinPreview.loom; the joined chat, once Join was pressed and the server agreed.
    @MainActor
    private func joinPreview(_ url: String, _ info: TDObject) async -> Int64? {
        let count = Int(info.int("member_count") ?? 0)
        let accent = info.int("accent_color_id") ?? 0
        pictures["joinLinkPreview:group"] = avatars.name(title: info.string("title") ?? "", accent: accent, photo: info.object("photo"), size: 70)
        let members = ChatSearch.ids(info["member_user_ids"]).filter { account.store.users[$0] != nil }
        for (index, id) in members.prefix(3).enumerated() { pictures["joinLinkPreview:member:\(index)"] = avatars.name(forUser: account.store.users[id], id: id, size: 50) }
        let remaining = max(0, count - min(3, members.count))
        pictures["joinLinkPreview:remaining:\(remaining)"] = "avatar:letters:50:5:+\(Numbers.short(remaining))"
        let preview = Value.record([
            "title": .string(info.string("title") ?? ""), "count": .int(count),
            "participants": .list(members.map { id in
                let user = account.store.users[id]
                return .record(["kind": .string("user"), "firstName": .string(user?.firstName ?? ""), "lastName": .string(user?.lastName ?? ""), "phone": .string(""), "anonymous": .bool(false)])
            }),
        ])
        let value = await modals.present("invite.joinPreview", libraries: ["inviteJoin"]) { libraries in
            libraries.implementSource("inviteJoin.preview") { _, _, update in update(preview); return {} }
            libraries.implementAction("inviteJoin.join") { [weak self] args, call in
                let event = args.first?.text ?? ""
                call.reply()
                Task { @MainActor in
                    guard let result = await self?.join(url) else { return }
                    call.send(event, [.string(result.status), .string(result.chat.map { "\($0)" } ?? "")])
                }
            }
            libraries.implementAction("inviteJoin.cancelJoin") { _, call in call.reply() }
            libraries.implementAction("inviteJoin.openDestination") { [weak self] _, call in self?.askGuard(); call.reply() }
            libraries.implementAction("inviteJoin.openChannelLimit") { [weak self] _, call in self?.channelLimit(); call.reply() }
        }
        return value.flatMap { Int64($0.text) }
    }

    /// invite.requestJoin.loom, for chats whose admins approve who joins. It closes when the request goes out.
    @MainActor
    private func requestJoin(_ url: String, _ info: TDObject) async -> Int64? {
        let title = info.string("title") ?? "", type = info.object("type")?.type
        pictures["inviteJoin:avatar"] = avatars.name(title: title, accent: info.int("accent_color_id") ?? 0, photo: info.object("photo"), size: 80)
        let about = info.string("description") ?? "", marks = info.object("verification_status")
        var asked = false
        _ = await modals.present("invite.requestJoin", state: [
            "name": .string(title), "about": about.isEmpty ? .null : .string(about), "participants": .int(Int(info.int("member_count") ?? 0)),
            "channel": .bool(type == "inviteLinkChatTypeChannel"), "broadcast": .bool(type == "inviteLinkChatTypeChannel"),
            "scam": .bool(marks?.bool("is_scam") == true), "fake": .bool(marks?.bool("is_fake") == true), "verified": .bool(marks?.bool("is_verified") == true),
        ], libraries: ["inviteJoin"]) { libraries in
            libraries.implementAction("inviteJoin.request") { _, call in asked = true; call.reply() }
            for name in ["join", "cancelJoin", "openDestination", "openChannelLimit"] { libraries.implementAction("inviteJoin.\(name)") { _, call in call.reply() } }
            libraries.implementSource("inviteJoin.preview") { _, _, update in update(.null); return {} }
        }
        // `ui.done` comes just before the request in the document's action.
        await Task.yield()
        guard asked else { return nil }
        let result = await join(url)
        switch result.status {
        case "joined": return result.chat
        case "requestSent": toast("RequestJoin.Sent", "Join request sent")
        case "webView": askGuard()
        case "tooMuchJoined": channelLimit()
        case "tooMuchUsers": modals.info(text: strings("Group.UsersTooMuchError", fallback: "Sorry, this group is full."))
        case "flood": modals.info(text: strings("JoinLink.FloodError", fallback: "Limit exceeded. Please try again later."))
        default: modals.info(text: strings("UnknownError", fallback: "An error occurred, please try again later."))
        }
        return nil
    }

    /// joinChatByInviteLink. Called from the two dialogs' buttons only.
    @MainActor
    private func join(_ url: String) async -> (status: String, chat: Int64?) {
        do {
            let result = try await account.client.request(TDObject("joinChatByInviteLink", ["invite_link": url]))
            switch result.type {
            case "chatJoinResultSuccess": return ("joined", result.int("chat_id"))
            case "chatJoinResultRequestSent": return ("requestSent", nil)
            case "chatJoinResultGuardBotApprovalRequired":
                guard openGuard != nil, let bot = result.int("bot_user_id"), let query = result.int("query_id") else { return ("generic", nil) }
                guarded = (bot, query)
                return ("webView", nil)
            default: return ("generic", nil)
            }
        } catch { return (Self.status(error), nil) }
    }

    private func askGuard() {
        guard let guarded else { return }
        self.guarded = nil
        openGuard?(guarded.bot, guarded.query)
    }

    /// The documents' name for a refused join.
    static func status(_ error: Error) -> String {
        guard let error = error as? TDError else { return "generic" }
        if error.message.contains("INVITE_REQUEST_SENT") { return "requestSent" }
        if error.message.contains("CHANNELS_TOO_MUCH") { return "tooMuchJoined" }
        if error.message.contains("USERS_TOO_MUCH") { return "tooMuchUsers" }
        return error.code == 429 || error.message.contains("FLOOD") ? "flood" : "generic"
    }

    // MARK: - Folders

    @MainActor
    private func folder(_ url: String) async {
        if await folderSharing?.join(url) != true { expired() }
    }

    // MARK: - Bots

    @MainActor
    private func startBot(_ username: String, _ parameter: String) async {
        guard let (chat, bot, name) = await self.bot(username) else { return }
        openChat(chat)
        if let prepareStart { prepareStart(chat, parameter); return }
        guard await modals.confirm(title: name, text: strings("AlkuGram.Link.StartBot", fallback: "Send the bot the command /start?"),
                                   ok: strings("Chat.Input.StartBot", fallback: "Start")) else { return }
        await sendStart(bot, chat, parameter)
    }

    @MainActor
    private func addBot(_ username: String, _ parameter: String) async {
        guard let (_, bot, name) = await self.bot(username) else { return }
        var pick = PeerPickerRequest(source: .chats, kinds: .groups)
        pick.canPost = true
        guard let group = await pickers.pickOne(pick) else { return }
        let title = account.store.chats[group]?.title ?? ""
        let text = strings("AlkuGram.Link.AddBot", fallback: "Add the bot to “%@”?").replacingFirst("%@", with: title)
        guard await modals.confirm(title: name, text: text) else { return }
        if await sendStart(bot, group, parameter) { openChat(group) }
    }

    @MainActor
    private func bot(_ username: String) async -> (chat: Int64, bot: Int64, name: String)? {
        guard let chat = await request(TDObject("searchPublicChat", ["username": username])), let id = chat.int("id"),
              let user = chat.object("type")?.int("user_id"), account.store.users[user]?.type == "userTypeBot" else {
            toast("InAppLinks.BotNotFound", "This bot could not be found.")
            return nil
        }
        return (id, user, chat.string("title") ?? username)
    }

    /// sendBotStartMessage: only after the user confirmed.
    @MainActor @discardableResult
    private func sendStart(_ bot: Int64, _ chat: Int64, _ parameter: String) async -> Bool {
        if await request(TDObject("sendBotStartMessage", ["bot_user_id": bot, "chat_id": chat, "parameter": parameter])) != nil { return true }
        toast("UnknownError", "An error occurred, please try again later.")
        return false
    }

    // MARK: - Proxy

    /// The Mac's ProxyAlert: where the proxy is, its status on request, and Connect.
    @MainActor
    private func addProxy(_ proxy: TDObject) async {
        var status = ""
        while true {
            let check = strings("Proxy.CheckStatus", fallback: "Check Status")
            let answer = await modals.alert(title: strings("ProxySettings.Title", fallback: "Proxy Settings"), text: proxyText(proxy, status: status), buttons: [
                .init("ok", strings("Proxy.ForceEnable.Connect", fallback: "Connect"), .accent), .init("check", check), .init("cancel", strings("Alert.Cancel", fallback: "Cancel")),
            ]).button
            switch answer {
            case "ok":
                if await request(TDObject("addProxy", ["proxy": proxy.fields, "enable": true, "comment": ""])) == nil { toast("UnknownError", "An error occurred, please try again later.") }
                onProxyAdded?()
                return
            case "check" where proxy.object("type")?.type == "proxyTypeWeb":
                // Its page would have to be opened for that (WebProxyCarriers).
                status = strings("ProxySettings.Web.NotTested", fallback: "not tested")
            case "check":
                let seconds = await request(TDObject("pingProxy", ["proxy": proxy.fields]))?["seconds"] as? Double
                status = seconds.map { strings("Proxy.Alert.Ping", fallback: "%@ ms ping").replacingFirst("%@", with: "\(Int($0 * 1000))") }
                    ?? strings("ProxySettings.Item.NeverConnected", fallback: "unavailable")
            default: return
            }
        }
    }

    func proxyText(_ proxy: TDObject, status: String) -> String {
        let type = proxy.object("type")
        var text = strings("Proxy.ForceEnable.Text", fallback: "You can change your proxy server later in Settings > Privacy and Security.")
        if type?.type == "proxyTypeMtproto" { text += "\n\n" + strings("Proxy.ForceEnable.MTPDesc", fallback: "This proxy may display a sponsored channel in your chat list.") }
        if type?.type == "proxyTypeWeb" { text += "\n\n" + strings("ProxySettings.Web.Warning.Text", fallback: "This proxy loads provider-controlled JavaScript. Enable only providers you trust.") }
        var rows = [(strings("Proxy.Server", fallback: "Server"), (proxy.string("server") ?? "") + (type?.string("path").map { $0.isEmpty ? "" : "/" + $0 } ?? "")), (strings("Proxy.Port", fallback: "Port"), "\(proxy.int("port") ?? 0)")]
        for (key, title) in [("username", "Username"), ("password", "Password")] {
            if let value = type?.string(key), !value.isEmpty { rows.append((strings("Proxy.\(title)", fallback: title), value)) }
        }
        if let secret = type?.string("secret"), !secret.isEmpty { rows.append((strings("ProxySettings.Secret", fallback: "Secret"), secret)) }
        if !status.isEmpty { rows.append((strings("Proxy.Status", fallback: "Status"), status)) }
        return text + "\n\n" + rows.map { "\($0): \($1)" }.joined(separator: "\n")
    }

    // MARK: - Small things

    @MainActor
    private func request(_ object: TDObject) async -> TDObject? { try? await account.client.request(object) }

    private var channelLimitText: String { strings("AlkuGram.Link.TooManyChats", fallback: "You are a member of too many groups and channels. Leave some to join new ones.") }
    private func channelLimit() { if let openTooMany { openTooMany(); return }; modals.info(text: channelLimitText) }
    private func toast(_ key: String, _ english: String) { modals.toast(strings(key, fallback: english)) }
    private func unsupported() { toast("AlkuGram.Link.Unsupported", "This kind of link is not supported yet.") }
    private func expired() { toast("Link.Expired", "Sorry, this link has expired.") }
    private func noUser() { toast("Alert.UserDoesntExists", "Sorry, this user doesn't seem to exist.") }
}
