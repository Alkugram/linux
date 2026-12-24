@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
import LoomUI
@testable import TDClient
import XCTest

/// Invoices in money against a scripted server and an invented provider. No test here reaches Telegram or a provider.
@MainActor
final class CheckoutTests: PaymentTestCase {
    final class Page: PaymentPage {
        var onEvent: ((String, String) -> Void)?
        var onAddress: ((String) -> Void)?
        var onClosed: (() -> Void)?
        var addresses: [String] = [], isClosed = false
        func load(_ url: String) { addresses.append(url) }
        func close() { isClosed = true }
        func submit(_ title: String = "Card *1", _ credentials: String = #"{"type":"x","id":"tok"}"#) { onEvent?("payment_form_submit", #"{"title":"\#(title)","credentials":\#(credentials)}"#) }
    }

    var invoices: Invoices!
    var pages: [Page] = []
    var statuses: [Invoices.Status] = []
    var forms = 0
    /// Changes the form the server gives.
    var change: (inout [String: Any]) -> Void = { _ in }
    var hasPassword = true

    override func setUp() async throws {
        try await super.setUp()
        invoices = Invoices(desk: desk)
        invoices.installCheckout()
        invoices.makePage = { [unowned self] _ in let page = Page(); pages.append(page); return page }
        server.on("getPaymentForm") { [unowned self] _ in
            forms += 1
            var type: [String: Any] = [
                "@type": "paymentFormTypeRegular", "payment_provider_user_id": 0, "payment_provider": ["@type": "paymentProviderOther", "url": "https://pay.example/card"] as [String: Any], "additional_payment_options": [Any](),
                "saved_order_info": NSNull(), "saved_credentials": [Any](), "can_save_credentials": false, "need_password": false, "invoice": invoice()]
            change(&type)
            return TDObject("paymentForm", ["id": "\(500 + forms)", "type": type, "seller_bot_user_id": 2006, "product_info": ["@type": "productInfo", "title": "Yarn", "description": ["@type": "formattedText", "text": "Blue", "entities": [Any]()] as [String: Any]] as [String: Any]])
        }
        server.on("sendPaymentForm") { _ in TDObject("paymentResult", ["success": true, "verification_url": ""]) }
        server.on("getTemporaryPasswordState") { [unowned self] _ in TDObject("temporaryPasswordState", ["has_password": hasPassword, "valid_for": hasPassword ? 200 : 0]) }
    }

    func invoice(_ more: [String: Any] = [:]) -> [String: Any] {
        ["@type": "invoice", "currency": "USD", "price_parts": [["@type": "labeledPricePart", "label": "Yarn", "amount": 1000] as [String: Any]], "subscription_period": 0, "max_tip_amount": 0, "suggested_tip_amounts": [Any](),
         "recurring_payment_terms_of_service_url": "", "terms_of_service_url": "", "is_test": false, "need_name": false, "need_phone_number": false, "need_email_address": false, "need_shipping_address": false,
         "send_phone_number_to_provider": false, "send_email_address_to_provider": false, "is_flexible": false].merging(more) { $1 }
    }

    var checkout: Modal? { stars.modals.stack.last { $0.document == "payments.checkout" && !$0.closing } }
    func top(_ document: String) -> Modal? { stars.modals.stack.last { $0.document == document && !$0.closing } }
    func primary() { _ = checkout?.view.runtime.handle("primary") }
    func start(_ name: String = "x") async {
        invoices.open(name: name) { [unowned self] in statuses.append($0) }
        await wait("the checkout") { checkout != nil }
        await pause()
    }
    /// Gives a new card by the provider's page, then the button: the payment card is there.
    func toCard() async {
        let before = pages.count
        primary()
        await wait("the provider's page") { pages.count > before }
        pages.last?.submit()
        await pause()
        primary()
        await wait("the payment card") { isOpen }
    }
    var sent: [TDObject] { server.requests("sendPaymentForm") }

    func testANewCardByTheProvidersPagePaysOnce() async throws {
        await start()
        await toCard()
        XCTAssertEqual(pages.first?.addresses, ["https://pay.example/card"])
        XCTAssertEqual(pages.first?.isClosed, true)
        XCTAssertEqual(card("number"), "$10.00")
        XCTAssertEqual(card("recipient"), stars.name(2006))
        XCTAssertEqual(card("label"), "Pay $10.00")
        XCTAssertEqual(card("text"), "Pay for Yarn with Card *1?")
        // Neither Return nor the click that opened it.
        _ = stars.modals.key(36)
        desk.open?.press()
        await pause()
        XCTAssertEqual(sent.count, 0)
        let open = desk.open
        press(open); press(open)
        await wait("paid") { !statuses.isEmpty }
        press(open)
        await pause()
        XCTAssertEqual(statuses, [.paid])
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.json(), TDObject("sendPaymentForm", [
            "input_invoice": ["@type": "inputInvoiceName", "name": "x"] as [String: Any], "payment_form_id": "501", "order_info_id": "", "shipping_option_id": "",
            "credentials": ["@type": "inputCredentialsNew", "data": #"{"id":"tok","type":"x"}"#, "allow_save": false] as [String: Any], "tip_amount": 0]).json())
        XCTAssertNil(checkout)
    }

    /// Return on the checkout does nothing at all.
    func testReturnDoesNotGoOn() async {
        await start()
        _ = stars.modals.key(36)
        await pause()
        XCTAssertTrue(pages.isEmpty)
        XCTAssertFalse(isOpen)
    }

    func testOrderShippingAndTip() async throws {
        change = { [unowned self] in
            $0["invoice"] = invoice(["need_shipping_address": true, "need_name": true, "is_flexible": true, "max_tip_amount": 500, "suggested_tip_amounts": [100, 300]])
            $0["saved_credentials"] = [["@type": "savedCredentials", "id": "c1", "title": "Visa *4242"] as [String: Any]]
        }
        func option(_ id: String, _ amount: Int) -> [String: Any] { ["@type": "shippingOption", "id": id, "title": id, "price_parts": [["@type": "labeledPricePart", "label": id, "amount": amount] as [String: Any]]] }
        server.on("getCountries") { _ in TDObject("countries", ["countries": [["@type": "countryInfo", "country_code": "NO", "name": "Norway", "english_name": "Norway", "is_hidden": false, "calling_codes": ["47"]] as [String: Any]]]) }
        server.fail("validateOrderInfo", "ADDRESS_POSTCODE_INVALID")
        await start()
        primary()
        await wait("the order's form") { top("payments.shippinginfo") != nil }
        let form = try XCTUnwrap(top("payments.shippinginfo")), runtime = form.view.runtime
        await wait("countries") { runtime.value(of: "countries")?.asList?.count == 1 }
        for (field, text) in ["address1": "Wool 5", "city": "Bergen", "country": "NO", "postcode": "50", "name": "Alex"] { runtime.set(field, .string(text)) }
        _ = runtime.handle("primary")
        await wait("asked") { server.requests("validateOrderInfo").count == 1 }
        await pause()
        XCTAssertNotNil(top("payments.shippinginfo"), "a wrong postcode keeps the form open")
        server.on("validateOrderInfo") { _ in TDObject("validatedOrderInfo", ["order_info_id": "ord", "shipping_options": [option("post", 450), option("fast", 900)]]) }
        runtime.set("postcode", .string("5003"))
        runtime.set("request", .null)
        _ = runtime.handle("primary")
        await wait("taken") { top("payments.shippinginfo") == nil }
        let asked = server.requests("validateOrderInfo")
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(asked.last?.json(), TDObject("validateOrderInfo", ["input_invoice": ["@type": "inputInvoiceName", "name": "x"] as [String: Any], "allow_save": true, "order_info": [
            "@type": "orderInfo", "name": "Alex", "phone_number": "", "email_address": "",
            "shipping_address": ["@type": "address", "country_code": "NO", "state": "", "city": "Bergen", "street_line1": "Wool 5", "street_line2": "", "postal_code": "5003"] as [String: Any]] as [String: Any]]).json())
        await pause()
        primary()
        await wait("shipping") { top("payments.shippingmethod") != nil }
        top("payments.shippingmethod")?.finish(.int(0))
        await pause()
        _ = checkout?.view.runtime.handle("chooseTip", [.int(300)])
        primary()
        await wait("the card") { isOpen }
        XCTAssertEqual(card("number"), "$17.50")
        press()
        await wait("paid") { !statuses.isEmpty }
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.string("order_info_id"), "ord")
        XCTAssertEqual(sent.first?.string("shipping_option_id"), "post")
        XCTAssertEqual(sent.first?.int("tip_amount"), 300)
        XCTAssertEqual(sent.first?.object("credentials")?.string("saved_credentials_id"), "c1")
    }

    func testASavedCardNeedsTheTemporaryPassword() async throws {
        hasPassword = false
        change = { $0["saved_credentials"] = [["@type": "savedCredentials", "id": "c1", "title": "Visa *4242"] as [String: Any]] }
        server.fail("createTemporaryPassword", "PASSWORD_HASH_INVALID")
        await start()
        primary()
        await wait("the password") { top("alkugram.modal.form") != nil }
        let form = try XCTUnwrap(top("alkugram.modal.form"))
        form.view.runtime.set("t0", .string("wrong"))
        form.press()
        await wait("refused") { server.requests("createTemporaryPassword").count == 1 }
        await pause()
        XCTAssertNotNil(top("alkugram.modal.form"))
        XCTAssertFalse(isOpen)
        server.on("createTemporaryPassword") { _ in TDObject("temporaryPasswordState", ["has_password": true, "valid_for": 300]) }
        form.view.runtime.set("t0", .string("right"))
        form.press()
        await wait("the card") { isOpen }
        XCTAssertEqual(server.requests("createTemporaryPassword").last?.json(), TDObject("createTemporaryPassword", ["password": "right", "valid_for": 300]).json())
        XCTAssertEqual(sent.count, 0, "the password alone pays nothing")
        press()
        await wait("paid") { statuses == [.paid] }
        XCTAssertEqual(sent.count, 1)
    }

    func testCancelledInEveryPlace() async {
        await start()
        checkout?.finish(.string("cancelled"))
        await wait("closed") { statuses == [.cancelled] }
        // The payment card closed: the checkout stays.
        await start()
        await toCard()
        desk.open?.modal?.finish(nil)
        await pause()
        XCTAssertNotNil(checkout)
        XCTAssertEqual(statuses.count, 1)
        checkout?.finish(.string("cancelled"))
        await wait("closed") { statuses == [.cancelled, .cancelled] }
        XCTAssertEqual(sent.count, 0)
    }

    func testRefused() async {
        server.fail("sendPaymentForm", "BOT_PRECHECKOUT_FAILED")
        await start()
        await toCard()
        press()
        await wait("refused") { statuses == [.failed] }
        await pause()
        XCTAssertEqual(sent.count, 1)
    }

    func testAnotherPriceWaitsForAnotherClick() async {
        server.fail("sendPaymentForm", "FORM_EXPIRED")
        await start()
        await toCard()
        change = { [unowned self] in $0["invoice"] = invoice(["price_parts": [["@type": "labeledPricePart", "label": "Yarn", "amount": 1200] as [String: Any]]]) }
        press()
        await wait("asked again") { forms == 2 }
        await pause()
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(statuses.isEmpty)
        XCTAssertFalse(isOpen)
        server.on("sendPaymentForm") { _ in TDObject("paymentResult", ["success": true, "verification_url": ""]) }
        await toCard()
        XCTAssertEqual(card("number"), "$12.00")
        press()
        await wait("paid") { statuses == [.paid] }
        XCTAssertEqual(sent.map { $0.string("payment_form_id") }, ["501", "502"])
    }

    /// The checkout and its card are closed while the request is out: the answer still counts, and nothing is sent again.
    func testClosedInTheMiddle() async {
        server.hold("sendPaymentForm")
        await start()
        await toCard()
        press()
        await wait("sent") { sent.count == 1 }
        stars.modals.closeAll()
        await pause()
        XCTAssertTrue(statuses.isEmpty)
        server.release("sendPaymentForm", TDObject("paymentResult", ["success": true, "verification_url": ""]))
        await wait("answered") { statuses == [.paid] }
        XCTAssertEqual(sent.count, 1)
    }

    func testNoAnswerIsUnknown() async {
        desk.patience = 0.1
        server.hold("sendPaymentForm")
        await start()
        await toCard()
        press()
        await wait("unknown") { statuses == [.pending] }
        XCTAssertEqual(alert, "Payment Not Confirmed")
        await pause()
        XCTAssertEqual(sent.count, 1)
        XCTAssertNil(checkout)
    }

    func testTheBanksPage() async {
        server.on("sendPaymentForm") { _ in TDObject("paymentResult", ["success": false, "verification_url": "https://bank.example/c"]) }
        desk.patience = 0.2
        await start()
        await toCard()
        press()
        await wait("the bank") { pages.count == 2 }
        XCTAssertEqual(pages[1].addresses, ["https://bank.example/c"])
        for address in ["https://bank.example/c", "https://bank.example/t.me", "https://t.me.example/x", "http://t.me/x"] { pages[1].onAddress?(address) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(statuses.isEmpty, "the user takes the time they need")
        pages[1].onAddress?("https://t.me/bot")
        await wait("paid") { statuses == [.paid] }
        XCTAssertTrue(pages[1].isClosed)
        XCTAssertEqual(sent.count, 1)
    }

    /// Nobody knows whether the bank went on.
    func testTheBanksPageClosed() async {
        server.on("sendPaymentForm") { _ in TDObject("paymentResult", ["success": false, "verification_url": "https://bank.example/c"]) }
        await start()
        await toCard()
        press()
        await wait("the bank") { pages.count == 2 }
        pages[1].onClosed?()
        await wait("unknown") { statuses == [.pending] }
        XCTAssertEqual(sent.count, 1)
    }

    /// No card form of our own, and no page that is not https.
    func testAProviderWithoutAPage() async {
        change = { $0["payment_provider"] = ["@type": "paymentProviderStripe", "publishable_key": "k", "need_country": false, "need_postal_code": false, "need_cardholder_name": false] as [String: Any] }
        await start()
        primary()
        await wait("said") { stars.modals.stack.count == 2 }
        XCTAssertTrue(pages.isEmpty)
        stars.modals.stack.last?.finish(nil)
        checkout?.finish(.string("cancelled"))
        change = { $0["payment_provider"] = ["@type": "paymentProviderOther", "url": "http://pay.example"] as [String: Any] }
        await start()
        primary()
        await pause()
        XCTAssertTrue(pages.isEmpty)
    }

    func testAnotherWayToPay() async {
        change = { $0["additional_payment_options"] = [["@type": "paymentOption", "title": "Loom Pay", "url": "https://loom.example/p"] as [String: Any]] }
        await start()
        primary()
        await wait("the ways") { top("payments.selectmethod") != nil }
        _ = top("payments.selectmethod")?.view.runtime.handle("open", [.int(0)])
        await wait("its page") { pages.first?.addresses == ["https://loom.example/p"] }
        XCTAssertNil(top("payments.selectmethod"))
    }

    func testWhatAPageMaySay() {
        XCTAssertNil(Checkout.submitted("x"))
        XCTAssertNil(Checkout.submitted(#"{"title":"a","credentials":"b"}"#))
        XCTAssertNil(Checkout.submitted(#"{"title":"a","credentials":{"a":"\#(String(repeating: "x", count: 300_000))"}}"#))
        XCTAssertEqual(Checkout.submitted(#"{"title":"a","credentials":{"b":1,"a":"/"}}"#)?.title, "a")
    }

    func testNothingOfACardIsLogged() {
        let request = TDObject("sendPaymentForm", ["credentials": ["@type": "inputCredentialsNew", "data": "SECRET", "allow_save": false] as [String: Any]])
        XCTAssertFalse("\(request)".contains("SECRET"))
        XCTAssertFalse("\(TDObject("createTemporaryPassword", ["password": "SECRET", "valid_for": 60]))".contains("SECRET"))
        XCTAssertFalse("\(TDObject("paymentResult", ["success": false, "verification_url": "https://SECRET"]))".contains("SECRET"))
        XCTAssertTrue(request.json().contains("SECRET"), "TDLib gets it")
    }

    // MARK: - Stars, Premium, receipts

    func testBuyingStars() async {
        let shop = StarShop(desk: desk) { [unowned self] in invoices }
        server.on("getStarPaymentOptions") { _ in TDObject("starPaymentOptions", ["options": [(100, 199), (1000, 1999)].map { ["@type": "starPaymentOption", "currency": "USD", "amount": $0.1, "star_count": $0.0, "store_product_id": "", "is_additional": false] as [String: Any] }]) }
        shop.open(needed: 1500)
        await wait("the packages") { state(top("stars.list"), "data", "options")?.asList?.count == 1 }
        XCTAssertEqual(state(top("stars.list"), "data", "requested")?.asInt, 1500)
        shop.buy("1000")
        await wait("the checkout") { checkout != nil }
        XCTAssertEqual(server.requests("getPaymentForm").last?.object("input_invoice")?.object("purpose")?.json(),
                       TDObject("telegramPaymentPurposeStars", ["currency": "USD", "amount": 1999, "star_count": 1000, "chat_id": 0]).json())
        await pause()
        await toCard()
        press()
        await wait("bought") { sent.count == 1 }
        await wait("closed") { top("stars.list") == nil }
    }

    func testPremiumByTelegramsLink() async {
        let shop = StarShop(desk: desk) { [unowned self] in invoices }
        var links: [String] = []
        shop.openLink = { links.append($0.type) }
        func option(_ months: Int, _ link: Any) -> [String: Any] { ["payment_option": ["@type": "premiumPaymentOption", "month_count": months, "payment_link": link] as [String: Any]] }
        stars.premium = TDObject("premiumState", ["payment_options": [option(1, ["@type": "internalLinkTypeInvoice", "invoice_name": "p"] as [String: Any]), option(12, NSNull())]])
        shop.premium(months: 1)
        XCTAssertEqual(links, ["internalLinkTypeInvoice"])
        shop.premium(months: 12)
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(stars.modals.stack.count, 1, "said plainly")
    }

    func testReceipt() async {
        server.on("getPaymentReceipt") { [unowned self] _ in
            TDObject("paymentReceipt", ["date": 5, "seller_bot_user_id": 2006, "product_info": ["@type": "productInfo", "title": "Yarn", "description": ["@type": "formattedText", "text": "Blue", "entities": [Any]()] as [String: Any]] as [String: Any],
                                        "type": ["@type": "paymentReceiptTypeRegular", "payment_provider_user_id": 0, "invoice": invoice(), "credentials_title": "Visa *1", "tip_amount": 5] as [String: Any]])
        }
        invoices.openReceipt?(7, 8)
        await wait("the receipt") { top("payments.receipt") != nil }
        XCTAssertEqual(server.requests("getPaymentReceipt").first?.json(), TDObject("getPaymentReceipt", ["chat_id": 7, "message_id": 8]).json())
        guard case .record(let receipt)? = state(top("payments.receipt"), "data", "receipt") else { return XCTFail("no receipt") }
        XCTAssertEqual(receipt["credentialsTitle"]?.asString, "Visa *1")
        XCTAssertEqual(receipt["tip"]?.asInt, 5)
    }
}
