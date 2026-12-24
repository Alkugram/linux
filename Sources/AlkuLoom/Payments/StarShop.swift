import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Buying Stars and Premium for money. The Mac's stars.list.loom with the packages, then Telegram's own invoice for the one
/// that was clicked (getPaymentForm with a telegramPaymentPurpose…) in the checkout. The stores' purchases
/// (canPurchaseFromStore, assignStoreTransaction) are for the official apps of the stores.
public final class StarShop {
    let desk: PaymentDesk
    private let invoices: () -> Invoices?
    /// Who gets the gift.
    public var pickFriend: (_ title: String) async -> Int64? = { _ in nil }
    /// Opens a link's address Telegram gave (premiumPaymentOption.payment_link).
    public var openLink: (TDObject) -> Void = { _ in }
    /// The open page's click on a package.
    private(set) var buy: (String) -> Void = { _ in }
    private var stars: StarsLibrary { desk.stars }

    init(desk: PaymentDesk, invoices: @escaping () -> Invoices?) {
        self.desk = desk
        self.invoices = invoices
    }

    /// The packages. `needed`: what something costs; the page then says how many Stars are missing.
    public func open(needed: Int64 = 0) {
        let own = desk.balance(.stars(0)) ?? 0
        page(TDObject("getStarPaymentOptions"), ["source": .string("buy"), "requested": needed > own ? .int(Int(needed)) : .null], atLeast: max(0, needed - own)) { option in
            ["@type": "telegramPaymentPurposeStars", "currency": option.string("currency") ?? "", "amount": option.int("amount") ?? 0, "star_count": option.int("star_count") ?? 0, "chat_id": 0]
        }
    }

    /// Stars for somebody else.
    public func gift(to user: Int64? = nil) {
        Task { @MainActor [self] in
            var user = user
            if user == nil { user = await pickFriend(desk.strings("Stars.Gift.Title")) }
            guard let user, user > 0 else { return }
            page(TDObject("getStarGiftPaymentOptions", ["user_id": user]), ["source": .string("gift"), "peerTitle": .string(stars.name(user)), "giftAvatar": .string(stars.avatar(user, 80))], atLeast: 0) { option in
                ["@type": "telegramPaymentPurposeGiftedStars", "user_id": user, "currency": option.string("currency") ?? "", "amount": option.int("amount") ?? 0, "star_count": option.int("star_count") ?? 0]
            }
        }
    }

    private func page(_ request: TDObject, _ fields: LoomRecord, atLeast: Int64, purpose: @escaping (TDObject) -> [String: Any]) {
        var options: [TDObject]?
        weak var shown: Modal?
        desk.loadBalance(.stars(0))
        shown = stars.open("stars.list", libraries: ["starsList"]) { [self] libraries in
            stars.installPage(libraries, stars.stars)
            stars.source(libraries, "starsList.data") { [self] _ in
                guard case .record(var record) = stars.pageRecord(stars.stars) else { return .null }
                for (name, value) in fields { record[name] = value }
                record["options"] = options.map { list in
                    let enough = list.filter { $0.int("star_count") ?? 0 >= atLeast }
                    return .list((enough.isEmpty ? list : enough).map { option in
                        .record(["id": .string("\(option.int("star_count") ?? 0)"), "amount": .int(Int(option.int("star_count") ?? 0)), "formattedPrice": .string(ServiceText.money(option.int("amount") ?? 0, option.string("currency") ?? "USD"))])
                    })
                } ?? .null
                return .record(record)
            }
            let buy = { [self] (id: String) in
                guard let option = options?.first(where: { "\($0.int("star_count") ?? 0)" == id }) else { return }
                DispatchQueue.main.async {
                    self.invoices()?.open(["@type": "inputInvoiceTelegram", "purpose": purpose(option)], message: nil) { if $0 == .paid { shown?.finish(nil) } }
                }
            }
            self.buy = buy
            stars.action(libraries, "starsList.buy") { _, args, _ in if let id = args.first?.text { buy(id) } }
        }
        desk.account.client.send(request) { [self] answer in
            options = answer.objects("options")
            if answer.type == "error" || options?.isEmpty == true { desk.modals.toast(desk.text("NoStars", "Telegram offers no Stars for sale here. Buy them in Telegram on your phone.")) }
            stars.setNeedsUpdate()
        }
    }

    /// The Premium page's button: the link Telegram gives for paying outside the stores, if there is one.
    public func premium(months: Int64) {
        let option = stars.premium?.objects("payment_options").compactMap { $0.object("payment_option") }.first { $0.int("month_count") == months }
        guard let link = option?.object("payment_link") else {
            return desk.modals.info(title: desk.strings("Premium.Boarding.Title"), text: desk.text("NoPremium", "Telegram sells this subscription only in the app stores. Buy it in Telegram on your phone; it works here at once."))
        }
        openLink(link)
    }
}
