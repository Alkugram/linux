import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Invoices: a bot's in a message, by a link or from a mini app, paid media, and subscriptions. The form comes from Telegram
/// (getPaymentForm) when the button is clicked; what it costs in Stars goes to the payment card, money to the checkout.
public final class Invoices {
    /// How it ended, in the mini apps' words.
    public enum Status: String { case paid, cancelled, failed, pending }

    let desk: PaymentDesk
    var account: Account { desk.account }
    var strings: Strings { desk.strings }
    /// The checkout of an invoice in money (Checkout.swift).
    public var openCheckout: ((_ form: TDObject, _ input: [String: Any], _ done: @escaping (Status) -> Void) -> Void)?
    /// A receipt of what was paid.
    public var openReceipt: ((_ chat: Int64, _ message: Int64) -> Void)?
    /// A window for a page of a payment provider; throws without WebKitGTK.
    public var makePage: ((_ title: String) throws -> PaymentPage)?
    /// The main window comes to the front again.
    public var showMain: () -> Void = {}
    private var loading: Set<String> = []

    public init(desk: PaymentDesk) { self.desk = desk }

    /// Pay under a bot's invoice, or paid media's cover; an invoice that was paid shows its receipt.
    public func open(_ message: HistoryMessage) {
        guard message.deletedAt == nil, message.delivery == .sent else { return }
        if message.contentType == "messagePaymentSuccessful" { openReceipt?(message.chatId, message.id); return }
        if let receipt = message.content?.int("receipt_message_id"), receipt != 0 { openReceipt?(message.chatId, receipt); return }
        open(["@type": "inputInvoiceMessage", "chat_id": message.chatId, "message_id": message.id], message: message)
    }

    /// t.me/$name.
    public func open(name: String, done: @escaping (Status) -> Void = { _ in }) {
        open(["@type": "inputInvoiceName", "name": name], message: nil, done: done)
    }

    static func key(_ input: [String: Any]) -> String { "invoice:" + TDObject(input).json() }

    public func open(_ input: [String: Any], message: HistoryMessage?, adjust: @escaping (inout PaymentOrder) -> Void = { _ in }, done: @escaping (Status) -> Void = { _ in }) {
        let key = Self.key(input)
        guard loading.insert(key).inserted else { return done(.cancelled) }
        Task { @MainActor [self] in
            defer { loading.remove(key) }
            do {
                let form = try await form(input)
                if form.object("type")?.type == "paymentFormTypeRegular" {
                    guard let openCheckout else { return done(.cancelled) }
                    return openCheckout(form, input, done)
                }
                guard var order = order(form, input, message) else { throw TDError(code: 400, message: strings("Checkout.ErrorPaymentFailed")) }
                adjust(&order)
                let renew = order.renew
                order.renew = { old in
                    guard var next = try await renew?(old) else { return old }
                    adjust(&next)
                    return next
                }
                desk.begin(order) { done($0.status) }
            } catch {
                desk.modals.toast(desk.refusal(TDObject("error", ["code": (error as? TDError)?.code ?? 0, "message": (error as? TDError)?.message ?? ""])) ?? strings("Checkout.ErrorPaymentFailed"))
                done(.failed)
            }
        }
    }

    @MainActor
    func form(_ input: [String: Any]) async throws -> TDObject {
        try await account.client.request(TDObject("getPaymentForm", ["input_invoice": input, "theme": NSNull()]))
    }

    /// sendPaymentForm for Stars: no order, no shipping, no credentials.
    static func payment(_ input: [String: Any], form: TDObject) -> TDObject {
        TDObject("sendPaymentForm", ["input_invoice": input, "payment_form_id": form["id"] ?? "0", "order_info_id": "", "shipping_option_id": "", "credentials": NSNull(), "tip_amount": 0])
    }

    /// The card of a form in Stars.
    func order(_ form: TDObject, _ input: [String: Any], _ message: HistoryMessage?) -> PaymentOrder? {
        guard let type = form.object("type") else { return nil }
        let product = form.object("product_info"), item = product?.string("title") ?? "", seller = form.int("seller_bot_user_id") ?? 0
        let request = { (_: PaymentPrice) in Self.payment(input, form: form) }
        var order: PaymentOrder
        switch type.type {
        case "paymentFormTypeStars":
            let price = PaymentPrice.stars(type.int("star_count") ?? 0), count = Int(price.amount)
            let cost = strings.plural("Star.Purchase.Text.In", count), button = strings("Star.Purchase.Pay", fallback: "Confirm And Pay %@")
            if let message, message.contentType == "messagePaidMedia" {
                let owner = Self.seller(of: message), media = message.content?.objects("media") ?? []
                let videos = media.filter { $0.type == "paidMediaVideo" || $0.int("duration") ?? 0 > 0 }.count
                order = PaymentOrder(key: Self.key(input), price: price, recipient: owner, title: strings("Star.Purchase.Confirm"), text: strings("Star.Purchase.PaidMedia.Text").replacingOccurrences(of: "%1$@", with: "**%1$@**"),
                                     values: [mediaWords(photos: media.count - videos, videos: videos), desk.stars.name(owner), cost], button: button,
                                     done: PayText.fill(strings("Star.Purchase.PaidMedia.Success"), [price.words(strings), price.words(strings), price.words(strings)]), request: request)
                order.art = .media(media.count)
            } else {
                order = PaymentOrder(key: Self.key(input), price: price, recipient: seller, title: strings("Star.Purchase.Confirm"), text: strings("Star.Purchase.Text"),
                                     values: [item, desk.stars.name(seller), cost], button: button,
                                     done: PayText.fill(strings("Star.Purchase.Success"), [item, desk.stars.name(seller), cost]), request: request)
                if let photo = product?.object("photo") { order.art = .photo(photo) }
            }
        case "paymentFormTypeStarSubscription":
            guard let pricing = type.object("pricing") else { return nil }
            order = PaymentOrder(key: Self.key(input), price: .stars(pricing.int("star_count") ?? 0), recipient: seller, title: item, text: strings.pluralTemplate("Stars.Purchase.BotSubscribe.Info", Int(pricing.int("star_count") ?? 0)),
                                 values: [item, desk.stars.name(seller), StarsFormat.number(pricing.int("star_count") ?? 0)], button: subscribeWords(pricing),
                                 done: PayText.fill(plain("Stars.Purchase.BotSubscribe.Success"), [item, desk.stars.name(seller)]), request: request)
            if let photo = product?.object("photo") { order.art = .photo(photo) }
            order.terms = strings("Star.Transaction.BotTos", fallback: "")
        default: return nil
        }
        order.isPaid = { $0.bool("success") }
        order.renew = { [weak self] _ in
            guard let self, let next = self.order(try await self.form(input), input, message) else { throw TDError(code: 400, message: "FORM_EXPIRED") }
            return next
        }
        order.onPaid = { [weak self] _ in self?.desk.changed() }
        return order
    }

    func plain(_ key: String) -> String { strings(key).replacingOccurrences(of: "**", with: "") }

    /// "Subscribe for ★100 / month"; a period that is no month, half a year or year only says the amount.
    func subscribeWords(_ pricing: TDObject) -> String {
        switch (pricing.int("period") ?? 0) / 86_400 {
        case 28...31: return strings("Stars.Purchase.BotSubscribe.Accept.Month", fallback: "Subscribe for %@ / month")
        case 180...184: return strings("Stars.Purchase.BotSubscribe.Accept.SixMonth", fallback: "Subscribe for %@ / six month")
        case 360...366: return strings("Stars.Purchase.BotSubscribe.Accept.Year", fallback: "Subscribe for %@ / year")
        default: return desk.text("Subscribe", "Subscribe for %@")
        }
    }

    /// Who sells paid media: the channel it was posted in, however far it was forwarded.
    static func seller(of message: HistoryMessage) -> Int64 {
        message.forward?.isChannelPost == true ? message.forward?.chatId ?? message.chatId : message.chatId
    }

    func mediaWords(photos: Int, videos: Int) -> String {
        let photo = photos == 0 ? "" : photos == 1 ? strings("Stars.Transfer.SinglePhoto", fallback: "photo") : strings.plural("Stars.Transfer.Photos", photos)
        let video = videos == 0 ? "" : videos == 1 ? strings("Stars.Transfer.SingleVideo", fallback: "video") : strings.plural("Stars.Transfer.Videos", videos)
        guard !photo.isEmpty, !video.isEmpty else { return photo + video }
        return PayText.fill(strings("Stars.Transfer.MediaAnd", fallback: "%1$@ and %2$@"), [photo, video])
    }

    // MARK: - A channel by subscription

    /// Joins a channel whose invite link costs Stars a month; `done` gets whether it was paid.
    public func subscribe(_ link: String, _ info: TDObject, avatar: String, done: @escaping (Bool) -> Void) {
        guard let subscription = info.object("subscription_info"), let pricing = subscription.object("pricing"), let form = subscription.int("form_id"), form != 0 else {
            desk.modals.toast(desk.text("NoForm", "This subscription can't be paid for now."))
            return done(false)
        }
        let input: [String: Any] = ["@type": "inputInvoiceTelegram", "purpose": ["@type": "telegramPaymentPurposeJoinChat", "invite_link": link] as [String: Any]]
        let count = pricing.int("star_count") ?? 0, title = info.string("title") ?? ""
        var order = PaymentOrder(key: "join:" + link, price: .stars(count), recipient: info.int("chat_id") ?? 0, title: strings("Stars.Purchase.Subscribe"), text: strings.pluralTemplate("Stars.Purchase.Subscribe.Info", Int(count)),
                                 values: [title, StarsFormat.number(count)], button: subscribeWords(pricing), done: PayText.fill(plain("Stars.Purchase.Subscribe.Success"), [title]),
                                 request: { _ in Self.payment(input, form: TDObject(["id": String(form)])) })
        order.recipientName = title
        order.picture = avatar
        order.isPaid = { $0.bool("success") }
        order.onPaid = { [weak self] _ in self?.desk.changed() }
        order.renew = { [weak self] _ in
            guard let self else { throw TDError(code: 400, message: "") }
            let info = try await self.account.client.request(TDObject("checkChatInviteLink", ["invite_link": link]))
            var next = order
            guard let subscription = info.object("subscription_info"), let pricing = subscription.object("pricing"), let form = subscription.int("form_id"), form != 0 else { throw TDError(code: 400, message: "FORM_EXPIRED") }
            let count = pricing.int("star_count") ?? 0
            next.price = .stars(count)
            next.text = self.strings.pluralTemplate("Stars.Purchase.Subscribe.Info", Int(count))
            next.values = [title, StarsFormat.number(count)]
            next.request = { _ in Self.payment(input, form: TDObject(["id": String(form)])) }
            return next
        }
        desk.begin(order) { done($0 == .paid) }
    }
}

extension PaymentOutcome {
    /// The mini apps' word: an outcome nobody knows is still pending.
    var status: Invoices.Status {
        switch self {
        case .paid: return .paid
        case .refused: return .failed
        case .unknown: return .pending
        case .cancelled: return .cancelled
        }
    }
}
