import AlkuCore
import Foundation
import TDClient

/// Messages that cost something: to people and groups that charge for every message, and posts suggested to a channel for a
/// price. TDClient asks here before it sends (`toll`), so every way to send, from the composer to a plugin, comes to the
/// payment card first; what is sent then carries exactly the Stars the card named.
public final class PaidMessages {
    let desk: PaymentDesk
    var account: Account { desk.account }
    /// What was given up goes back where it was written.
    public var onGivenUp: (_ chat: Int64, _ requests: [TDObject]) -> Void = { _, _ in }

    struct Item {
        var request: TDObject
        var completion: ((TDObject) -> Void)?
        /// Messages in it.
        var count: Int64
    }
    private var waiting: [Int64: [Item]] = [:]
    private var serial = 0
    /// Not to be shown to anyone: TDLib's own code for that.
    static let givenUp = TDObject("error", ["code": 406, "message": "PAYMENT_CANCELLED"])

    public init(desk: PaymentDesk) { self.desk = desk }

    public func install() {
        account.client.toll = { [weak self] request, completion in self?.take(request, completion) ?? false }
    }

    /// How many messages a request sends; 0: it sends none.
    static func count(_ request: TDObject) -> Int64 {
        switch request.type {
        case "sendMessage", "sendInlineQueryResultMessage": return 1
        case "sendMessageAlbum": return Int64(request.objects("input_message_contents").count)
        case "forwardMessages", "resendMessages": return Int64(request.ints("message_ids").count)
        default: return 0
        }
    }

    /// Whether a chat may ask for Stars at all; the exact price is in its full info. Admins write to their groups for nothing.
    func mayCharge(_ chat: Int64) -> Bool {
        guard let type = account.store.chats[chat]?.raw.object("type") else { return false }
        if let user = type.int("user_id"), type.type == "chatTypePrivate" { return account.store.users[user]?.raw.int("paid_message_star_count") ?? 0 > 0 }
        guard let group = type.int("supergroup_id").flatMap({ account.store.supergroups[$0] }), group.int("paid_message_star_count") ?? 0 > 0 else { return false }
        return !["chatMemberStatusCreator", "chatMemberStatusAdministrator"].contains(group.object("status")?.type) && !group.bool("is_administered_direct_messages_group")
    }

    /// Stars for each message to a chat now.
    @MainActor
    public func price(_ chat: Int64) async throws -> Int64 {
        guard mayCharge(chat) else { return 0 }
        guard let info = await account.fullInfo(chat) else { throw TDError(code: 400, message: desk.text("NoPrice", "The price of messages here is not known now. Try again later.")) }
        return info.int("outgoing_paid_message_star_count") ?? 0
    }

    private func failures(_ request: TDObject) -> Int64 {
        guard request.type == "resendMessages", let chat = request.int("chat_id") else { return 0 }
        let ids = Set(request.ints("message_ids"))
        return account.history.messages(chat).filter { ids.contains($0.id) }.reduce(0) { $0 + ($1.failure?.stars ?? 0) }
    }

    func take(_ request: TDObject, _ completion: ((TDObject) -> Void)?) -> Bool {
        guard let chat = request.int("chat_id") else { return false }
        if request.type == "approveSuggestedPost" { approve(chat, request, completion); return true }
        let price = PaymentPrice(post: request.object("options")?.object("suggested_post_info")?.object("price"))
        // A channel's admin asks for a price; the one who writes to it pays.
        if let price, request.type == "addOffer" || account.topics.kind(chat) == .directMessages {
            if account.topics.kind(chat) == .directMessages { account.client.pay(request) { completion?($0) } } else { offer(chat, price, request, completion) }
            return true
        }
        let count = Self.count(request)
        guard count > 0, price != nil || mayCharge(chat) || failures(request) > 0 else { return false }
        if let price { offer(chat, price, request, completion); return true }
        // Text with its forwards, or a long text in parts, is one payment.
        waiting[chat, default: []].append(Item(request: request, completion: completion, count: count))
        if waiting[chat]?.count == 1 { DispatchQueue.main.async { [weak self] in self?.flush(chat) } }
        return true
    }

    private func flush(_ chat: Int64) {
        guard let items = waiting.removeValue(forKey: chat), !items.isEmpty else { return }
        Task { @MainActor [self] in
            let price: Int64
            do { price = try await self.price(chat) } catch {
                desk.modals.toast((error as? TDError)?.message ?? "")
                return giveUp(chat, items)
            }
            charge(chat, items, each: price)
        }
    }

    private func charge(_ chat: Int64, _ items: [Item], each: Int64) {
        // A failed message costs what its answer said; the others the chat's price.
        let costs = items.map { item in max(failures(item.request), each * item.count) }
        let total = costs.reduce(0, +), count = items.reduce(0) { $0 + $1.count }
        guard total > 0 else { return items.forEach { account.client.sendFree($0.request, completion: $0.completion) } }
        serial += 1
        let name = desk.stars.name(chat)
        var order = PaymentOrder(key: "messages:\(serial)", price: .stars(total), recipient: chat, title: desk.text("Message.Title", "Paid Messages"),
                                 text: count == 1 ? desk.text("Message.Text", "**%1$@** charges **%2$@** for each message. Do you want to send this message?")
                                     : desk.text("Messages.Text", "**%1$@** charges **%2$@** for each message. Do you want to send %3$@ messages?"),
                                 values: [name, PaymentPrice.stars(total / max(1, count)).words(desk.strings), "\(count)"], button: desk.text("Message.Button", "Send for %@"), done: "", request: { _ in items[0].request })
        order.isSingle = true
        order.perform = { [account] _, answer in
            // TDLib takes each into its queue at once; what becomes of a message shows at the message.
            var left = items.count, error: TDObject?, good: TDObject?
            for (item, cost) in zip(items, costs) {
                account.client.pay(Self.agreed(item.request, cost)) { result in
                    if result.type == "error" { error = result } else { good = result }
                    item.completion?(result)
                    left -= 1
                    if left == 0 { answer(good ?? error ?? result) }
                }
            }
        }
        desk.begin(order) { [weak self] outcome in if outcome == .cancelled { self?.giveUp(chat, items) } }
    }

    /// The request with the Stars the user agreed to, which are for all its messages together.
    static func agreed(_ request: TDObject, _ stars: Int64) -> TDObject {
        var request = request
        if request.type == "resendMessages" { request["paid_message_star_count"] = stars; return request }
        var options = request.object("options") ?? TDObject("messageSendOptions")
        options["paid_message_star_count"] = stars
        request["options"] = options.fields
        return request
    }

    private func giveUp(_ chat: Int64, _ items: [Item]) {
        for item in items { item.completion?(Self.givenUp) }
        onGivenUp(chat, items.map(\.request))
    }

    // MARK: - Suggested posts

    /// A post, or other terms for one, that the user pays for when the channel agrees.
    private func offer(_ chat: Int64, _ price: PaymentPrice, _ request: TDObject, _ completion: ((TDObject) -> Void)?) {
        Task { @MainActor [self] in
            let item = Item(request: request, completion: completion, count: 1)
            // Writing to the channel may cost Stars besides.
            let fee = request.type == "addOffer" ? 0 : (try? await self.price(chat)) ?? 0
            serial += 1
            let name = desk.stars.name(chat)
            var order = PaymentOrder(key: "offer:\(serial)", price: price, recipient: chat, title: desk.text("Offer.Title", "Suggested Post"),
                                     text: desk.text("Offer.Text", "Do you want to offer **%1$@** to **%2$@** for publishing your post? The amount is taken when the channel accepts."),
                                     values: [price.words(desk.strings), name], button: desk.text("Offer.Button", "Offer %@"), done: "", request: { _ in request })
            if fee > 0 { order.text += " " + PayText.fill(desk.text("Offer.Fee", "Sending the message itself costs %@ now."), [PaymentPrice.stars(fee).words(desk.strings)]) }
            order.extraStars = fee
            order.isSingle = true
            order.perform = { [account] _, answer in
                account.client.pay(fee > 0 ? Self.agreed(request, fee) : request) { completion?($0); answer($0) }
            }
            desk.begin(order) { [weak self] outcome in if outcome == .cancelled { self?.giveUp(chat, [item]) } }
        }
    }

    /// Agreeing to the channel's terms pays; a channel agreeing to its writer's does not.
    private func approve(_ chat: Int64, _ request: TDObject, _ completion: ((TDObject) -> Void)?) {
        let id = request.int("message_id") ?? 0
        guard let terms = account.history.messages(chat).first(where: { $0.id == id })?.suggestedPost?.terms else {
            completion?(TDObject("error", ["code": 404, "message": "Message not found"]))
            return
        }
        guard account.topics.kind(chat) != .directMessages, let price = PaymentPrice(post: TDObject(terms.td).object("price")) else {
            account.client.pay(request) { completion?($0) }
            return
        }
        var order = PaymentOrder(key: "post:\(chat):\(id)", price: price, recipient: chat, title: desk.text("Offer.Title", "Suggested Post"),
                                 text: desk.text("Approve.Text", "Do you want to pay **%1$@** to **%2$@** for publishing your post?"), values: [price.words(desk.strings), desk.stars.name(chat)],
                                 button: desk.text("Pay", "Pay %@"), done: "", request: { _ in request })
        order.onPaid = { [weak self] in completion?($0); self?.desk.changed() }
        desk.begin(order) { if $0 != .paid { completion?(Self.givenUp) } }
    }
}

extension PaymentPrice {
    /// TDLib's SuggestedPostPrice.
    init?(post: TDObject?) {
        switch post?.type {
        case "suggestedPostPriceStar": self = .stars(post?.int("star_count") ?? 0)
        case "suggestedPostPriceGram": self = .grams(post?.int("gram_cent_count") ?? 0)
        default: return nil
        }
    }
}
