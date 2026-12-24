import AlkuCore
import Foundation
import TDClient

/// Demo mode's shop: invented invoices, a balance that goes down, and the answers a payment may get. No money anywhere.
public final class DemoPayments {
    public enum Answer: String { case paid, refused, changed, none, verify }
    /// What the next payments are answered with (`--pay-answer`).
    public var answer = Answer.paid
    /// Stars left.
    public var stars: Int64 = 1284
    let demo: DemoServer
    weak var account: Account?
    let gifts = Gifts()
    private var forms = 100
    private var deals: [[String: Any]] = []
    /// The price went up once.
    private var raised: Set<String> = []

    public init(_ demo: DemoServer, account: Account) {
        self.demo = demo
        self.account = account
        let server = demo.server
        let history = server.answer("getStarTransactions")
        server.on("getStarTransactions") { [weak self] request in
            guard let self, var answer = history?(request) else { return TDObject("error", ["code": 404, "message": "Not Found"]) }
            answer["star_amount"] = self.amount(self.stars)
            if request.string("offset") == "" { answer["transactions"] = self.deals + answer.objects("transactions").map(\.fields) }
            return answer
        }
        server.on("getPaymentForm") { [weak self] in self?.form($0.object("input_invoice") ?? TDObject("")) ?? TDObject("ok") }
        installReactions()
        installGifts()
        installMoney()
        server.on("sendPaymentForm") { [weak self] in self?.pay($0) ?? TDObject("ok") }
    }

    /// The answer to anything that costs `price`: nil when it is paid, and the balance is less by then.
    func refusal(_ price: Int64, key: String, type: String) -> TDObject? {
        switch answer {
        case .paid, .verify: break
        case .refused: return TDObject("error", ["code": 400, "message": "BOT_PRECHECKOUT_FAILED"])
        case .changed where raised.insert(key).inserted: return TDObject("error", ["code": 400, "message": "FORM_EXPIRED"])
        case .changed: break
        case .none:
            // Not this one any more: it is answered nothing by the time it is asked again.
            return nil
        }
        guard price <= stars else { return TDObject("error", ["code": 400, "message": "BALANCE_TOO_LOW"]) }
        stars -= price
        demo.server.push(TDObject("updateOwnedStarCount", ["star_amount": amount(stars)]))
        return nil
    }

    func amount(_ count: Int64) -> [String: Any] { ["@type": "starAmount", "star_count": count, "nanostar_count": 0] }

    func bought(_ price: Int64, _ type: [String: Any]) {
        deals.insert(["@type": "starTransaction", "id": "stxPAID\(deals.count)", "star_amount": amount(-price), "is_refund": false, "date": Int(Date().timeIntervalSince1970), "type": type], at: 0)
    }

    static func product(_ title: String, _ text: String) -> [String: Any] {
        ["@type": "productInfo", "title": title, "description": ["@type": "formattedText", "text": text, "entities": [Any]()] as [String: Any]]
    }

    private func message(_ input: TDObject) -> TDObject? {
        guard let chat = input.int("chat_id"), let id = input.int("message_id") else { return nil }
        return account?.history.messages(chat).first { $0.id == id }?.content
    }

    private func form(_ input: TDObject) -> TDObject {
        forms += 1
        let extra: Int64 = raised.contains(input.json()) ? 10 : 0
        func form(_ type: [String: Any], _ product: [String: Any], seller: Int64 = 2006) -> TDObject {
            TDObject("paymentForm", ["id": "\(forms)", "type": type, "seller_bot_user_id": seller, "product_info": product])
        }
        if input.type == "inputInvoiceMessage", let content = message(input), content.type == "messagePaidMedia" {
            return form(["@type": "paymentFormTypeStars", "star_count": (content.int("star_count") ?? 0) + extra], Self.product("", ""), seller: 0)
        }
        if let money = moneyForm(input, extra: extra == 0 ? 0 : 200) { return form(money.type, Self.product(money.title, money.text), seller: money.seller) }
        switch input.string("name") {
        case "workshop": return form(["@type": "paymentFormTypeStars", "star_count": 35 + extra], Self.product("Sticker workshop", "One lesson, 40 minutes."))
        case "loompro":
            return form(["@type": "paymentFormTypeStarSubscription", "pricing": ["@type": "starSubscriptionPricing", "period": 2_592_000, "star_count": 150 + extra] as [String: Any]], Self.product("Loom Pro", "Every theme and the early builds."))
        case "loom": return form(["@type": "paymentFormTypeStars", "star_count": 90_000], Self.product("A real loom", "Oak, with 8 shafts."))
        default: return TDObject("error", ["code": 400, "message": "SLUG_INVALID"])
        }
    }

    private func pay(_ request: TDObject) -> TDObject {
        guard let input = request.object("input_invoice") else { return TDObject("error", ["code": 400, "message": "INVOICE_INVALID"]) }
        if let money = moneyForm(input, extra: 0) { return payMoney(request, input, money) }
        var price: Int64 = 0
        if input.type == "inputInvoiceTelegram" { price = 100 } else {
            let type = form(input).object("type")
            price = type?.int("star_count") ?? type?.object("pricing")?.int("star_count") ?? 0
        }
        if let refusal = refusal(price, key: input.json(), type: request.type) { return refusal }
        if let chat = input.int("chat_id"), let id = input.int("message_id"), var content = message(input), content.type == "messagePaidMedia" {
            let file: [String: Any] = ["@type": "file", "id": 991_000, "size": 300_000, "expected_size": 300_000, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"] as [String: Any], "remote": ["@type": "remoteFile"] as [String: Any]]
            let cover: [String: Any] = ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": 1280, "height": 900, "photo": file] as [String: Any]]]
            content["media"] = content.objects("media").map { _ in ["@type": "paidMediaPhoto", "photo": cover] as [String: Any] }
            demo.server.push(TDObject("updateMessageContent", ["chat_id": chat, "message_id": id, "new_content": content.fields]))
            bought(price, ["@type": "starTransactionTypeChannelPaidMediaPurchase", "chat_id": chat, "message_id": id, "media": [Any]()])
        } else {
            bought(price, ["@type": "starTransactionTypeBotInvoicePurchase", "user_id": 2006, "product_info": Self.product("Sticker workshop", "One lesson, 40 minutes.")])
        }
        return TDObject("paymentResult", ["success": true, "verification_url": ""])
    }

    /// The person asks for Stars for every message.
    public func charge(_ chat: Int64, _ count: Int64) {
        guard let account, let user = account.store.chats[chat]?.userId.flatMap({ account.store.users[$0] }) else { return }
        demo.server.push(TDObject("updateUser", ["user": user.raw.fields.merging(["paid_message_star_count": count]) { $1 }]))
        let before = demo.server.answer("getUserFullInfo")
        demo.server.on("getUserFullInfo") { request in
            var info = before?(request) ?? TDObject("userFullInfo")
            if request.int("user_id") == user.id, info.type == "userFullInfo" { info["outgoing_paid_message_star_count"] = count }
            return info
        }
    }

    /// Stars on posts: who gave how many.
    private var reactors: [Int64: [(who: Int64, count: Int64, hidden: Bool)]] = [:]
    private var pending: (count: Int64, hidden: Bool)?

    private func installReactions() {
        let server = demo.server, before = server.answer("getMessage")
        server.on("getMessage") { [weak self] request in
            var message = before?(request) ?? TDObject("message", ["id": request.int("message_id") ?? 0, "chat_id": request.int("chat_id") ?? 0])
            if let id = request.int("message_id"), let info = self?.interaction(id) { message = TDObject(message.fields.merging(["interaction_info": info]) { $1 }) }
            return message
        }
        server.on("getChatAvailablePaidMessageReactionSenders") { _ in TDObject("messageSenders", ["total_count": 2, "senders": [["@type": "messageSenderUser", "user_id": 1] as [String: Any], ["@type": "messageSenderChat", "chat_id": 4001] as [String: Any]]]) }
        server.on("addPendingPaidMessageReaction") { [weak self] request in
            self?.pending = (request.int("star_count") ?? 0, request.object("type")?.type == "paidReactionTypeAnonymous")
            return TDObject("ok")
        }
        server.on("commitPendingPaidMessageReactions") { [weak self] request in
            guard let self, let pending = self.pending, let id = request.int("message_id"), let chat = request.int("chat_id") else { return TDObject("ok") }
            self.pending = nil
            if let refusal = self.refusal(pending.count, key: "reaction\(id)", type: request.type) { return refusal }
            let me = self.account?.store.myId ?? 0
            var list = self.reactors[id] ?? []
            if let i = list.firstIndex(where: { $0.who == me }) { list[i] = (me, list[i].count + pending.count, pending.hidden) } else { list.append((me, pending.count, pending.hidden)) }
            self.reactors[id] = list
            self.show(id, in: chat)
            self.bought(pending.count, ["@type": "starTransactionTypeChannelPaidReactionSend", "chat_id": chat, "message_id": id])
            return TDObject("ok")
        }
    }

    private func interaction(_ id: Int64) -> [String: Any]? {
        guard let list = reactors[id] else { return nil }
        let me = account?.store.myId ?? 0
        let paid: [String: Any] = ["@type": "messageReaction", "type": ["@type": "reactionTypePaid"] as [String: Any], "total_count": list.reduce(0) { $0 + $1.count }, "is_chosen": list.contains { $0.who == me }, "recent_sender_ids": [Any]()]
        return ["@type": "messageInteractionInfo", "view_count": 5120, "reactions": ["@type": "messageReactions", "reactions": [paid], "paid_reactors": list.map {
            ["@type": "paidReactor", "sender_id": ["@type": "messageSenderUser", "user_id": $0.who] as [String: Any], "star_count": $0.count, "is_top": true, "is_me": $0.who == me, "is_anonymous": $0.hidden] as [String: Any]
        }] as [String: Any]]
    }

    private func show(_ id: Int64, in chat: Int64) {
        guard let info = interaction(id) else { return }
        demo.server.push(TDObject("updateMessageInteractionInfo", ["chat_id": chat, "message_id": id, "interaction_info": info]))
    }

    /// The post has Stars from two readers.
    public func star(_ message: HistoryMessage) {
        reactors[message.id] = [(2001, 250, false), (2002, 60, true)]
        show(message.id, in: message.chatId)
    }

    /// `hold` for everything that pays: no answer ever comes (`--pay-answer none`).
    public func silence() {
        answer = .none
        for type in TDSpending.requests { demo.server.hold(type) }
    }
}
