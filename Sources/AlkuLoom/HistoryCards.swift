import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient

/// What the cards in the history open: giveaways' conditions, contact cards, places on the map, media that destroys
/// itself and paid media (ChatCardActions on the Mac).
public final class HistoryCards {
    let account: Account
    unowned let history: ChatHistoryLibrary
    let strings: Strings
    let modals: ModalHost
    let viewer: MediaViewer
    /// Buys paid media (Payments+Host.swift).
    public var onUnlock: ((HistoryMessage) -> Void)?
    public var onOpenURL: ((String) -> Void)?
    public var onOpenStory: ((Int64, Int) -> Void)?
    public var onCopy: ((String) -> Void)?
    /// A service message about a chat's video chat was clicked.
    public var onVideoChat: ((_ chat: Int64) -> Void)?
    /// Calls the person of a private chat back, as the card's call was: with video or without.
    public var onCallBack: ((_ user: Int64, _ video: Bool) -> Void)?
    /// What to say about calls that cannot be made here: groups' and video chats.
    public var onCall: ((_ what: String) -> Void)?
    /// An invitation to a conference call that has not ended.
    public var onConference: ((_ message: TDObject) -> Void)?

    public init(account: Account, history: ChatHistoryLibrary, strings: Strings, modals: ModalHost, viewer: MediaViewer) {
        self.account = account
        self.history = history
        self.strings = strings
        self.modals = modals
        self.viewer = viewer
    }

    func message(_ parts: [String]) -> HistoryMessage? {
        guard parts.count > 2, let chat = Int64(parts[1]), let id = Int64(parts[2]) else { return nil }
        return account.history.messages(chat).first { $0.id == id }
    }

    /// A click on a card's target; false when the target is not a card's.
    public func tap(_ target: String) -> Bool {
        let parts = target.split(separator: ":").map(String.init)
        switch parts.first {
        case "call":
            if let message = message(parts), message.contentType == "messageGroupCall", let onConference {
                if message.content?.int("duration") ?? 0 == 0 { onConference(TDObject(["chat_id": message.chatId, "id": message.id, "content": message.content?.fields ?? [:]])) }
                return true
            }
            if let message = message(parts), account.store.users[message.chatId] != nil, let onCallBack {
                onCallBack(message.chatId, message.content?.bool("is_video") == true)
            } else {
                onCall?(strings("PeerInfo.Action.Call", fallback: "Call"))
            }
        case "videochat":
            if parts.count > 1, let chat = Int64(parts[1]), let onVideoChat { onVideoChat(chat); return true }
            let channel = parts.count > 1 && ServiceText.context.store?.chats[Int64(parts[1]) ?? 0]?.raw.object("type")?.bool("is_channel") == true
            onCall?(channel ? strings("PeerInfo.Action.LiveStream", fallback: "Live Stream") : strings("PeerInfo.Action.VoiceChat", fallback: "Video Chat"))
        case "story": if parts.count == 3, let chat = Int64(parts[1]), let id = Int(parts[2]) { onOpenStory?(chat, id) }
        case "map": if parts.count == 3 { onOpenURL?("https://maps.google.com/maps?q=\(parts[1]),\(parts[2])") }
        case "giveaway": if let message = message(parts) { openGiveaway(message) }
        case "vcard": if let message = message(parts) { openContact(message) }
        case "secret": if let message = message(parts) { openSecret(message) }
        case "unlock":
            if let message = message(parts) { onUnlock?(message) }
        case "media" where parts.count == 4:
            guard let message = message(parts), let place = Int(parts[3]) else { return false }
            viewer.openAlone(message.paidMedia, at: place, message: message.id)
        default: return false
        }
        return true
    }

    // MARK: - Media that destroys itself

    /// Shows it alone and tells Telegram that it was opened (openMessageContent, which TDClient refuses in shots): its
    /// timer starts, or it is gone after this once.
    private func openSecret(_ message: HistoryMessage) {
        guard message.deletedAt == nil else { return }
        if message.isOutgoing {
            modals.toast(strings("AlkuGram.SecretMedia.Own", fallback: "Only the person you sent it to can open it."))
            return
        }
        viewer.openAlone([message], message: message.id)
        account.client.send(TDObject("openMessageContent", ["chat_id": message.chatId, "message_id": message.id]))
    }

    // MARK: - Contacts

    /// The Mac's contact card window (chat.vcard.loom).
    private func openContact(_ message: HistoryMessage) {
        guard let contact = message.content?.object("contact") else { return }
        let card = VCard(contact.string("vcard") ?? "")
        var fields = card.fields
        if !fields.contains(where: { $0.kind == "phone" }), let phone = contact.string("phone_number"), !phone.isEmpty {
            fields.insert(VCard.Field(kind: "phone", label: "_$!<Mobile>!$_", value: ChatHistoryLibrary.formatPhone(phone.filter(\.isNumber))), at: 0)
        }
        let name: Value = .record(["firstName": .string(contact.string("first_name") ?? ""), "lastName": .string(contact.string("last_name") ?? "")])
        let birthday = card.birthday.flatMap { Calendar.current.date(from: $0) }.map { date -> String in
            let formatter = DateFormatter()
            formatter.locale = TimeFormat.locale
            formatter.setLocalizedDateFormatFromTemplate(card.birthday?.year == nil ? "dMMMM" : "dMMMMy")
            return formatter.string(from: date)
        }
        let value: Value = .record([
            "fields": .list(fields.enumerated().map { index, field in
                .record(["id": .string("\(index)"), "kind": .string(field.kind), "label": field.label.map(Value.string) ?? .null, "value": .string(field.value)])
            }),
            "organization": .string(card.organization), "jobTitle": .string(card.jobTitle), "birthday": birthday.map(Value.string) ?? .null,
        ])
        let title = [contact.string("first_name"), contact.string("last_name")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        modals.open("chat.vcard", title: title, state: ["contactName": name], libraries: ["vcard"]) { [weak self] libraries in
            libraries.implementSource("vcard.details") { _, _, emit in emit(value); return {} }
            libraries.implement("vcard.displayText") { args in .string((args.first?.asString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) }
            libraries.implementAction("vcard.setTitle") { _, call in call.reply() } // set above
            libraries.implementAction("vcard.copy") { args, call in
                if let text = args.first?.asString { self?.onCopy?(text) }
                call.reply()
            }
        } done: { _ in }
    }

    // MARK: - Giveaways

    /// "About This Giveaway" (ChatGiveawayActions.learnMore): getGiveawayInfo, a read, in the Mac's words.
    private func openGiveaway(_ message: HistoryMessage) {
        guard let content = message.content else { return }
        account.client.send(TDObject("getGiveawayInfo", ["chat_id": message.chatId, "message_id": message.id])) { [weak self] info in
            guard let self else { return }
            guard info.type != "error", let text = self.giveawayText(content, info) else { return }
            let completed = info.type == "giveawayInfoCompleted"
            Task { @MainActor in
                _ = await self.modals.alert(title: completed ? self.strings("Chat.Giveaway.Info.EndedTitle", fallback: "Giveaway Ended") : self.strings("Chat.Giveaway.Info.Title", fallback: "About This Giveaway"),
                                            text: text, buttons: [ModalHost.Button("ok", self.strings("Alert.OK", fallback: "OK"))])
            }
        }
    }

    func giveawayText(_ content: TDObject, _ info: TDObject) -> String? {
        guard let parameters = content.object("parameters") else { return nil }
        let l = strings, count = Int(content.int("winner_count") ?? 0)
        func fill(_ key: String, _ english: String, _ values: String...) -> String {
            ServiceText.fill(l(key, fallback: english), values.map { ServiceText.Piece($0) }).map(\.text).joined().replacingOccurrences(of: "**", with: "")
        }
        func plural(_ key: String, _ count: Int) -> String { l.plural(key, count).replacingOccurrences(of: "**", with: "") }
        func date(_ time: Int64?) -> String { ServiceText.date(time ?? 0) }
        let channel = ServiceText.context.name(parameters.int("boosted_chat_id"))
        let more = parameters.ints("additional_chat_ids").count, others = plural("Chat.Giveaway.Info.OtherChannels", more)
        let completed = info.type == "giveawayInfoCompleted"
        let prize = content.object("prize"), when = completed ? "Ended" : "Ongoing"
        let start = date(info.int("creation_date")), end = date(completed ? info.int("actual_winners_selection_date") : parameters.int("winners_selection_date"))

        var text: String
        if prize?.type == "giveawayPrizeStars" {
            text = fill("Chat.Giveaway.Info.\(when)Intro.Stars", "The giveaway is sponsored by the admins of %1$@, who acquired %2$@ for its followers.", channel, plural("Chat.Giveaway.Message.Stars", Int(prize?.int("star_count") ?? 0)))
        } else {
            text = fill("Chat.Giveaway.Info.\(when)Intro", "The giveaway is sponsored by the admins of %1$@, who acquired %2$@ for %3$@ for its followers.", channel,
                        plural("Chat.Giveaway.Info.Subscriptions", count), plural("Chat.Giveaway.Info.Months", Int(prize?.int("month_count") ?? 0)))
        }
        if let description = parameters.string("prize_description"), !description.isEmpty {
            text += "\n\n" + fill("Giveaway.AdditionalPrize", "%1$@ also included %2$@ in the prizes.", channel, "\(count) \(description)")
        }
        text += "\n\n"
        let many = more > 0 ? "Many" : ""
        if parameters.bool("only_new_members") {
            let users = plural("Chat.Giveaway.Info.RandomUsers", count)
            text += more > 0 && !completed ? fill("Chat.Giveaway.Info.OngoingNewMany", "On %1$@, Telegram will automatically select %2$@ that joined %3$@ and %4$@ after %5$@.", end, users, channel, others, start)
                : fill("Chat.Giveaway.Info.\(when)New\(many)", "On %1$@, Telegram will automatically select %2$@ that joined %3$@ after %4$@.", end, users, channel, start)
        } else {
            text += fill("Chat.Giveaway.Info.\(when)\(many)", "On %1$@, Telegram will automatically select %2$@ of %3$@.", end, plural("Chat.Giveaway.Info.RandomSubscribers", count), channel, others)
        }
        if completed {
            let used = Int(info.int("activation_count") ?? 0)
            if used > 0 { text += " " + plural("Chat.Giveaway.Info.ActivatedLinks", used) }
            if info.bool("was_refunded") { text += "\n\n" + l("Chat.Giveaway.Info.Refunded", fallback: "The channel canceled the prizes by refunding the payment for them.") }
            else if info.bool("is_winner") { text += "\n\n" + fill("Chat.Giveaway.Info.Won", "You won a prize in this giveaway. %@", "🏆") }
            else { text += "\n\n" + l("Chat.Giveaway.Info.DidntWin", fallback: "You didn't win a prize in this giveaway.") }
            return text
        }
        let status = info.object("status")
        switch status?.type {
        case _ where info.bool("is_ended"): text += "\n\n" + l("Chat.Giveaway.Info.AlmostOver", fallback: "The giveaway is almost over.")
        case "giveawayParticipantStatusEligible":
            text += "\n\n" + (more > 0 ? fill("Chat.Giveaway.Info.NotQualifiedMany", "To take part in this giveaway please join the channel %1$@ (and %2$@) before %3$@.", channel, others, end)
                : fill("Chat.Giveaway.Info.NotQualified", "To take part in this giveaway please join the channel %1$@ before %2$@.", channel, end))
        case "giveawayParticipantStatusParticipating":
            text += "\n\n" + fill("Chat.Giveaway.Info.Participating\(many)", "You are participating in this giveaway because you joined the channel %1$@.", channel, others)
        case "giveawayParticipantStatusAlreadyWasMember":
            text += "\n\n" + fill("Chat.Giveaway.Info.NotAllowedJoinedEarly", "You are not eligible to participate in this giveaway because you joined this channel on %@, which is before the contest started.", date(status?.int("joined_chat_date")))
        case "giveawayParticipantStatusAdministrator":
            text += "\n\n" + fill("Chat.Giveaway.Info.NotAllowedAdmin", "You are not eligible to participate in this giveaway because you are an admin of participating channel (%@).", ServiceText.context.name(status?.int("chat_id")))
        case "giveawayParticipantStatusDisallowedCountry":
            text += "\n\n" + l("Chat.Giveaway.Info.NotAllowedCountry", fallback: "You are not eligible to participate in this giveaway because your country is not included in the terms of the giveaway.")
        default: break
        }
        return text
    }
}
