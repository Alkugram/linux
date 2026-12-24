import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// What the buttons of the Stars pages and the gifts' windows do (StarsLibrary only shows them). Whatever costs something
/// goes over the payment desk; the rest is asked for once and said.
public final class StarActions {
    let desk: PaymentDesk
    var stars: StarsLibrary { desk.stars }
    var account: Account { desk.account }
    var strings: Strings { desk.strings }
    var modals: ModalHost { desk.modals }

    public init(desk: PaymentDesk) { self.desk = desk }

    /// Stars and Premium for money.
    public private(set) lazy var shop = StarShop(desk: desk) { [weak self] in self?.invoices }

    public var invoices: Invoices?
    /// The gifts are others now: the profile asks for them again.
    public var onGifts: () -> Void = {}
    /// What a person takes for a message (PaidMessages.price).
    public var toll: @MainActor (Int64) async -> Int64 = { _ in 0 }
    /// Someone to give a gift to, but not one of `except`.
    public var pickReceiver: @MainActor (_ title: String, _ except: [Int64]) async -> Int64? = { _, _ in nil }
    var loading: Set<String> = []

    /// Requests that are out: a second click sends nothing.
    private var busy: Set<String> = []

    /// Sends a request that costs nothing, once; its error is said.
    func change(_ key: String, _ request: TDObject, failed: @escaping () -> Void = {}, done: @escaping (TDObject) -> Void = { _ in }) {
        guard desk.isOnline() else { failed(); return modals.toast(desk.text("NoNetwork", "No connection.")) }
        guard busy.insert(key).inserted else { return failed() }
        account.client.send(request) { [weak self] result in
            guard let self else { return }
            self.busy.remove(key)
            guard result.type != "error" else {
                // 406 is not for the user to see.
                if result.int("code") != 406 { self.modals.toast(self.desk.refusal(result) ?? self.strings("UnknownError")) }
                failed()
                return
            }
            done(result)
            self.stars.setNeedsUpdate()
        }
    }

    // MARK: - Subscriptions

    /// Cancels a subscription, or lets a cancelled one go on: that one takes its price again when the month ends, so it is asked
    /// for on the card.
    func cancel(_ plan: StarPlan, _ isCancelled: Bool) {
        let request = TDObject("editStarSubscription", ["subscription_id": plan.id, "is_canceled": isCancelled])
        if isCancelled {
            change("plan:" + plan.id, request) { [weak self] _ in
                self?.mark(plan, cancelled: true)
                self?.modals.toast(self?.strings("Star.SubScreen.Cancelled.Alert") ?? "")
            }
            return
        }
        var order = PaymentOrder(key: "plan:" + plan.id, price: .stars(plan.stars), recipient: plan.chat, title: strings("Star.SubScreen.Action.Renew"),
                                 text: desk.text("Plan", "**%1$@** goes on: %2$@ will be taken on %3$@ and every period after that, until you cancel."),
                                 values: [plan.bot ? plan.type?.string("title") ?? "" : stars.name(plan.chat), PaymentPrice.stars(plan.stars).words(strings), StarsFormat.mediumDate(plan.renews)],
                                 button: desk.text("Plan.Button", "Renew for %@"), done: desk.text("Plan.Done", "Your subscription goes on."), request: { _ in request })
        order.isLater = true
        order.onPaid = { [weak self] _ in self?.mark(plan, cancelled: false) }
        desk.begin(order)
    }

    private func mark(_ plan: StarPlan, cancelled: Bool) {
        guard let index = stars.plans.firstIndex(where: { $0.key == plan.key }) else { return }
        stars.plans[index].raw = TDObject(stars.plans[index].raw.fields.merging(["is_canceled": cancelled]) { $1 })
        stars.setNeedsUpdate()
    }

    /// Joins a channel again whose month is paid already: free.
    func fulfil(_ plan: StarPlan) {
        change("plan:" + plan.id, TDObject("reuseStarSubscription", ["subscription_id": plan.id])) { [weak self] _ in self?.stars.openChat(plan.chat) }
    }

    /// An expired one is bought anew by its link, which shows the price first.
    func renew(_ plan: StarPlan) {
        guard let link = [plan.type?.string("invite_link"), plan.type?.string("invoice_link")].compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return stars.notHere() }
        modals.closeAll()
        stars.openURL(link)
    }
}
