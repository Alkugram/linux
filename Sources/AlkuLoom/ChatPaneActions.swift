import AlkuCore
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// The open chat's actions: the composer's reply bar, the header's buttons, the in-chat search and the info panel.
extension ChatPaneLibrary {
    func installActions(into libraries: LoomLibraries) {
        func source(_ name: String, _ keyPath: ReferenceWritableKeyPath<ChatPaneLibrary, [UUID: (Value) -> Void]>, _ value: @escaping (ChatPaneLibrary) -> Value) {
            libraries.implementSource("chatPane." + name) { [weak self] _, _, emit in
                guard let self else { return {} }
                let id = UUID()
                self[keyPath: keyPath][id] = emit
                emit(value(self))
                return { [weak self] in self?[keyPath: keyPath].removeValue(forKey: id) }
            }
        }
        source("reply", \.replyEmitters) { $0.replyRecord() }
        source("search", \.searchEmitters) { $0.searchRecord() }
        source("info", \.infoEmitters) { $0.infoRecord() }
        source("composer", \.composerEmitters) { $0.composerRecord() }
        libraries.implementAction("chatPane.composerAction") { [weak self] _, call in
            self?.composerAction()
            call.reply()
        }
        libraries.implementAction("chatPane.cancelReply") { [weak self] _, call in
            self?.dismissAccessory()
            call.reply()
        }
        libraries.implementAction("chatPane.button") { [weak self] args, call in
            self?.button(args.first?.asString ?? "")
            call.reply()
        }
        libraries.implementAction("chatPane.searchQuery") { [weak self] args, call in
            self?.setSearchQuery(args.first?.asString ?? "")
            call.reply()
        }
        libraries.implementAction("chatPane.searchClose") { [weak self] _, call in
            self?.closeSearch()
            call.reply()
        }
        libraries.implementAction("chatPane.searchPick") { [weak self] args, call in
            if let self, let id = args.first?.asDouble { self.pickFound(Int64(id)) }
            call.reply()
        }
        libraries.implementAction("chatPane.find") { [weak self] args, call in
            self?.find(args.first?.text ?? "", args.count > 1 ? args[1].text : "")
            call.reply()
        }
        libraries.implementAction("chatPane.closeInfo") { [weak self] _, call in
            self?.showInfo(false)
            call.reply()
        }
    }

    func resetForChat() {
        onReset?()
        replyTo = nil
        replyChat = nil
        replyQuote = nil
        place = nil
        scheduledIn = nil
        sendDefaults = SendOptions()
        editing = nil
        editMedia = nil
        link.reset()
        search = nil
        searchGeneration += 1
        searchField?("")
        fullInfo = nil
        extraInfo = nil
        publishReply()
        publishSearch()
        if infoShown { loadInfo() }
        publishInfo()
    }

    /// The header's buttons: call, search, more (⋯) and the title pill (the info panel).
    public func button(_ name: String) {
        // There is nobody behind a room's title.
        if room != nil, name != "more" { return }
        switch name {
        case "forum": onForumButton?()
        case "search" where place == .log && onLogSearch != nil: onLogSearch?()
        case "search": search == nil ? openSearch() : closeSearch()
        case "more": onMore?()
        case "call" where onCall != nil: onCall?()
        case "done": panels.onDone?()
        case "joinCall", "voice" where onJoinCall != nil: if let chatId { onJoinCall?(chatId) }
        case "pinned": panels.onPinned?("open")
        case "pinnedList": panels.onPinned?("icon")
        case "pinnedMenu": panels.onPinned?("menu")
        case "title": showInfo(!infoShown)
        case "story": if let chatId { onStory?(chatId) }
        default: NotHere.tell("chat header \(name)")
        }
    }

    /// The composer's height (alkugram.chat.input.loom): 12 above and below the field (40 points for one line), and the reply bar's
    /// 48 (ChatInputDocumentComposer.accessoryHeight: 10 + the accessory's 38) inside the field when replying.
    public var inputHeight: CGFloat {
        guard composerMode() == .send else { return 64 }
        return 24 + fieldHeight + (accessory == nil ? 0 : 48) + keyboardHeight
    }

    /// The document's field grew or shrank with its text.
    public func setFieldHeight(_ height: CGFloat) {
        let height = max(40, height.rounded(.up))
        guard height != fieldHeight else { return }
        fieldHeight = height
        onLayout?()
    }

    // MARK: - Reply

    /// Sets (or with nil clears) the message the composer replies to, with the quoted part and, for a message of
    /// another chat, that chat.
    /// `message`: the message itself, where the loaded history lacks it.
    public func setReply(_ id: Int64?, quote: SendOptions.Quote? = nil, from chat: Int64? = nil, message: HistoryMessage? = nil) {
        // Replying gives up an edit, as on the Mac.
        if id != nil, editing != nil { editing = nil; editMedia = nil; link.reset(); onEditDraft?(nil) }
        if let message { replyFallback = message }
        replyTo = id
        replyChat = id == nil || chat == writeChatId ? nil : chat
        replyQuote = id == nil ? nil : quote
        publishReply()
        // In a forum's "All Messages" only a reply can be written.
        publishComposer()
        onLayout?()
    }

    /// The reply bar's message.
    public var reply: SendOptions.Reply? { replyTo.map { .message($0, chat: replyChat, quote: replyQuote) } }

    /// What the composer's next message is sent with: `sendDefaults`, the reply bar's message and how its link is shown.
    public var sendOptions: SendOptions {
        var options = placed(sendDefaults)
        options.chat = writeChatId
        if let replyTo {
            options.reply = .message(replyTo, chat: replyChat, quote: replyQuote)
            // With a whole forum (or everyone writing to a channel) shown, an answer goes where its message is.
            if options.topic == nil, replyChat == nil, let chatId = writeChatId, account.topics.kind(chatId) == .forum || account.topics.kind(chatId) == .directMessages {
                options.topic = account.history.messages(chatId).first { $0.id == replyTo }?.topic
            }
        }
        if let chosen = link.chosen { options.linkPreview = chosen }
        return options
    }

    /// `sendOptions`, ending the reply: every send from the composer (text, a sticker, files, …) calls this once.
    public func takeSendOptions() -> SendOptions {
        let options = sendOptions
        if replyTo != nil { setReply(nil) }
        // One message suggests one post.
        if options.suggestedPost != nil { setSuggestedPost(nil) }
        return options
    }

    /// The composer's next message suggests a post on these terms; the bar over the field says so.
    public func setSuggestedPost(_ terms: SuggestedPostTerms?) {
        sendDefaults.suggestedPost = terms
        publishReply()
        onLayout?()
    }

    /// "250 Stars 📅 24 Dec 12:00" (suggestPostPanel's text).
    public func termsText(_ terms: SuggestedPostTerms) -> String {
        let date = terms.date == 0 ? strings("SuggestPostPanel.Text.Anytime", fallback: "Anytime") : suggestedDate(terms.date)
        let price = ServiceText.price(terms.price.map { TDObject($0) })
        return terms.isFree ? strings("SuggestPostPanel.Text.FreeAndDate", fallback: "Free 📅 %1$@").replacingFirst("%1$@", with: date)
            : strings("SuggestPostPanel.Text.PriceAndDate", fallback: "%1$@ 📅 %2$@").replacingFirst("%1$@", with: price).replacingFirst("%2$@", with: date)
    }

    public func suggestedDate(_ seconds: Int) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: strings.language)
        format.setLocalizedDateFormatFromTemplate("MMMdjmm")
        return format.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    func publishReply() {
        let value = replyRecord()
        for emit in replyEmitters.values { emit(value) }
    }

    /// The name shown for a message's sender.
    func senderName(_ message: HistoryMessage) -> String {
        if message.isOutgoing, message.channelPost != true, let me = account.store.myId, let user = account.store.users[me] { return user.name }
        if let user = message.senderUserId.flatMap({ account.store.users[$0] }) { return user.name }
        if let chat = message.senderChatId.flatMap({ account.store.chats[$0] }) { return chat.title }
        return chatId.flatMap { account.store.chats[$0]?.title } ?? ""
    }

    /// What the bar over the field shows (ChatInputAccessoryLoom): a link's preview before an edit before a reply.
    public enum Accessory { case link, edit, reply, suggestion }
    public var accessory: Accessory? { link.preview != nil ? .link : editing != nil ? .edit : replyTo != nil ? .reply : sendDefaults.suggestedPost != nil ? .suggestion : nil }

    /// The bar's ✕.
    public func dismissAccessory() {
        switch accessory {
        case .link?: link.remove()
        case .edit?: setEdit(nil)
        case .reply?: setReply(nil)
        case .suggestion?: setSuggestedPost(nil)
        case nil: break
        }
    }

    func accessoryChanged() {
        publishReply()
        onLayout?()
    }

    /// The message the reply bar shows, where it is known.
    public var repliedMessage: HistoryMessage? {
        guard let replyTo, let chat = replyChat ?? writeChatId else { return nil }
        return account.history.messages(chat).first { $0.id == replyTo } ?? replyFallback.flatMap { $0.id == replyTo && $0.chatId == chat ? $0 : nil }
    }

    func replyRecord() -> Value {
        if link.preview != nil {
            return .record(["on": .bool(true), "id": .num(0), "name": .string(link.title), "text": .string(link.text.replacingOccurrences(of: "\n", with: " ")), "edit": .bool(editing != nil)])
        }
        if let edit = editRecord() { return edit }
        guard let replyTo, let message = repliedMessage else {
            if let terms = sendDefaults.suggestedPost {
                return .record(["on": .bool(true), "id": .num(-1), "name": .string(strings("SuggestPostPanel.Title.New", fallback: "Suggest a Post Below")),
                                "text": .string(termsText(terms)), "edit": .bool(false)])
            }
            return .record(["on": .bool(false), "id": .num(0), "name": .string(""), "text": .string(""), "edit": .bool(false)])
        }
        let text = replyQuote.map(\.text) ?? (message.text.isEmpty ? message.contentType.replacingOccurrences(of: "message", with: "") : message.text)
        return .record([
            "on": .bool(true), "id": .num(Double(replyTo)),
            "name": .string((replyQuote == nil ? strings("Chat.ReplyMessagePanelTitle", fallback: "Reply to %@") : strings("Chat.ReplyQuotePanelTitle", fallback: "Reply to quote by %@")).replacingFirst("%@", with: senderName(message))),
            "text": .string(text.replacingOccurrences(of: "\n", with: " ")), "edit": .bool(false),
        ])
    }

    // MARK: - Info panel

    public func showInfo(_ shown: Bool) {
        guard shown != infoShown else { return }
        infoShown = shown
        if shown { loadInfo() }
        publishInfo()
        onLayout?()
    }

    /// Asks TDLib for the chat's full info (read-only gets), then draws the panel again.
    func loadInfo() {
        guard let chatId else { return }
        guard loadsFromServer else {
            (fullInfo, extraInfo) = Demo.info(chatId)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let full = await self.account.fullInfo(chatId)
            var extra: TDObject?
            if let type = self.account.store.chats[chatId]?.raw.object("type"), type.type == "chatTypeSupergroup" {
                extra = try? await self.account.client.request(TDObject("getSupergroup", ["supergroup_id": type.int("supergroup_id") ?? 0]))
            }
            guard self.chatId == chatId else { return }
            self.fullInfo = full
            self.extraInfo = extra
            self.publishInfo()
        }
    }

    func publishInfo() {
        let value = infoRecord()
        for emit in infoEmitters.values { emit(value) }
    }

    /// The panel's rows as Telegram for macOS's peer info words them: mobile, username, bio (or a group's info and
    /// link).
    func infoRecord() -> Value {
        guard infoShown, let chatId, let chat = account.store.chats[chatId] else {
            return .record(["open": .bool(false), "title": .string(""), "status": .string(""), "avatar": .string(""), "online": .bool(false), "rows": .list([])])
        }
        let isSelf = chatId == account.store.myId
        let (status, online) = isSelf ? ("", false) : self.status(chat)
        var rows: [(String, String, Bool)] = []
        let type = chat.raw.object("type")
        func username(_ raw: TDObject?) -> String? {
            raw?.object("usernames")?.fields["active_usernames"].flatMap { ($0 as? [String])?.first }
        }
        switch type?.type {
        case "chatTypePrivate", "chatTypeSecret":
            let user = account.store.users[type?.int("user_id") ?? chat.userId ?? 0]
            if let phone = user?.raw.string("phone_number") ?? extraInfo?.string("phone_number"), !phone.isEmpty {
                rows.append((strings("ContactInfo.PhoneLabelMobile", fallback: "mobile"), PhoneNumbers.formatted(phone), false))
            }
            if let name = username(user?.raw) ?? user?.username ?? username(extraInfo), !name.isEmpty {
                rows.append((strings("PeerInfo.username", fallback: "username"), "@" + name, true))
            }
            if let bio = fullInfo?.object("bio")?.string("text"), !bio.isEmpty {
                rows.append((strings("PeerInfo.bio", fallback: "bio"), bio, false))
            }
        default:
            if let about = fullInfo?.string("description"), !about.isEmpty {
                rows.append((strings("PeerInfo.info", fallback: "info"), about, false))
            }
            if let name = username(extraInfo), !name.isEmpty {
                rows.append((strings("PeerInfo.sharelink", fallback: "share link"), "t.me/" + name, true))
            }
        }
        return .record([
            "open": .bool(true),
            "title": .string(isSelf ? strings("Peer.SavedMessages") : chat.title),
            "status": .string(status), "online": .bool(online),
            "avatar": .string(avatars.name(for: chat, size: 80)),
            "rows": .list(rows.enumerated().map { index, row in
                .record(["id": .num(Double(index)), "label": .string(row.0), "value": .string(row.1), "link": .bool(row.2)])
            }),
        ])
    }
}
