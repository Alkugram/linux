import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Every payment of the app goes over this desk: one card (alkugram.pay.loom, the Mac's stars.purchase.loom made for
/// anything that costs Stars, Grams or money) with the amount, who gets it and the balance, and one button that names the amount.
///
/// - Nothing pays but a click on that button: Return does nothing, a click right after the card opened (or its price changed)
///   does nothing, a second click does nothing.
/// - Without a connection nothing is sent: TDLib would keep the request and pay whenever it is back.
/// - A request without an answer is an unknown outcome. It is said so, and never sent again by itself.
/// - Another price than the card's is never paid: the card shows the new one and waits for another click.
///
/// All on the main thread.
public final class PaymentDesk {
    let stars: StarsLibrary
    var strings: Strings { stars.strings }
    var modals: ModalHost { stars.modals }
    var account: Account { stars.account }
    /// Whether TDLib is connected.
    public var isOnline: () -> Bool = { true }
    /// Not enough Stars or Grams: where to get them. `missing`: how many more.
    public var topUp: (_ price: PaymentPrice, _ missing: Int64) -> Void = { _, _ in }
    /// How long an answer may take.
    public var patience: TimeInterval = 45
    /// How long a new card ignores clicks: what was under the pointer before it opened was something else.
    public var settling: TimeInterval = 0.4
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// Sent and not answered yet.
    private(set) var inFlight: Set<String> = []
    /// Never answered.
    private(set) var unsettled: Set<String> = []
    public private(set) weak var open: PaymentCard?

    public init(stars: StarsLibrary) { self.stars = stars }

    func text(_ key: String, _ english: String) -> String { strings("AlkuGram.Pay." + key, fallback: english) }

    /// What the account has, in the price's units; nil until known (and for money).
    func balance(_ price: PaymentPrice) -> Int64? {
        switch price {
        case .stars: return stars.stars.nanos.map { $0 / 1_000_000_000 }
        case .grams: return stars.ton.nanos.map { $0 / 10_000_000 }
        case .money: return nil
        }
    }
    func balanceText(_ price: PaymentPrice) -> String {
        switch price {
        case .stars: return stars.stars.nanos.map { StarsFormat.decimal($0, digits: 2) } ?? "…"
        case .grams: return stars.ton.nanos.map { StarsFormat.decimal($0, digits: 2) } ?? "…"
        case .money: return ""
        }
    }
    func loadBalance(_ price: PaymentPrice) {
        guard balance(price) == nil else { return }
        let ledger = price.isGrams ? stars.ton : stars.stars
        if ledger.next == "" { ledger.next = nil }
        stars.loadDeals(ledger)
    }

    func name(_ order: PaymentOrder) -> String { order.recipientName ?? stars.name(order.recipient) }

    /// Shows the card and answers once: when it was paid, refused and closed, given up or not answered.
    @discardableResult
    public func begin(_ order: PaymentOrder, done: @escaping (PaymentOutcome) -> Void = { _ in }) -> PaymentCard? {
        // A double click on what opens the card opens one.
        if let open, open.order.key == order.key, open.modal != nil { done(.cancelled); return open }
        if inFlight.contains(order.key) {
            modals.toast(text("Already", "This is already being paid. Wait for the answer."))
            done(.cancelled)
            return nil
        }
        guard unsettled.contains(order.key) else { return show(order, done) }
        // What is paid with a card is in the bank's list, not in Telegram's.
        let isMoney = order.price.isMoney, history = isMoney ? [] : [ModalHost.Button("history", text("History", "Transactions"), .accent)]
        modals.openAlert(title: text("Unknown.Title", "Payment Not Confirmed"),
                         text: isMoney ? text("Unknown.AgainMoney", "An earlier payment for this got no answer, so it may have gone through. Check your bank's list of payments before you pay again.")
                             : text("Unknown.Again", "An earlier payment for this got no answer, so it may have gone through. Check your transactions before you pay again."),
                         buttons: history + [.init("again", text("Again", "Pay Again…"), .red), .init("cancel", strings("Modal.Cancel", fallback: "Cancel"))]) { [weak self] button, _ in
            if button == "history" { self?.stars.openPage(ton: order.price.isGrams) }
            guard button == "again", let self else { return done(.cancelled) }
            // A card like any other: it takes its own click.
            self.show(order, done)
        }
        return nil
    }

    /// For a page that shows the amount, who gets it and the balance itself, with a button that names the amount (the Mac's
    /// Star reactions): that button's click pays, without another card. `openedAt`: when the page opened.
    public func charge(_ order: PaymentOrder, openedAt: TimeInterval, done: @escaping (PaymentOutcome) -> Void = { _ in }) {
        guard !inFlight.contains(order.key), !unsettled.contains(order.key) else { begin(order, done: done); return }
        let card = PaymentCard(desk: self, order: order, done: done)
        card.openedAt = openedAt
        card.press()
        card.dropIfIdle()
    }

    @MainActor
    public func pay(_ order: PaymentOrder) async -> PaymentOutcome {
        await withCheckedContinuation { next in begin(order) { next.resume(returning: $0) } }
    }

    @discardableResult
    private func show(_ order: PaymentOrder, _ done: @escaping (PaymentOutcome) -> Void) -> PaymentCard? {
        loadBalance(order.price)
        stars.need([order.recipient])
        let card = PaymentCard(desk: self, order: order, done: done)
        card.show()
        guard card.modal != nil else { done(.cancelled); return nil }
        open = card
        return card
    }

    /// The history of what was paid is another now: the open Stars page asks for it again.
    func changed() {
        for ledger in [stars.stars, stars.ton] where !ledger.deals.isEmpty { ledger.deals = []; ledger.next = nil; stars.loadDeals(ledger) }
        stars.setNeedsUpdate()
    }

    fileprivate func began(_ order: PaymentOrder) { inFlight.insert(order.key); unsettled.remove(order.key) }
    fileprivate func answered(_ order: PaymentOrder) { inFlight.remove(order.key); unsettled.remove(order.key) }

    fileprivate func lost(_ order: PaymentOrder) {
        inFlight.remove(order.key)
        unsettled.insert(order.key)
        let isMoney = order.price.isMoney, history = isMoney ? [] : [ModalHost.Button("history", text("History", "Transactions"), .accent)]
        modals.openAlert(title: text("Unknown.Title", "Payment Not Confirmed"),
                         text: PayText.fill(isMoney ? text("Unknown.Money", "No answer came for the payment of %1$@ to %2$@. It may have gone through or not. AlkuGram will not try again: check your bank's list of payments first.")
                             : text("Unknown.Text", "No answer came for the payment of %1$@ to %2$@. It may have gone through or not. AlkuGram will not try again: check your transactions first."), [order.price.words(strings), name(order)]),
                         buttons: history + [.init("close", strings("Alert.OK", fallback: "OK"))]) { [weak self] button, _ in
            if button == "history" { self?.stars.openPage(ton: order.price.isGrams) }
        }
    }

    /// An error in the user's words; nil for one that does not say whether it was paid.
    func refusal(_ error: TDObject) -> String? {
        let code = error.int("code") ?? 0, message = error.string("message") ?? ""
        // 500: TDLib closing ("Request aborted") or Telegram's own trouble, after which anything may be true.
        if code >= 500 || code < 0 { return nil }
        for (mark, key) in [("INVOICE_ALREADY_PAID", "Checkout.ErrorInvoiceAlreadyPaid"), ("BOT_PRECHECKOUT_FAILED", "Checkout.ErrorPrecheckoutFailed"), ("PAYMENT_FAILED", "Checkout.ErrorPaymentFailed"),
                            ("STARGIFT_USAGE_LIMITED", "Gift.SoldOut.Error"), ("STARGIFT_USER_USAGE_LIMITED", "Gift.Options.Gift.BuyLimitReached"), ("USER_DISALLOWED_STARGIFTS", "Gift.Send.Disallow.Error"),
                            ("PROVIDER_ACCOUNT_INVALID", "Checkout.ErrorProviderAccountInvalid"), ("PROVIDER_ACCOUNT_TIMEOUT", "Checkout.ErrorProviderAccountTimeout")] where message == mark {
            return strings(key)
        }
        if message.contains("BALANCE_TOO_LOW") || message.contains("Have not enough") || message.contains("not enough Telegram Stars") { return text("Low", "You don't have enough Stars for this.") }
        if Self.isStale(error) { return text("Stale", "The invoice has changed. Nothing was paid.") }
        return message.isEmpty ? strings("Checkout.ErrorPaymentFailed") : message
    }

    /// Terms that are no longer good: asked for again, never paid by themselves.
    static func isStale(_ error: TDObject) -> Bool {
        let message = error.string("message") ?? ""
        return message.hasPrefix("FORM_") || message.contains("FORM_EXPIRED") || message.contains("AMOUNT_MISMATCH") || message.contains("PRICE_CHANGED")
            || (message.hasPrefix("Wrong") && message.hasSuffix("price specified")) // TDLib: the bill is another than the request's price
    }
}

extension PaymentPrice { public var isGrams: Bool { if case .grams = self { return true } else { return false } } }

/// One payment: its card, its click and its answer.
public final class PaymentCard {
    unowned let desk: PaymentDesk
    public private(set) var order: PaymentOrder
    public private(set) var modal: Modal?
    private var done: ((PaymentOutcome) -> Void)?
    fileprivate var openedAt: TimeInterval = 0
    /// The request is out.
    private(set) var isPaying = false
    private var isOver = false
    private var error: String?
    /// The line that says that the price is another now.
    private var note = ""

    init(desk: PaymentDesk, order: PaymentOrder, done: @escaping (PaymentOutcome) -> Void) {
        self.desk = desk
        self.order = order
        self.done = done
    }

    func show() {
        if case .sticker(let sticker) = order.art { desk.stars.emoji.register("alkuPay:sticker", sticker, play: .chat, isGift: true) }
        // `returnKey` empty: Return never pays, whatever a document says.
        modal = desk.stars.open("alkugram.pay", libraries: ["alkuPay"], meta: ["returnKey": .null], implement: { [weak self] in self?.install($0) }) { [weak self] in self?.closed() }
        openedAt = desk.clock()
    }

    private func install(_ libraries: LoomLibraries) {
        desk.stars.source(libraries, "alkuPay.card") { [weak self] _ in self?.record ?? .null }
        // The card lives as long as its document does: these two hold it.
        libraries.implementAction("alkuPay.pay") { [self] _, call in press(); call.reply() }
        libraries.implementAction("alkuPay.close") { [self] _, call in modal?.finish(nil); call.reply() }
    }

    var record: Value {
        let price = order.price, strings = desk.strings
        var art = order.picture ?? desk.stars.avatar(order.recipient, 80), kind = "peer", count = 0
        switch order.art {
        case .peer: break
        case .photo(let photo): let name = desk.stars.photo(photo); if !name.isEmpty { art = name; kind = "photo" }
        case .sticker: art = "alkuPay:sticker"; kind = "sticker"
        case .media(let number): art = ""; kind = "media"; count = number
        }
        let parts = order.button.components(separatedBy: "%@")
        return .record([
            "art": .string(art), "artKind": .string(kind), "count": .int(count), "title": .string(order.title), "text": .list(PayText.spans(order.text, order.values)),
            "recipient": .string(desk.name(order)), "avatar": .string(order.picture ?? desk.stars.avatar(order.recipient, 26)),
            "balance": .string(desk.balanceText(price)), "balanceLabel": .string(price.isMoney ? "" : strings("Star.Purchase.Balance", fallback: "Balance\n%@").components(separatedBy: "\n").first ?? ""),
            "before": .string(parts.first ?? ""), "mark": .string(price.mark), "number": .string(price.number), "after": .string(parts.dropFirst().joined()),
            "label": .string(PayText.fill(order.button, [price.words(strings)])), "note": .string(note), "busy": .bool(isPaying), "terms": .string(order.terms ?? ""),
        ])
    }

    /// The button. Pays once.
    func press() {
        guard !isPaying, !isOver, modal?.closing != true, desk.clock() - openedAt >= desk.settling else { return }
        if !order.price.isMoney, !order.isLater {
            guard let balance = desk.balance(order.price) else {
                desk.loadBalance(order.price)
                return desk.modals.toast(desk.text("NoBalance", "Your balance is not known yet. Try again in a moment."))
            }
            let stars = order.price.isGrams ? 0 : order.price.amount + order.extraStars
            guard balance >= order.price.amount else { return desk.topUp(order.price, order.price.amount - balance) }
            if order.extraStars > 0 {
                guard let own = desk.balance(.stars(0)) else {
                    desk.loadBalance(.stars(0))
                    return desk.modals.toast(desk.text("NoBalance", "Your balance is not known yet. Try again in a moment."))
                }
                let needed = max(stars, order.extraStars)
                guard own >= needed else { return desk.topUp(.stars(needed), needed - own) }
            }
        }
        guard desk.isOnline() else { return desk.modals.toast(desk.text("Offline", "No connection. Nothing was paid.")) }
        // Another card of the same thing may have paid meanwhile.
        guard !desk.inFlight.contains(order.key) else { return }
        isPaying = true
        error = nil
        note = ""
        desk.stars.setNeedsUpdate()
        let order = order
        desk.began(order)
        var isAnswered = false, isLost = false, isHeld = false
        // What the click agreed to, and only that.
        let client = desk.account.client
        let send = order.perform ?? { price, answer in client.pay(order.request(price), completion: answer) }
        send(order.price) { [self] answer in
            // The server answered, but the user has something left to do: no time limit any more.
            if answer.type == Self.held { isHeld = true; return }
            guard !isAnswered else { return }
            isAnswered = true
            handle(answer, order, late: isLost)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + desk.patience) { [self] in
            guard !isAnswered, !isLost, !isHeld else { return }
            isLost = true
            lose(order)
        }
    }

    /// What `perform` answers with before its real answer, when that one waits for the user (a provider's confirmation).
    static let held = "alkugramWaiting"

    private func lose(_ order: PaymentOrder) {
        isPaying = false
        isOver = true
        modal?.finish(nil)
        desk.lost(order)
        finish(.unknown)
    }

    private func handle(_ answer: TDObject, _ order: PaymentOrder, late: Bool) {
        if answer.type == "error" {
            guard let words = desk.refusal(answer) else { if !late { lose(order) }; return }
            desk.answered(order)
            isPaying = false
            if !late, PaymentDesk.isStale(answer), let renew = order.renew { return again(renew, order) }
            return refuse(words, late: late)
        }
        desk.answered(order)
        isPaying = false
        if let price = order.raised(answer) {
            guard modal != nil, !late else { return refuse(changed(from: order.price, to: price), late: late) }
            var next = order
            next.price = price
            next.refresh?(&next)
            return change(next)
        }
        guard order.isPaid(answer) else { return refuse(desk.strings("Checkout.ErrorPaymentFailed"), late: late) }
        isOver = true
        modal?.finish(nil)
        order.onPaid(answer)
        if !order.done.isEmpty { desk.modals.toast(order.done) }
        desk.stars.setNeedsUpdate()
        if !late { finish(.paid) }
    }

    private func refuse(_ words: String, late: Bool) {
        error = words
        // The checkout says it itself.
        if !(order.isSingle && order.price.isMoney) || late { desk.modals.toast(words) }
        desk.stars.setNeedsUpdate()
        // The card stays for another try; without one this is the end.
        guard modal == nil || late || order.isSingle else { return }
        isOver = true
        modal?.finish(nil)
        finish(.refused(words))
    }

    /// The terms are asked for again; the new ones wait for a new click.
    private func again(_ renew: @escaping @MainActor (PaymentOrder) async throws -> PaymentOrder, _ order: PaymentOrder) {
        guard modal != nil else { return refuse(desk.text("Stale", "The invoice has changed. Nothing was paid."), late: false) }
        isPaying = true
        Task { @MainActor in
            do {
                let next = try await renew(order)
                isPaying = false
                guard modal != nil else { return refuse(desk.text("Stale", "The invoice has changed. Nothing was paid."), late: false) }
                change(next)
            } catch {
                isPaying = false
                refuse((error as? TDError)?.message ?? desk.strings("UnknownError"), late: false)
            }
        }
    }

    private func changed(from old: PaymentPrice, to new: PaymentPrice) -> String {
        PayText.fill(desk.text("Changed", "The price has changed from %1$@ to %2$@. Nothing was paid."), [old.words(desk.strings), new.words(desk.strings)])
    }

    private func change(_ next: PaymentOrder) {
        note = next.price == order.price ? desk.text("Renewed", "The invoice was renewed. Nothing was paid yet.") : changed(from: order.price, to: next.price)
        order = next
        openedAt = desk.clock()
        desk.loadBalance(next.price)
        desk.stars.setNeedsUpdate()
    }

    /// The card is gone: given up, unless the request is out. That one still ends with its answer.
    private func closed() {
        modal = nil
        guard !isPaying, !isOver else { return }
        isOver = true
        finish(error.map { .refused($0) } ?? .cancelled)
    }

    /// The click paid nothing (no connection, not enough Stars) and nothing is waited for.
    fileprivate func dropIfIdle() {
        guard !isPaying, !isOver else { return }
        isOver = true
        finish(.cancelled)
    }

    private func finish(_ outcome: PaymentOutcome) {
        let done = done
        self.done = nil
        done?(outcome)
    }
}
