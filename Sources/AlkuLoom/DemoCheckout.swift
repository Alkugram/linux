import AlkuCore
import Foundation
import TDClient

/// Demo mode's invoices in money. No provider exists behind them: its page is `cardPage`, from memory.
extension DemoPayments {
    struct Money { var type: [String: Any], title: String, text: String, seller: Int64, buys: Int64 = 0 }

    static let provider = "https://pay.example/card", bank = "https://bank.example/confirm"
    public static var bankAddress: String { bank }

    private static func part(_ label: String, _ amount: Int64) -> [String: Any] { ["@type": "labeledPricePart", "label": label, "amount": amount] }

    private static func form(_ parts: [[String: Any]], page: Bool = true, needs: Bool = false, tips: [Int64] = [], saved: [String] = [], terms: String = "", others: [[String: Any]] = []) -> [String: Any] {
        let own: [String: Any] = page ? ["@type": "paymentProviderOther", "url": provider] : ["@type": "paymentProviderStripe", "publishable_key": "", "need_country": false, "need_postal_code": false, "need_cardholder_name": false]
        return ["@type": "paymentFormTypeRegular", "payment_provider_user_id": 2005, "payment_provider": own, "additional_payment_options": others, "saved_order_info": NSNull(), "can_save_credentials": true, "need_password": false,
                "saved_credentials": saved.enumerated().map { ["@type": "savedCredentials", "id": "saved\($0)", "title": $1] as [String: Any] },
                "invoice": ["@type": "invoice", "currency": "USD", "price_parts": parts, "subscription_period": 0, "max_tip_amount": tips.isEmpty ? 0 : 10_000, "suggested_tip_amounts": tips, "recurring_payment_terms_of_service_url": "", "terms_of_service_url": terms,
                            "is_test": true, "need_name": needs, "need_phone_number": needs, "need_email_address": false, "need_shipping_address": needs, "send_phone_number_to_provider": false, "send_email_address_to_provider": false, "is_flexible": needs] as [String: Any]]
    }

    func moneyForm(_ input: TDObject, extra: Int64) -> Money? {
        if let purpose = input.object("purpose"), let currency = purpose.string("currency"), currency != "XTR" {
            let count = purpose.int("star_count") ?? 0, title = count > 0 ? "\(count) Stars" : "Telegram Premium"
            return Money(type: Self.form([Self.part(title, (purpose.int("amount") ?? 0) + extra)]), title: title, text: "Demo: nothing is sold here.", seller: 0, buys: purpose.type == "telegramPaymentPurposeStars" ? count : 0)
        }
        if input.type == "inputInvoiceMessage", let content = account?.history.messages(input.int("chat_id") ?? 0).first(where: { $0.id == input.int("message_id") })?.content, content.type == "messageInvoice" {
            return Money(type: Self.form([Self.part("Order", (content.int("total_amount") ?? 0) + extra)], saved: ["Visa *4242"]), title: content.object("product_info")?.string("title") ?? "", text: content.object("product_info")?.object("description")?.string("text") ?? "", seller: 2006)
        }
        switch input.string("name") {
        case "order": return Money(type: Self.form([Self.part("Yarn, blue, 6 balls", 2400), Self.part("Discount", -300 + extra)], needs: true, tips: [100, 300, 500], terms: "https://example.org/terms"), title: "Blue yarn", text: "Wool of the north, 6 × 50 g.", seller: 2006)
        case "saved": return Money(type: Self.form([Self.part("Lesson", 1500 + extra)], saved: ["Visa *4242", "Mastercard *5555"]), title: "Weaving lesson", text: "One hour with a teacher.", seller: 2006)
        case "stripe": return Money(type: Self.form([Self.part("Lesson", 1500 + extra)], page: false), title: "Weaving lesson", text: "Its provider has no page of its own.", seller: 2006)
        case "other": return Money(type: Self.form([Self.part("Lesson", 1500 + extra)], page: false, others: [["@type": "paymentOption", "title": "Loom Pay", "url": Self.provider]]), title: "Weaving lesson", text: "Another way to pay has a page.", seller: 2006)
        case "premium1": return Money(type: Self.form([Self.part("Telegram Premium, 1 month", 499 + extra)]), title: "Telegram Premium", text: "Demo: no subscription is sold here.", seller: 0)
        case "premium12": return Money(type: Self.form([Self.part("Telegram Premium, 1 year", 2999 + extra)]), title: "Telegram Premium", text: "Demo: no subscription is sold here.", seller: 0)
        default: return nil
        }
    }

    func payMoney(_ request: TDObject, _ input: TDObject, _ money: Money) -> TDObject {
        if let refusal = refusal(0, key: input.json(), type: request.type) { return refusal }
        if answer == .verify { return TDObject("paymentResult", ["success": false, "verification_url": Self.bank]) }
        if money.buys > 0 {
            stars += money.buys
            demo.server.push(TDObject("updateOwnedStarCount", ["star_amount": amount(stars)]))
        }
        return TDObject("paymentResult", ["success": true, "verification_url": ""])
    }

    func installMoney() {
        let server = demo.server
        var hasPassword = false
        server.on("getTemporaryPasswordState") { _ in TDObject("temporaryPasswordState", ["has_password": hasPassword, "valid_for": hasPassword ? 300 : 0]) }
        server.on("createTemporaryPassword") { request in
            guard request.string("password") == "demo" else { return TDObject("error", ["code": 400, "message": "PASSWORD_HASH_INVALID"]) }
            hasPassword = true
            return TDObject("temporaryPasswordState", ["has_password": true, "valid_for": 300])
        }
        server.on("validateOrderInfo") { request in
            guard request.object("order_info")?.object("shipping_address")?.string("postal_code") != "0000" else { return TDObject("error", ["code": 400, "message": "ADDRESS_POSTCODE_INVALID"]) }
            func option(_ id: String, _ title: String, _ amount: Int64) -> [String: Any] { ["@type": "shippingOption", "id": id, "title": title, "price_parts": [Self.part(title, amount)]] }
            return TDObject("validatedOrderInfo", ["order_info_id": "demo-order", "shipping_options": [option("post", "Post, 5 days", 450), option("courier", "Courier, tomorrow", 1200)]])
        }
        func options(_ list: [(Int64, Int64, Bool)]) -> TDObject {
            TDObject("starPaymentOptions", ["options": list.map { ["@type": "starPaymentOption", "currency": "USD", "amount": $0.1, "star_count": $0.0, "store_product_id": "", "is_additional": $0.2] as [String: Any] }])
        }
        server.on("getStarPaymentOptions") { _ in options([(15, 29, false), (75, 149, false), (150, 299, true), (250, 499, false), (500, 999, false), (750, 1499, true), (1000, 1999, false), (2500, 4999, false), (100_000, 199_900, true)]) }
        server.on("getStarGiftPaymentOptions") { _ in options([(250, 499, false), (500, 999, false), (1000, 1999, false), (2500, 4999, false)]) }
        server.on("getPaymentReceipt") { _ in
            var type = Self.form([Self.part("Yarn, blue, 6 balls", 2400), Self.part("Discount", -300)], needs: true, tips: [100])
            type["@type"] = "paymentReceiptTypeRegular"
            for key in ["payment_provider", "additional_payment_options", "saved_order_info", "saved_credentials", "can_save_credentials", "need_password"] { type[key] = nil }
            type["order_info"] = ["@type": "orderInfo", "name": "Alex Weaver", "phone_number": "15550001122", "email_address": "",
                                  "shipping_address": ["@type": "address", "country_code": "NO", "state": "", "city": "Bergen", "street_line1": "Wool street 5", "street_line2": "", "postal_code": "5003"] as [String: Any]] as [String: Any]
            type["shipping_option"] = ["@type": "shippingOption", "id": "post", "title": "Post, 5 days", "price_parts": [Self.part("Post", 450)]] as [String: Any]
            type["credentials_title"] = "Visa *4242"
            type["tip_amount"] = 300
            return TDObject("paymentReceipt", ["product_info": Self.product("Blue yarn", "Wool of the north, 6 × 50 g. See https://example.org/yarn"), "date": 1_766_000_000, "seller_bot_user_id": 2006, "type": type])
        }
    }

    /// The invented provider's page: no field takes a number.
    public static let cardPage = """
    <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width"><style>
    body { font: 15px sans-serif; margin: 24px; } button { display: block; width: 100%; margin: 16px 0; padding: 12px; font: inherit; }
    </style></head><body><h2>Demo provider</h2><p>A page of a payment provider would ask for the card here. This one is invented and asks for nothing.</p>
    <button onclick="TelegramWebviewProxy.postEvent('payment_form_submit', JSON.stringify({title: 'Demo card *0000', credentials: {type: 'demo', id: 'invented'}}))">Use the demo card</button></body></html>
    """
    public static let bankPage = """
    <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width"><style>
    body { font: 15px sans-serif; margin: 24px; } button { display: block; width: 100%; margin: 16px 0; padding: 12px; font: inherit; }
    </style></head><body><h2>Demo bank</h2><p>A bank would ask for a code here.</p>
    <button onclick="TelegramWebviewProxy.postEvent('demo_confirmed', '{}')">Confirm</button></body></html>
    """
}
