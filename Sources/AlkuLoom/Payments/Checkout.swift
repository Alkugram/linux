import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// A window with a page of a payment provider (WebKitGTK in Sources/alkugram/Payments+Host.swift, a stand-in in tests).
/// It keeps nothing: no cookies, no storage.
public protocol PaymentPage: AnyObject {
    /// (event, data) of the page itself, not of a frame in it.
    var onEvent: ((String, String) -> Void)? { get set }
    /// The page went to this address.
    var onAddress: ((String) -> Void)? { get set }
    /// The window was closed by the user.
    var onClosed: (() -> Void)? { get set }
    func load(_ url: String)
    func close()
}

/// An invoice in money: the Mac's payments.checkout.loom with the order, the shipping, the tip and the way to pay.
///
/// A card number is never typed into this app, seen, kept or logged by it: a new card goes into the provider's own page, in a
/// window that shows the page's address, and all that comes back is the provider's identifier for it. The provider's that have
/// no page (the Mac has its own card form for Stripe and Smart Glocal) are paid on a phone. Saved cards are known by the title
/// Telegram gives, and need the password of two-step verification.
///
/// The document's button does not pay: it opens the payment card with the total, whose click does.
final class Checkout {
    enum Method {
        case saved(id: String, title: String)
        /// The provider's identifier of a card, as its page gave it.
        case new(title: String, data: String, saves: Bool)
        var title: String { switch self { case .saved(_, let title), .new(let title, _, _): return title } }
    }

    let invoices: Invoices
    private let input: [String: Any]
    private(set) var form: TDObject
    private var done: ((Invoices.Status) -> Void)?
    private(set) var info: TDObject?
    private var validated: TDObject?
    private var shipping: TDObject?
    private(set) var method: Method?
    private var version = 0
    private var isPaying = false
    private weak var modal: Modal?
    private var page: PaymentPage?
    private static var number = -100

    private var desk: PaymentDesk { invoices.desk }
    private var stars: StarsLibrary { desk.stars }
    private var strings: Strings { desk.strings }
    private var type: TDObject { form.object("type") ?? TDObject("") }
    private var invoice: TDObject { type.object("invoice") ?? TDObject("") }
    private var currency: String { invoice.string("currency") ?? "USD" }
    private var product: TDObject { form.object("product_info") ?? TDObject("") }
    private var seller: Int64 { form.int("seller_bot_user_id") ?? 0 }
    private var merchant: String { seller == 0 ? "Telegram" : stars.name(seller) }

    init(_ invoices: Invoices, form: TDObject, input: [String: Any], done: @escaping (Invoices.Status) -> Void) {
        self.invoices = invoices
        self.form = form
        self.input = input
        self.done = done
    }

    // MARK: - The page

    func open() {
        take(form)
        stars.need([seller, type.int("payment_provider_user_id") ?? 0].filter { $0 != 0 })
        Task { @MainActor [self] in await validateSaved() }
        // No Return: the button's way ends at the payment card, but nobody should get there without looking.
        modal = stars.open("payments.checkout", state: page0, libraries: ["checkout", "contacts"], meta: ["returnKey": .null], implement: { [self] in install($0) }, result: { [self] value in
            // The payment is under way: its end is the answer.
            guard !isPaying else { return }
            finish(value?.asString.flatMap(Invoices.Status.init) ?? .cancelled)
        })
        guard let modal else { return finish(.failed) }
        // The photo may come later.
        Self.number -= 1
        let number = Self.number
        stars.emitters[number] = { [weak self, weak modal, weak stars] in
            guard let self, let modal else { stars?.emitters[number] = nil; return }
            modal.view.runtime.set("photo", self.photo)
        }
    }

    private var page0: [String: Value] {
        ["invoiceTitle": .string(product.string("title") ?? ""), "invoiceDescription": .string(product.object("description")?.string("text") ?? ""), "photo": photo]
    }
    private var photo: Value { stars.photoRecord(product.object("photo")) }

    private func finish(_ status: Invoices.Status) {
        let done = done
        self.done = nil
        page?.close()
        page = nil
        method = nil
        done?(status)
    }

    /// A form, new or asked for again: what was typed stays.
    private func take(_ form: TDObject) {
        self.form = form
        if info == nil { info = type.object("saved_order_info") }
        if method == nil, let saved = type.objects("saved_credentials").first { method = .saved(id: saved.string("id") ?? "", title: saved.string("title") ?? "") }
    }

    /// What was saved with an earlier order is checked for this one, for its shipping options.
    @MainActor
    private func validateSaved() async {
        guard let info, needs.values.contains(true) else { return }
        validated = try? await validate(info, saves: true)
        shipping = shipping.flatMap { old in validated?.objects("shipping_options").first { $0.string("id") == old.string("id") } }
        stars.setNeedsUpdate()
    }

    @MainActor
    private func validate(_ info: TDObject, saves: Bool) async throws -> TDObject {
        try await desk.account.client.request(TDObject("validateOrderInfo", ["input_invoice": input, "order_info": info.fields, "allow_save": saves]))
    }

    private var needs: [String: Bool] {
        ["address": invoice.bool("need_shipping_address"), "name": invoice.bool("need_name"), "email": invoice.bool("need_email_address"), "phone": invoice.bool("need_phone_number")]
    }

    private static func prices(_ parts: [TDObject]) -> Value { .list(parts.map { .record(["label": .string($0.string("label") ?? ""), "amount": .int(Int($0.int("amount") ?? 0))]) }) }

    /// checkout.form.
    var record: Value {
        let tip = invoice.int("max_tip_amount") ?? 0, terms = [invoice.string("recurring_payment_terms_of_service_url"), invoice.string("terms_of_service_url")].map { $0?.nonEmpty }
        let options = validated?.objects("shipping_options") ?? []
        func text(_ field: String) -> Value { .text(info?.string(field)?.nonEmpty) }
        return .record([
            "status": .string("ready"), "currency": .string(currency), "prices": Self.prices(invoice.objects("price_parts")),
            "tip": tip > 0 ? .record(["max": .int(Int(tip)), "suggested": .list(invoice.ints("suggested_tip_amounts").map { .int(Int($0)) })]) : .null,
            "terms": (terms[0] ?? terms[1]).map { .record(["url": .string($0), "recurring": .bool(terms[0] != nil)]) } ?? .null,
            "merchant": .string(merchant), "requestedFields": .record(LoomRecord(needs.mapValues { .bool($0) })),
            "info": .record(["address": address ?? .null, "name": text("name"), "email": text("email_address"), "phone": text("phone_number")]),
            "shippingOptionIds": options.isEmpty ? .null : .list(options.map { .string($0.string("id") ?? "") }),
            "shipping": shipping.map { .record(["title": .string($0.string("title") ?? ""), "prices": Self.prices($0.objects("price_parts"))]) } ?? .null,
            "method": method.map { .record(["title": .string($0.title), "version": .int(version)]) } ?? .null,
        ])
    }

    private var address: Value? { info?.object("shipping_address").map(Self.address) }
    static func address(_ address: TDObject) -> Value {
        func text(_ field: String) -> Value { .string(address.string(field) ?? "") }
        return .record(["streetLine1": text("street_line1"), "streetLine2": text("street_line2"), "city": text("city"), "state": text("state"), "countryIso2": text("country_code"), "postCode": text("postal_code")])
    }

    private func install(_ libraries: LoomLibraries) {
        stars.source(libraries, "checkout.form") { [weak self] _ in self?.record ?? .null }
        libraries.implement("contacts.formatPhone") { args in .string((args.first?.text).flatMap { $0.isEmpty ? "" : ChatHistoryLibrary.formatPhone($0.filter(\.isNumber)) } ?? "") }
        libraries.implement("checkout.linkRuns") { args in PayText.links(args.first?.text ?? "") }
        libraries.implement("checkout.markdownRuns") { args in .list(StarsFormat.markdown(args.first?.text ?? "")) }
        libraries.implement("checkout.tipLabelWidths") { args in .list((args.first?.asList ?? []).map { .double(ChatPaneLibrary.width($0.text, .systemFont(ofSize: 13, weight: .medium))) }) }
        func action(_ name: String, _ body: @escaping (Checkout, [Value], LoomCall) -> Void) {
            stars.action(libraries, "checkout." + name) { _, args, call in DispatchQueue.main.async { body(self, args, call) } }
        }
        action("editInfo") { me, args, _ in me.editInfo(args.first?.text ?? "") }
        action("pickShipping") { me, _, _ in me.pickShipping() }
        action("pickMethod") { me, args, call in me.pickMethod(args.first?.text ?? "", call) }
        action("saveMethod") { me, args, _ in me.saveMethod(args.first?.asInt) }
        action("prepare") { me, args, call in me.prepare(args.first?.text ?? "", call) }
        action("password") { me, args, call in me.password(args[0].text, args[1].text, args[2].text, call) }
        action("submit") { me, args, call in me.submit(args[0].text, tip: Int64(args[1].asInt ?? 0), accepts: args[2].isTruthy, call) }
        action("verify") { _, _, _ in } // `submit` opens the page itself
    }

    // MARK: - The order

    private func editInfo(_ field: String) {
        let requested = needs
        var sent: (id: Int, info: TDObject, answer: TDObject)?
        func text(_ name: String) -> Value { .text(info?.string(name)) }
        let initial = Value.record(["requested": .record(LoomRecord(requested.mapValues { .bool($0) })), "address": address ?? .null, "name": text("name"), "email": text("email_address"), "phone": text("phone_number"), "field": .string(field)])
        var countries: [Value] = []
        weak var shown: Modal?
        shown = stars.open("payments.shippinginfo", libraries: ["shippingInfo"], implement: { [self] libraries in
            libraries.implementSource("shippingInfo.initial") { _, _, emit in emit(initial); return {} }
            libraries.implementSource("shippingInfo.countries") { [self] _, _, emit in
                desk.account.client.send(TDObject("getCountries")) { result in
                    countries = result.objects("countries").filter { !$0.bool("is_hidden") }.map { .record(["id": .string($0.string("country_code") ?? ""), "title": .string($0.string("name") ?? "")]) }
                    emit(.list(countries))
                }
                return {}
            }
            stars.action(libraries, "shippingInfo.pickCountry") { stars, args, call in
                stars.open("alkugram.pay.country", state: ["selected": args[2], "countries": args[3]], libraries: [], implement: { _ in }, result: { value in
                    if let id = value?.asString { call.send(args[0].text, [.string(id)]) }
                })
            }
            stars.action(libraries, "shippingInfo.focus") { _, args, _ in
                let id = args.first?.text ?? ""
                DispatchQueue.main.async { shown?.view.reveal(id: id, animated: false, flash: false); shown?.view.focusField(id: id) }
            }
            libraries.implementSource("shippingInfo.validate") { [self] args, _, emit in
                guard case .record(let request)? = args.first, let id = request["id"]?.asInt, case .record(let fields)? = request["info"] else { return {} }
                let typed = Self.orderInfo(fields), task = Task { @MainActor [self] in
                    var status = "success"
                    do { sent = (id, typed, try await validate(typed, saves: request["saveInfo"]?.isTruthy == true)) } catch { status = Self.status(error) }
                    if !Task.isCancelled { emit(.record(["id": .int(id), "status": .string(status)])) }
                }
                return { task.cancel() }
            }
        }, result: { [self] value in
            guard let sent, value?.asInt == sent.id else { return }
            info = sent.info
            validated = sent.answer
            shipping = shipping.flatMap { old in sent.answer.objects("shipping_options").first { $0.string("id") == old.string("id") } }
            stars.setNeedsUpdate()
        })
    }

    static func orderInfo(_ fields: LoomRecord) -> TDObject {
        func text(_ name: String) -> String { fields[name]?.asString ?? "" }
        let address: Any = fields["address1"]?.asString == nil ? NSNull() : ["@type": "address", "country_code": text("country"), "state": text("region"), "city": text("city"), "street_line1": text("address1"),
                                                                              "street_line2": text("address2"), "postal_code": text("postcode")] as [String: Any]
        return TDObject("orderInfo", ["name": text("name"), "phone_number": text("phone"), "email_address": text("email"), "shipping_address": address])
    }

    static func status(_ error: Error) -> String {
        ["SHIPPING_NOT_AVAILABLE": "shippingNotAvailable", "ADDRESS_STATE_INVALID": "stateInvalid", "ADDRESS_POSTCODE_INVALID": "postcodeInvalid", "ADDRESS_CITY_INVALID": "cityInvalid", "REQ_INFO_NAME_INVALID": "nameInvalid",
         "REQ_INFO_EMAIL_INVALID": "emailInvalid", "REQ_INFO_PHONE_INVALID": "phoneInvalid"][(error as? TDError)?.message ?? ""] ?? "generic"
    }

    private func pickShipping() {
        guard let options = validated?.objects("shipping_options"), !options.isEmpty else { return }
        let rows = options.enumerated().map { i, option in Value.record(["id": .int(i), "title": .string(option.string("title") ?? ""), "prices": .list(option.objects("price_parts").map { .int(Int($0.int("amount") ?? 0)) })]) }
        stars.open("payments.shippingmethod", state: ["currency": .string(currency), "options": .list(rows)], libraries: [], implement: { _ in }, result: { [self] value in
            guard let index = value?.asInt, options.indices.contains(index) else { return }
            shipping = options[index]
            stars.setNeedsUpdate()
        })
    }

    // MARK: - The way to pay

    private func set(_ method: Method?) {
        self.method = method
        version += 1
        stars.setNeedsUpdate()
    }

    private func pickMethod(_ event: String, _ call: LoomCall) {
        let saved = type.objects("saved_credentials"), others = type.objects("additional_payment_options"), provider = type.object("payment_provider")
        let own = provider?.type == "paymentProviderOther" ? provider?.string("url")?.nonEmpty : nil
        let add = { [self] in
            if let own { return openPage(own, event, call) }
            desk.modals.info(title: strings("Checkout.NewCard.Title"), text: desk.text(others.isEmpty ? "CardForm" : "CardForm.Others",
                others.isEmpty ? "A new card for this invoice can only be entered in Telegram on your phone: its payment provider has no page of its own. Pay the invoice there." : "A new card for this invoice can only be entered in Telegram on your phone. Here you can pay in one of the other ways of the list."))
        }
        guard !saved.isEmpty || !others.isEmpty else { return add() }
        weak var shown: Modal?
        let rows = saved.map { Value.record(["title": .string($0.string("title") ?? ""), "kind": .string("savedCredentials")]) } + others.map { .record(["title": .string($0.string("title") ?? ""), "kind": .string("other")]) }
        shown = stars.open("payments.selectmethod", libraries: ["payments"], implement: { [self] libraries in
            libraries.implementSource("payments.methods") { _, _, emit in emit(.list(rows)); return {} }
            stars.action(libraries, "payments.selectSavedCard") { [self] _, args, _ in
                if let index = args.first?.asInt, saved.indices.contains(index) { set(.saved(id: saved[index].string("id") ?? "", title: saved[index].string("title") ?? "")) }
            }
            stars.action(libraries, "payments.openProvider") { [self] _, args, _ in
                guard let index = args.first?.asInt.map({ $0 - saved.count }), others.indices.contains(index), let url = others[index].string("url") else { return }
                DispatchQueue.main.async { shown?.finish(nil); self.openPage(url, event, call) }
            }
            stars.action(libraries, "payments.addCard") { _, _, _ in DispatchQueue.main.async { add() } }
        })
    }

    private func window(_ title: String) -> PaymentPage? {
        page?.close()
        page = nil
        guard Lockdown.rule(.webPayments) == .allow else { desk.modals.info(title: strings(title), text: strings("PaymentWeb.InteractionController.LockdownBlocked")); return nil }
        do { page = try invoices.makePage?(strings(title)) } catch {
            desk.modals.info(title: strings(title), text: error is WebAppNoSandbox ? desk.text("NoSandbox", "The sandbox that keeps web pages apart from your files can't start on this system (bubblewrap needs user namespaces), so the payment provider's page was not opened. Pay on your phone.")
                : desk.text("NoEngine", "The payment provider's page needs WebKitGTK. Install the package libwebkitgtk-6.0-4 and try again, or pay on your phone."))
        }
        return page
    }

    /// The provider's page for a new card. It answers with a title and an identifier of its own.
    private func openPage(_ url: String, _ event: String, _ call: LoomCall) {
        guard url.lowercased().hasPrefix("https://") else { return desk.modals.toast(strings("Checkout.ErrorGeneric")) }
        guard let page = window("Checkout.NewCard.Title") else { return }
        page.onClosed = { [weak self] in self?.page = nil }
        page.onEvent = { [weak self, weak page] name, data in
            guard let self, let page, self.page === page, name == "payment_form_submit", let answer = Self.submitted(data) else { return }
            self.page = nil
            page.close()
            guard self.done != nil else { return }
            self.set(.new(title: answer.title, data: answer.data, saves: false))
            self.invoices.showMain()
            call.send(event, [.int(self.version), .bool(self.type.bool("can_save_credentials")), .bool(self.type.bool("need_password"))])
        }
        page.load(url)
    }

    /// `{"title", "credentials": {…}}`, the credentials as the text they go on with.
    static func submitted(_ data: String) -> (title: String, data: String)? {
        guard data.utf8.count <= 256 * 1024, let object = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any], let title = object["title"] as? String, let credentials = object["credentials"] as? [String: Any],
              let json = try? JSONSerialization.data(withJSONObject: credentials, options: [.sortedKeys]) else { return nil }
        return (String(title.prefix(200)), String(decoding: json, as: UTF8.self))
    }

    private func saveMethod(_ version: Int?) {
        guard version == self.version, case let .new(title, data, _)? = method else { return }
        set(.new(title: title, data: data, saves: true))
    }

    // MARK: - Paying

    /// Bots whose provider's notice was accepted, until the app quits.
    private static var accepted: Set<Int64> = []

    private func prepare(_ event: String, _ call: LoomCall) {
        guard let method else { return call.send(event, [.string("unavailable")]) }
        guard case .saved(_, let title) = method else { return checkLiability(event, call) }
        Task { @MainActor [self] in
            let state = try? await desk.account.client.request(TDObject("getTemporaryPasswordState"))
            // Long enough to read the card and click.
            if state?.bool("has_password") == true, state?.int("valid_for") ?? 0 > 30 { checkLiability(event, call) } else { call.send(event, [.string("password"), .string(title)]) }
        }
    }

    private func password(_ event: String, _ title: String, _ text: String, _ call: LoomCall) {
        var form = ModalForm(title: title, sections: [.init(footer: text, rows: [.text("password", placeholder: strings("TwoStepAuth.EnterPasswordPassword"), limit: 256, secure: true)])], ok: desk.text("Continue", "Continue"))
        form.check = { [self] values in
            guard !values.text("password").isEmpty else { return .init("password") }
            do {
                _ = try await desk.account.client.request(TDObject("createTemporaryPassword", ["password": values.text("password"), "valid_for": 300]))
                return nil
            } catch {
                let message = (error as? TDError)?.message ?? ""
                return .init("password", message.contains("PASSWORD_HASH_INVALID") ? desk.text("WrongPassword", "Wrong password.") : message)
            }
        }
        desk.modals.openForm(form) { [self] values in
            if values == nil { call.send(event, [.string("retry")]) } else { checkLiability(event, call) }
        }
    }

    private func checkLiability(_ event: String, _ call: LoomCall) {
        let provider = type.int("payment_provider_user_id") ?? 0
        if seller == 0 || provider == 0 || Self.accepted.contains(seller) { return call.send(event, [.string("ready")]) }
        call.send(event, [.string("liability"), .string(merchant), .string(stars.name(provider))])
    }

    private func total(tip: Int64) -> Int64 { (invoice.objects("price_parts") + (shipping?.objects("price_parts") ?? [])).reduce(tip) { $0 + ($1.int("amount") ?? 0) } }

    static func credentials(_ method: Method) -> [String: Any] {
        switch method {
        case .saved(let id, _): return ["@type": "inputCredentialsSaved", "saved_credentials_id": id]
        case .new(_, let data, let saves): return ["@type": "inputCredentialsNew", "data": data, "allow_save": saves]
        }
    }

    /// Opens the payment card with the total; only its click sends anything.
    private func submit(_ event: String, tip typed: Int64, accepts: Bool, _ call: LoomCall) {
        guard let method, !isPaying else { return call.send(event, [.string("retry")]) }
        if accepts { Self.accepted.insert(seller) }
        let tip = min(max(0, typed), invoice.int("max_tip_amount") ?? 0), title = product.string("title") ?? ""
        let request = TDObject("sendPaymentForm", ["input_invoice": input, "payment_form_id": form["id"] ?? "0", "order_info_id": validated?.string("order_info_id") ?? "", "shipping_option_id": shipping?.string("id") ?? "",
                                                   "credentials": Self.credentials(method), "tip_amount": tip])
        var order = PaymentOrder(key: Invoices.key(input), price: .money(total(tip: tip), currency), recipient: seller, title: strings("Checkout.Title"), text: desk.text("Checkout", "Pay for **%1$@** with %2$@?"),
                                 values: [title, method.title], button: strings("Checkout.PayPrice"), done: "", request: { _ in request })
        if seller == 0 { order.recipientName = merchant; order.picture = stars.avatars.name(title: merchant, accent: 5, photo: nil, size: 80) }
        if let photo = product.object("photo") { order.art = .photo(photo) }
        if invoice.bool("is_test") { order.terms = desk.text("Test", "This is a test invoice.") }
        order.isSingle = true
        order.isPaid = { $0.bool("success") }
        var isStale = false
        let client = desk.account.client, key = order.key
        order.perform = { [self] _, answer in
            client.pay(request) { [self] result in
                isStale = PaymentDesk.isStale(result)
                guard result.type == "paymentResult", !result.bool("success"), let url = result.string("verification_url")?.nonEmpty else { return answer(result) }
                // The user was told already that nobody knows; without the bank's page nothing is taken.
                guard !desk.unsettled.contains(key) else { return answer(TDObject("error", ["code": 400, "message": desk.text("Unverified", "The bank's confirmation came too late. Nothing was paid.")])) }
                answer(TDObject(PaymentCard.held))
                verify(url) { answer($0 ? TDObject("paymentResult", ["success": true, "verification_url": ""]) : TDObject("error", ["code": 500, "message": "Not verified"])) }
            }
        }
        order.onPaid = { [desk] _ in desk.changed() }
        isPaying = true
        desk.begin(order) { [self] outcome in
            isPaying = false
            // An identifier from a page is good for one try.
            if outcome != .cancelled, case .new = method { set(nil) }
            guard let modal, !modal.closing else { return finish(outcome.status) }
            switch outcome {
            case .paid: call.send(event, [.string("paid")])
            case .cancelled: call.send(event, [.string("retry")])
            case .unknown: modal.finish(.string(Invoices.Status.pending.rawValue))
            case .refused(let words):
                guard isStale else { return call.send(event, [.string("failed"), .string(""), .string(words)]) }
                // Another form now, perhaps with other prices: the page shows them, and its button is another click.
                call.send(event, [.string("retry")])
                Task { @MainActor [self] in await reload() }
            }
        }
    }

    @MainActor
    private func reload() async {
        guard let next = try? await invoices.form(input), next.object("type")?.type == "paymentFormTypeRegular" else { modal?.finish(.string(Invoices.Status.failed.rawValue)); return }
        take(next)
        validated = nil
        stars.setNeedsUpdate()
        await validateSaved()
    }

    /// The bank's confirmation in the provider's page; it ends at Telegram's own address, as on the Mac.
    private func verify(_ url: String, _ done: @escaping (Bool) -> Void) {
        guard url.lowercased().hasPrefix("https://"), let page = window("Checkout.WebConfirmation.Title") else { return done(false) }
        var isOver = false
        let end = { [weak self, weak page] (ok: Bool) in
            guard !isOver else { return }
            isOver = true
            if let page, self?.page === page { self?.page = nil }
            page?.close()
            self?.invoices.showMain()
            done(ok)
        }
        page.onClosed = { end(false) }
        page.onAddress = { address in
            guard address != url, let parts = URLComponents(string: address), parts.scheme == "https", ["t.me", "telegram.me"].contains(parts.host?.lowercased() ?? "") else { return }
            end(true)
        }
        page.load(url)
    }
}

extension Invoices {
    /// The checkout and the receipts of what is paid in money.
    public func installCheckout() {
        openCheckout = { [weak self] form, input, done in
            guard let self else { return done(.failed) }
            Checkout(self, form: form, input: input, done: done).open()
        }
        openReceipt = { [weak self] chat, message in self?.receipt(chat, message) }
    }

    /// getPaymentReceipt: the Mac's page for money, a transaction's for Stars.
    func receipt(_ chat: Int64, _ message: Int64) {
        account.client.send(TDObject("getPaymentReceipt", ["chat_id": chat, "message_id": message])) { [weak self] receipt in
            guard let self else { return }
            guard receipt.type == "paymentReceipt", let type = receipt.object("type"), let product = receipt.object("product_info") else {
                if receipt.int("code") != 406 { self.desk.modals.toast(receipt.string("message") ?? self.strings("UnknownError")) }
                return
            }
            let seller = receipt.int("seller_bot_user_id") ?? 0
            self.desk.stars.need([seller].filter { $0 != 0 })
            if type.type == "paymentReceiptTypeStars" {
                let count = type.int("star_count") ?? 0
                self.desk.stars.open(StarDeal(stars: TDObject("starTransaction", [
                    "id": type.string("transaction_id") ?? "", "star_amount": ["@type": "starAmount", "star_count": -count, "nanostar_count": 0] as [String: Any], "is_refund": false, "date": receipt.int("date") ?? 0,
                    "type": ["@type": "starTransactionTypeBotInvoicePurchase", "user_id": seller, "product_info": product.fields] as [String: Any]])))
                return
            }
            self.desk.stars.open("payments.receipt", libraries: ["paymentsReceipt"]) { [weak self] libraries in
                guard let self else { return }
                self.desk.stars.source(libraries, "paymentsReceipt.state") { [weak self] _ in self?.record(receipt, type, product, seller) ?? .null }
                libraries.implementSource("paymentsReceipt.preview") { args, _, emit in
                    emit(.list((args.first?.asList ?? []).map { PayText.links($0.text) }))
                    return {}
                }
                libraries.implement("paymentsReceipt.formatPhone") { args in .string(ChatHistoryLibrary.formatPhone((args.first?.text ?? "").filter(\.isNumber))) }
                self.desk.stars.action(libraries, "paymentsReceipt.openLink") { stars, args, _ in stars.openURL(args.first?.text ?? "") }
            }
        }
    }

    private func record(_ receipt: TDObject, _ type: TDObject, _ product: TDObject, _ seller: Int64) -> Value {
        let invoice = type.object("invoice") ?? TDObject(""), info = type.object("order_info"), tip = type.int("tip_amount") ?? 0
        func prices(_ list: [TDObject]) -> Value { .list(list.map { .record(["label": .string($0.string("label") ?? ""), "amount": .int(Int($0.int("amount") ?? 0))]) }) }
        func text(_ field: String) -> Value { .text(info?.string(field)) }
        return .record([
            "title": .string(product.string("title") ?? ""), "description": .string(product.object("description")?.string("text") ?? ""), "botTitle": .string(seller == 0 ? "Telegram" : desk.stars.name(seller)), "photo": desk.stars.photoRecord(product.object("photo")),
            "receipt": .record([
                "currency": .string(invoice.string("currency") ?? "USD"), "prices": prices(invoice.objects("price_parts")), "tip": tip > 0 ? .int(Int(tip)) : .null, "credentialsTitle": .string(type.string("credentials_title") ?? ""),
                "shipping": type.object("shipping_option").map { .record(["title": .string($0.string("title") ?? ""), "prices": prices($0.objects("price_parts"))]) } ?? .null,
                "requested": .record(["address": .bool(invoice.bool("need_shipping_address")), "name": .bool(invoice.bool("need_name")), "email": .bool(invoice.bool("need_email_address")), "phone": .bool(invoice.bool("need_phone_number"))]),
                "info": .record(["address": info?.object("shipping_address").map(Checkout.address) ?? .null, "name": text("name"), "email": text("email_address"), "phone": text("phone_number")]),
            ]),
        ])
    }
}
