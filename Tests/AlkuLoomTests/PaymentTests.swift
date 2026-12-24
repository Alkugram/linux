@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
@testable import TDClient
import XCTest

/// The payment desk against a scripted server: what is sent, how often, and what is said. No test here reaches Telegram.
@MainActor
class PaymentTestCase: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var stars: StarsLibrary!
    var desk: PaymentDesk!
    var time = 100.0
    var balance: Int64 = 1000
    var topUps: [Int64] = []

    override func setUp() async throws {
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("pay-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        server.on("getStarTransactions") { [unowned self] _ in
            TDObject("starTransactions", ["star_amount": ["@type": "starAmount", "star_count": balance, "nanostar_count": 0] as [String: Any], "transactions": [Any](), "next_offset": ""])
        }
        let palette = try XCTUnwrap(Palette.builtIn("day")), emoji = CustomEmoji(account: account, palette: palette)
        let strings = Strings(language: "en"), theme = AppTheme(palette: palette, scale: 1).loomTheme
        let modals = ModalHost(strings: strings) { name, libraries in
            var context = LoomUIContext(theme: theme, localize: { strings($0) })
            context.libraries = libraries
            let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: theme, environment: AppEnvironment(strings: strings), frame: .zero, native: context, trust: .app)
            view.install(libraries: libraries)
            return view
        }
        modals.view.frame = CGRect(x: 0, y: 0, width: 900, height: 800)
        stars = StarsLibrary(account: account, strings: modals.strings, modals: modals, avatars: Avatars(account: account, palette: palette, scale: 1), emoji: emoji,
                             art: GiftArt(emoji: emoji, icons: IconStore(palette: palette, scale: 1), scale: 1), palette: { palette })
        desk = PaymentDesk(stars: stars)
        desk.clock = { [unowned self] in time }
        desk.topUp = { [unowned self] _, missing in topUps.append(missing) }
        stars.start()
        await wait("the balance") { stars.stars.nanos != nil }
    }

    override func tearDown() async throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for sent in server.requests { XCTAssertEqual(schema.problems(sent), [], sent.type) }
    }

    func wait(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }
    func pause() async { try? await Task.sleep(nanoseconds: 60_000_000) }

    /// The button, after the card has been there for a while.
    func press(_ card: PaymentCard? = nil) {
        time += 1
        (card ?? desk.open)?.press()
    }
    func card(_ field: String) -> String {
        guard case .record(let fields)? = desk.open?.record else { return "" }
        if let text = fields[field]?.asString { return text }
        return StarsFormat.plain(fields[field]?.asList ?? [])
    }
    /// A field of a record in an open page's state.
    func state(_ modal: Modal?, _ name: String, _ field: String) -> Value? {
        guard case .record(let fields)? = modal?.view.runtime.value(of: name) else { return nil }
        return fields[field]
    }
    var isOpen: Bool { stars.modals.stack.contains { $0.document == "alkugram.pay" } }
    var alert: String? { stars.modals.stack.last { $0.document == "alkugram.modal.alert" }?.view.runtime.value(of: "title")?.asString }

    /// A simple order: 100 Stars to a bot.
    func order(_ price: Int64 = 100, key: String = "a") -> PaymentOrder {
        PaymentOrder(key: key, price: .stars(price), recipient: 2006, title: "Buy", text: "Buy **%@**?", values: ["a **hat**"], button: "Pay %@", done: "Bought") { price in
            TDObject("sendGift", ["gift_id": "5", "owner_id": Account.sender(2006), "text": ["@type": "formattedText", "text": "", "entities": [Any]()] as [String: Any], "is_private": false, "pay_for_upgrade": price.amount > 100])
        }
    }
}

final class PaymentDeskTests: PaymentTestCase {
    func testNothingIsSentWithoutTheDesk() async {
        var answers: [TDObject] = []
        for request in [order().request(.stars(1)), TDObject("transferGift", ["star_count": 5]), TDObject("sendMessage", ["options": ["paid_message_star_count": 3] as [String: Any]]),
                        TDObject("addOffer", ["options": ["suggested_post_info": ["price": ["@type": "suggestedPostPriceStar", "star_count": 5] as [String: Any]] as [String: Any]] as [String: Any]]),
                        TDObject("editStarSubscription", ["subscription_id": "a", "is_canceled": false])] {
            account.client.send(request) { answers.append($0) }
        }
        await wait("answers") { answers.count == 5 }
        XCTAssertTrue(answers.allSatisfy { $0.int("code") == 403 })
        XCTAssertEqual(server.requests.map(\.type).filter { $0 != "getStarTransactions" && $0 != "getTonTransactions" }, [])
        // What costs nothing goes as before.
        XCTAssertFalse(TDSpending.spends(TDObject("transferGift", ["star_count": 0])))
        XCTAssertFalse(TDSpending.spends(TDObject("setChatPaidMessageStarCount", ["paid_message_star_count": 5])))
    }

    /// A client of a shot has no way to pay.
    func testSpendingIsOffUntilTheAppSaysSo() async {
        account.setRunMode(shot: true, demo: false)
        XCTAssertFalse(account.client.spendsForReal)
        account.setRunMode(shot: false, demo: true)
        XCTAssertFalse(account.client.spendsForReal)
    }

    func testTheCardSaysEverythingAndPaysOnce() async throws {
        var outcomes: [PaymentOutcome] = []
        desk.begin(order()) { outcomes.append($0) }
        XCTAssertEqual(card("number"), "100")
        XCTAssertEqual(card("recipient"), stars.name(2006))
        XCTAssertFalse(card("recipient").isEmpty)
        XCTAssertEqual(card("balance"), "1000")
        XCTAssertEqual(card("text"), "Buy a **hat**?", "a value is only text")
        XCTAssertEqual(card("label"), "Pay 100 Stars")
        // The click that opened it, and Return.
        desk.open?.press()
        time += 1
        XCTAssertEqual(stars.modals.key(36), true)
        desk.open?.modal?.press()
        await pause()
        XCTAssertEqual(server.requests("sendGift").count, 0)
        let card = desk.open
        card?.press(); card?.press(); press(card)
        await wait("paid") { !outcomes.isEmpty }
        card?.press()
        await pause()
        XCTAssertEqual(outcomes, [.paid])
        XCTAssertEqual(server.requests("sendGift").count, 1)
        XCTAssertFalse(isOpen)
    }

    func testADoubleClickOpensOneCard() async {
        desk.begin(order()); desk.begin(order())
        XCTAssertEqual(stars.modals.stack.count, 1)
    }

    func testCancelled() async {
        var outcomes: [PaymentOutcome] = []
        desk.begin(order()) { outcomes.append($0) }
        XCTAssertEqual(stars.modals.key(53), true)
        await wait("closed") { !outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.cancelled])
        XCTAssertEqual(server.requests("sendGift").count, 0)
    }

    func testRefusedStaysOpenForAnotherTry() async {
        var outcomes: [PaymentOutcome] = []
        server.fail("sendGift", "STARGIFT_USAGE_LIMITED")
        desk.begin(order()) { outcomes.append($0) }
        press()
        await wait("refused") { desk.open?.isPaying == false }
        XCTAssertTrue(isOpen)
        XCTAssertEqual(server.requests("sendGift").count, 1, "not again by itself")
        desk.open?.modal?.finish(nil)
        await wait("closed") { !outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.refused("This gift has sold out")])
    }

    func testNotEnough() async {
        desk.begin(order(1500))
        press()
        await pause()
        XCTAssertEqual(topUps, [500])
        XCTAssertEqual(server.requests("sendGift").count, 0)
        // Bought meanwhile: the same card goes on.
        stars.apply(TDObject("updateOwnedStarCount", ["star_amount": ["@type": "starAmount", "star_count": 1500, "nanostar_count": 0] as [String: Any]]))
        press()
        await wait("paid") { server.requests("sendGift").count == 1 }
    }

    func testOffline() async {
        var isOnline = false
        desk.isOnline = { isOnline }
        desk.begin(order())
        press()
        await pause()
        XCTAssertEqual(server.requests("sendGift").count, 0)
        XCTAssertTrue(isOpen)
        isOnline = true
        press()
        await wait("paid") { server.requests("sendGift").count == 1 }
    }

    /// No answer: said so, never sent again, and asked about before another try. A late answer settles it.
    func testUnknownOutcome() async {
        var outcomes: [PaymentOutcome] = [], paid = 0
        desk.patience = 0.1
        server.hold("sendGift")
        var order = order()
        order.onPaid = { _ in paid += 1 }
        desk.begin(order) { outcomes.append($0) }
        press()
        await wait("given up waiting") { !outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.unknown])
        XCTAssertEqual(alert, "Payment Not Confirmed")
        XCTAssertFalse(isOpen)
        await pause()
        XCTAssertEqual(server.requests("sendGift").count, 1)
        stars.modals.closeAll()
        XCTAssertNil(desk.begin(order))
        XCTAssertEqual(alert, "Payment Not Confirmed")
        XCTAssertFalse(isOpen)
        stars.modals.closeAll()
        server.release("sendGift", TDObject("ok"))
        await wait("the late answer") { paid == 1 }
        XCTAssertEqual(outcomes, [.unknown])
        XCTAssertNotNil(desk.begin(order), "settled")
        XCTAssertEqual(server.requests("sendGift").count, 1)
    }

    func testAnErrorThatSaysNothingIsUnknown() async {
        var outcomes: [PaymentOutcome] = []
        server.fail("sendGift", "Request aborted", code: 500)
        desk.begin(order()) { outcomes.append($0) }
        press()
        await wait("unknown") { !outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.unknown])
    }

    /// The window closed after the click: the payment goes on once, and its end is known.
    func testClosedInTheMiddle() async {
        var outcomes: [PaymentOutcome] = []
        server.hold("sendGift")
        desk.begin(order()) { outcomes.append($0) }
        press()
        stars.modals.closeAll()
        await pause()
        XCTAssertEqual(outcomes, [])
        XCTAssertNil(desk.begin(order()), "already being paid")
        XCTAssertFalse(isOpen)
        server.release("sendGift", TDObject("ok"))
        await wait("paid") { !outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.paid])
        XCTAssertEqual(server.requests("sendGift").count, 1)
    }

    func testFill() {
        XCTAssertEqual(PayText.fill("%1$@ in %2$@ for %3$d, 5%", ["%2$@", "b", "3"]), "%2$@ in b for 3, 5%")
        XCTAssertEqual(PayText.fill("%@ for %d", ["a", "2"]), "a for 2")
        XCTAssertEqual(StarsFormat.plain(PayText.spans("Subscribe to **%@** for **%d** Stars", ["[x](y)", "7"])), "Subscribe to [x](y) for 7 Stars")
    }
}

final class InvoiceTests: PaymentTestCase {
    private var invoices: Invoices!
    private var price: Int64 = 35
    private var form: Int64 = 700

    override func setUp() async throws {
        try await super.setUp()
        invoices = Invoices(desk: desk)
        server.on("getPaymentForm") { [unowned self] _ in
            form += 1
            return TDObject("paymentForm", ["id": "\(form)", "type": ["@type": "paymentFormTypeStars", "star_count": price] as [String: Any], "seller_bot_user_id": 2006, "product_info": DemoPayments.product("Lesson", "Long")])
        }
        server.on("sendPaymentForm", TDObject("paymentResult", ["success": true, "verification_url": ""]))
    }

    func testALink() async throws {
        var ends: [Invoices.Status] = []
        invoices.open(name: "lesson") { ends.append($0) }
        invoices.open(name: "lesson") { ends.append($0) } // the second click of a double one
        await wait("the card") { desk.open != nil }
        XCTAssertEqual(ends, [.cancelled])
        XCTAssertEqual(server.requests("getPaymentForm").count, 1)
        XCTAssertEqual(card("text"), "Do you want to buy \"Lesson\" in \(stars.name(2006)) for 35 Stars?")
        press()
        await wait("paid") { ends.count == 2 }
        XCTAssertEqual(ends.last, .paid)
        let sent = server.requests("sendPaymentForm")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.json(), TDObject("sendPaymentForm", [
            "input_invoice": ["@type": "inputInvoiceName", "name": "lesson"], "payment_form_id": "701", "order_info_id": "", "shipping_option_id": "", "credentials": NSNull(), "tip_amount": 0]).json())
    }

    /// The price changed between the form and the click: the new one is shown and waits for its own click.
    func testPriceChanged() async {
        var ends: [Invoices.Status] = [], answers = 0
        server.on("sendPaymentForm") { _ in
            answers += 1
            return answers == 1 ? TDObject("error", ["code": 400, "message": "FORM_EXPIRED"]) : TDObject("paymentResult", ["success": true, "verification_url": ""])
        }
        invoices.open(name: "lesson") { ends.append($0) }
        await wait("the card") { desk.open != nil }
        price = 50
        press()
        await wait("the new price") { card("number") == "50" }
        XCTAssertEqual(card("note"), "The price has changed from 35 Stars to 50 Stars. Nothing was paid.")
        desk.open?.press() // too soon
        await pause()
        XCTAssertEqual(server.requests("sendPaymentForm").count, 1)
        press()
        await wait("paid") { !ends.isEmpty }
        XCTAssertEqual(server.requests("sendPaymentForm").map { $0.string("payment_form_id") }, ["701", "702"])
    }

    func testNoSuccessIsRefused() async {
        server.on("sendPaymentForm", TDObject("paymentResult", ["success": false, "verification_url": ""]))
        var ends: [Invoices.Status] = []
        invoices.open(name: "lesson") { ends.append($0) }
        await wait("the card") { desk.open != nil }
        press()
        await wait("refused") { desk.open?.isPaying == false }
        stars.modals.closeAll()
        await wait("closed") { !ends.isEmpty }
        XCTAssertEqual(ends, [.failed])
    }

    func testPaidMediaOfAForwardedPost() throws {
        let media: [String: Any] = ["@type": "paidMediaPreview", "width": 10, "height": 10, "duration": 0]
        let raw = TDObject("message", ["id": 9, "chat_id": 2001, "date": 1, "is_outgoing": false, "sender_id": Account.sender(2001),
                                       "forward_info": ["@type": "messageForwardInfo", "date": 1, "origin": ["@type": "messageOriginChannel", "chat_id": 3002, "message_id": 5, "author_signature": ""] as [String: Any]] as [String: Any],
                                       "content": ["@type": "messagePaidMedia", "star_count": 50, "media": [media, media], "caption": ["@type": "formattedText", "text": "", "entities": [Any]()] as [String: Any]] as [String: Any]])
        let message = try XCTUnwrap(HistoryMessage(raw))
        let order = try XCTUnwrap(invoices.order(TDObject("paymentForm", ["id": "1", "seller_bot_user_id": 0, "type": ["@type": "paymentFormTypeStars", "star_count": 50] as [String: Any]]),
                                                 ["@type": "inputInvoiceMessage", "chat_id": 2001, "message_id": 9], message))
        XCTAssertEqual(order.recipient, 3002)
        XCTAssertEqual(StarsFormat.plain(PayText.spans(order.text, order.values)), "Do you want to unlock 2 photos in \(stars.name(3002)) for 50 Stars?")
        XCTAssertEqual(order.request(.stars(50)).object("input_invoice")?.int("message_id"), 9)
    }

    func testSubscriptions() async throws {
        let pricing: [String: Any] = ["@type": "starSubscriptionPricing", "period": 2_592_000, "star_count": 100]
        let order = try XCTUnwrap(invoices.order(TDObject("paymentForm", ["id": "1", "seller_bot_user_id": 2006, "product_info": DemoPayments.product("Pro", ""), "type": ["@type": "paymentFormTypeStarSubscription", "pricing": pricing] as [String: Any]]),
                                                 ["@type": "inputInvoiceName", "name": "pro"], nil))
        XCTAssertEqual(order.button, "Subscribe for %@ / month")
        XCTAssertEqual(order.price, .stars(100))

        var ends: [Bool] = []
        func info(_ form: Any) -> TDObject { TDObject("chatInviteLinkInfo", ["title": "Weekly", "subscription_info": ["@type": "chatInviteLinkSubscriptionInfo", "pricing": pricing, "can_reuse": false, "form_id": form] as [String: Any]]) }
        invoices.subscribe("https://t.me/+a", info("0"), avatar: "") { ends.append($0) }
        XCTAssertEqual(ends, [false], "0: it can't be paid")
        invoices.subscribe("https://t.me/+a", info("88"), avatar: "") { ends.append($0) }
        XCTAssertEqual(card("recipient"), "Weekly")
        XCTAssertEqual(card("text"), "Do you want to subscribe for Weekly for 100 Stars per month?")
        press()
        await wait("paid") { ends.count == 2 }
        XCTAssertEqual(server.requests("sendPaymentForm").map { $0.json() }, [TDObject("sendPaymentForm", [
            "input_invoice": ["@type": "inputInvoiceTelegram", "purpose": ["@type": "telegramPaymentPurposeJoinChat", "invite_link": "https://t.me/+a"] as [String: Any]] as [String: Any],
            "payment_form_id": "88", "order_info_id": "", "shipping_option_id": "", "credentials": NSNull(), "tip_amount": 0]).json()])
    }
}

final class PaidMessageTests: PaymentTestCase {
    private var messages: PaidMessages!
    private var back: [TDObject] = []
    private var price: Int64 = 25

    override func setUp() async throws {
        try await super.setUp()
        messages = PaidMessages(desk: desk)
        messages.onGivenUp = { [unowned self] in back += $1 }
        messages.install()
        var user = try XCTUnwrap(account.store.users[2001]).raw.fields
        user["paid_message_star_count"] = 25
        account.store.apply(TDObject("updateUser", ["user": user]))
        server.on("getUserFullInfo") { [unowned self] _ in TDObject("userFullInfo", ["outgoing_paid_message_star_count": price]) }
        server.on("sendMessage", TDObject("message"))
        server.on("sendMessageAlbum", TDObject("messages"))
    }

    private func text(_ text: String) -> [String: Any] { ["@type": "inputMessageText", "text": ["@type": "formattedText", "text": text, "entities": [Any]()] as [String: Any]] }

    func testMessagesOfOneSendAreOnePayment() async {
        var results = 0
        account.sendText("one", to: 2001) { if case .success = $0 { results += 1 } }
        account.sendAlbum([text("a"), text("b")], to: 2001) { if case .success = $0 { results += 1 } }
        account.sendText("free", to: 2003)
        await wait("the card") { desk.open != nil }
        XCTAssertEqual(server.requests("sendMessage").count, 1, "only the free one")
        XCTAssertEqual(card("number"), "75")
        XCTAssertTrue(card("text").contains("25 Stars") && card("text").contains("3 messages"), card("text"))
        press()
        await wait("sent") { results == 2 }
        XCTAssertEqual(server.requests("sendMessage").last?.object("options")?.int("paid_message_star_count"), 25)
        XCTAssertEqual(server.requests("sendMessageAlbum").map { $0.object("options")?.int("paid_message_star_count") }, [50])
        XCTAssertFalse(isOpen)
    }

    func testGivenUp() async {
        var failure: TDError?
        account.sendText("one", to: 2001) { if case .failure(let error) = $0 { failure = error } }
        await wait("the card") { desk.open != nil }
        stars.modals.closeAll()
        await wait("told") { failure != nil }
        XCTAssertEqual(failure?.code, 406)
        XCTAssertEqual(back.count, 1)
        XCTAssertEqual(server.requests("sendMessage").count, 0)
    }

    func testNothingToPayGoesAtOnce() async {
        price = 0
        account.sendText("one", to: 2001)
        await wait("sent") { server.requests("sendMessage").count == 1 }
        XCTAssertNil(server.requests("sendMessage").first?.object("options"))
        XCTAssertNil(desk.open)
    }

    func testAnUnknownPriceSendsNothing() async {
        server.fail("getUserFullInfo", "no")
        account.sendText("one", to: 2001)
        await wait("given back") { back.count == 1 }
        XCTAssertEqual(server.requests("sendMessage").count, 0)
    }

    func testARefusedMessageClosesTheCard() async {
        server.fail("sendMessage", "Have not enough Telegram Stars")
        var ends = 0
        account.sendText("one", to: 2001) { _ in ends += 1 }
        await wait("the card") { desk.open != nil }
        press()
        await wait("closed") { !isOpen }
        await pause()
        XCTAssertEqual(ends, 1)
        XCTAssertEqual(server.requests("sendMessage").count, 1)
    }

    func testSuggestedPosts() async {
        var options = SendOptions()
        options.suggestedPost = SuggestedPostTerms(stars: 200)
        account.sendText("my post", to: 2003, options: options)
        await wait("the card") { desk.open != nil }
        XCTAssertEqual(card("label"), "Offer 200 Stars")
        press()
        await wait("sent") { server.requests("sendMessage").count == 1 }
        XCTAssertEqual(server.requests("sendMessage").first?.object("options")?.object("suggested_post_info")?.object("price")?.int("star_count"), 200)
        XCTAssertNil(server.requests("sendMessage").first?.object("options")?["paid_message_star_count"])
    }
}
