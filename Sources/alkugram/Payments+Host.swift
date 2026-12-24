import AlkuCore
import AlkuLoom
import CAlkuWeb
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Everything that is paid (branch mac10-pay): the desk with its card, invoices, paid media, subscriptions, messages that
/// cost Stars and suggested posts. After installStars, installBots and the links.
/// For shots and checks, in demo mode only (nothing is ever paid there):
/// `--pay <workshop|loompro|loom|media|join|message|offer|reaction>` opens that payment's card (`loom` costs more than there is);
/// `--pay gift[:<n>]`, `premium-gift`, `market`, `upgrade`, `transfer`, `sell` and `collectible` open the gifts' pages;
/// `--pay-answer <paid|refused|changed|none>` is what paying gets, `--pay-patience <seconds>` how long an answer is waited for,
/// `--pay-offline` takes the connection away.
/// Money: `--pay <order|saved|stripe|other|premium1|receipt|stars|gift-stars|premium>`; the password is "demo"; `--pay-answer verify` asks for the
/// bank's page; `--pay-page-press` clicks the provider's page after 3 seconds, `--pay-page-shot <file>` writes it as a PNG.
@MainActor
func installPayments(_ app: AppContext) {
    guard let stars = starsLibrary else { return }
    let desk = PaymentDesk(stars: stars), invoices = Invoices(desk: desk), messages = PaidMessages(desk: desk)
    var isOnline = true
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in
        raw?(update)
        if update.type == "updateConnectionState" { isOnline = update.object("state")?.type == "connectionStateReady" }
    }
    desk.isOnline = { isOnline }
    desk.topUp = { price, _ in
        if price.isGrams {
            app.modals.toast(app.strings("AlkuGram.Pay.LowGrams", fallback: "You don't have enough for this."))
            stars.openPage(ton: true)
        } else { stars.actions?.shop.open(needed: price.amount) }
    }
    messages.onGivenUp = { chat, requests in
        // A text that was not sent goes back into its field, with its reply.
        guard app.pane.writeChatId == chat, requests.count == 1, let request = requests.first, let text = request.object("input_message_content")?.object("text"),
              app.pane.editing == nil, app.pane.field.content.text.isEmpty else { return }
        app.pane.field.set(FormattedText(text))
        if let id = request.object("reply_to")?.int("message_id"), app.pane.replyTo == nil { app.pane.setReply(id, from: request.object("reply_to")?.int("chat_id")) }
        LoomTransaction.flush()
    }
    messages.install()
    let actions = StarActions(desk: desk)
    actions.invoices = invoices
    actions.onGifts = { reloadProfileGifts() }
    actions.toll = { (try? await messages.price($0)) ?? 0 }
    actions.pickReceiver = { title, except in
        var request = PeerPickerRequest(title: title, kinds: [.users, .channels])
        request.excluded = Set(except)
        return await app.pickers.pickOne(request)
    }
    stars.actions = actions

    let reactions = StarReactions(desk: desk)
    app.actions.onPaidReaction = { reactions.open($0) }
    historyCards?.onUnlock = { invoices.open($0) }
    messageButtons?.openPremium = { stars.openPremium(); LoomTransaction.flush() }
    messageButtons?.onPay = { invoices.open($0) }
    linkOpener?.subscribe = { link, info, avatar, done in invoices.subscribe(link, info, avatar: avatar, done: done) }
    let paid = linkOpener?.openPaid
    linkOpener?.openPaid = { page in
        switch page {
        case .invoice(let name): invoices.open(name: name)
        case .buyStars(let count): actions.shop.open(needed: count)
        case .giftPremium: Task { @MainActor in if let friend = await actions.shop.pickFriend(app.strings("Stars.Gift.Title")) { stars.openCatalogue(for: friend) } }
        default: paid?(page)
        }
    }
    actions.shop.pickFriend = { title in
        var request = PeerPickerRequest(title: title, kinds: [.users])
        request.excluded = Set([app.account.store.myId ?? 0])
        return await app.pickers.pickOne(request)
    }
    actions.shop.openLink = { link in Task { @MainActor in await linkOpener?.perform(LinkAction(link, url: "")) } }
    // Money: the checkout, and a provider's page in a window of its own.
    invoices.installCheckout()
    invoices.showMain = { app.window.show() }
    let demo = app.demo != nil, strings = app.strings, presses = app.flag("--pay-page-press"), picture = app.option("--pay-page-shot")
    invoices.makePage = { title in
        try webApps?.checkEngine()
        let window = PaymentWindow(title: title, strings: strings, demo: demo)
        paymentWindows.removeAll { $0.window == nil }
        paymentWindows.append(WeakWindow(window: window))
        if demo {
            if presses { app.after(3) { window.press() } }
            if let path = picture { app.after(1.5) { _ = window.shot(path) }; app.after(2.5) { print("alkugram: payment page shot \(window.shot(path)) \(window.address)"); fflush(stdout) } }
        }
        return window
    }
    // The passcode hides these windows like the mini apps'.
    app.after(0) {
        let change = windowLock?.onChange
        windowLock?.onChange = { locked in
            change?(locked)
            for window in paymentWindows { window.window?.setHidden(locked) }
        }
    }
    webApps?.openInvoice = { slug, done in invoices.open(name: slug, done: done) }
    payments = Payments(desk: desk, invoices: invoices, messages: messages, reactions: reactions)

    guard let demo = app.demo else { return }
    let shop = DemoPayments(demo, account: app.account)
    demoShop = shop
    if let answer = app.option("--pay-answer").flatMap(DemoPayments.Answer.init) { if answer == .none { shop.silence() } else { shop.answer = answer } }
    if let seconds = app.option("--pay-patience").flatMap(Double.init) { desk.patience = seconds }
    if app.flag("--pay-offline") { app.after(0.5) { demo.server.push(TDObject("updateConnectionState", ["state": ["@type": "connectionStateWaitingForNetwork"] as [String: Any]])) } }
    guard let what = app.option("--pay") else { return }
    app.after(1.5) {
        switch what {
        case "media":
            if let chat = app.history.chatId, let message = app.account.history.messages(chat).first(where: { $0.contentType == "messagePaidMedia" && !$0.isOutgoing }) { invoices.open(message) }
        case "reaction":
            guard let chat = app.history.chatId, let post = app.account.history.messages(chat).last else { return }
            shop.star(post)
            reactions.open(post)
        case "join":
            let info = TDObject("chatInviteLinkInfo", ["chat_id": 0, "title": "Loom Weekly", "subscription_info": [
                "@type": "chatInviteLinkSubscriptionInfo", "can_reuse": false, "form_id": "77", "pricing": ["@type": "starSubscriptionPricing", "period": 2_592_000, "star_count": 100] as [String: Any]] as [String: Any]])
            invoices.subscribe("https://t.me/+demo", info, avatar: app.avatars.name(title: "Loom Weekly", accent: 3, photo: nil, size: 80)) { print("alkugram: subscribed: \($0)") }
        case "message", "offer":
            guard let chat = app.pane.writeChatId else { return }
            shop.charge(chat, 25)
            app.after(0.3) {
                app.pane.field.set(FormattedText("Is the blue yarn still there?"))
                if what == "offer" { app.pane.setSuggestedPost(SuggestedPostTerms(stars: 200)) }
                app.pane.submit()
                LoomTransaction.flush()
            }
        case "receipt": invoices.openReceipt?(1, 1)
        case "stars": actions.shop.open(needed: 2000)
        case "gift-stars": actions.shop.gift(to: 2002)
        case "premium": stars.openPremium()
        case "premium-gift", "market", "upgrade", "transfer", "sell", "collectible", "traits":
            demoGift(what, actions, app.account)
        case _ where what.hasPrefix("gift"):
            demoGift(what, actions, app.account)
        default: invoices.open(name: what) { print("alkugram: invoice: \($0.rawValue)") }
        }
    }
}

@MainActor
private func demoGift(_ what: String, _ actions: StarActions, _ account: Account) {
    let friend: Int64 = 2002, me = account.store.myId ?? 0
    account.client.send(TDObject("getReceivedGifts", ["business_connection_id": "", "owner_id": Account.sender(me), "collection_id": 0, "exclude_unsaved": false, "exclude_saved": false, "exclude_unlimited": false,
                                                            "exclude_upgradable": false, "exclude_non_upgradable": false, "exclude_upgraded": false, "exclude_without_colors": false, "exclude_hosted": false, "sort_by_price": false, "offset": "", "limit": 50])) { gifts in
        actions.demo(what, gifts.objects("gifts"), to: friend, me: me)
        LoomTransaction.flush()
    }
}

/// The payment desk and what comes to it, for the other hosts.
struct Payments { let desk: PaymentDesk, invoices: Invoices, messages: PaidMessages, reactions: StarReactions
    /// The price of paid media (the Mac's media.paidprice.loom).
    func askPrice(_ done: @escaping (Int64) -> Void) { desk.askPrice(done) }
}
var payments: Payments?
private var demoShop: DemoPayments?

private struct WeakWindow { weak var window: PaymentWindow? }
private var paymentWindows: [WeakWindow] = []

/// A payment provider's page: no folder, so nothing of it is kept; its site under the title; nothing of what it sends is logged.
private final class PaymentWindow: PaymentPage {
    var onEvent: ((String, String) -> Void)?
    var onAddress: ((String) -> Void)?
    var onClosed: (() -> Void)?
    private var web: OpaquePointer?
    private let demo: Bool

    init(title: String, strings: Strings, demo: Bool) {
        self.demo = demo
        var callbacks = alkuweb_callbacks()
        // The window keeps this object until it closes.
        callbacks.context = Unmanaged.passRetained(self).toOpaque()
        callbacks.message = { context, json, _ in
            guard let context, let json, let parts = (try? JSONSerialization.jsonObject(with: Data(String(cString: json).utf8))) as? [String: String], let event = parts["event"] else { return }
            let window = Unmanaged<PaymentWindow>.fromOpaque(context).takeUnretainedValue()
            if window.demo, event == "demo_confirmed" { window.onAddress?("https://t.me/demo"); return }
            window.onEvent?(event, parts["data"] ?? "")
        }
        callbacks.event = { context, name in
            guard let context, let name else { return }
            let window = Unmanaged<PaymentWindow>.fromOpaque(context).takeUnretainedValue()
            switch String(cString: name) {
            case "address": window.onAddress?(window.address)
            case "close", "closed", "crashed": let closed = window.onClosed; window.close(); closed?()
            case "reload": if let web = window.web, !window.demo { alkuweb_open(web, window.address) }
            default: break
            }
        }
        // A bank's page that asks for a window of its own goes on in this one.
        callbacks.outside = { context, address in
            guard let context, let address else { return }
            let window = Unmanaged<PaymentWindow>.fromOpaque(context).takeUnretainedValue(), url = String(cString: address)
            if let web = window.web, !window.demo, url.lowercased().hasPrefix("https://") { alkuweb_open(web, url) }
        }
        web = alkuweb_new(nil, title, strings("WebApp.Reload", fallback: "Reload Page"), strings("WebApp.Settings", fallback: "Settings"), 440, 680, callbacks)
        if let web { alkuweb_show_address(web) }
    }

    var address: String { web.map { String(cString: alkuweb_address($0)) } ?? "" }

    func load(_ url: String) {
        guard let web else { return }
        // Demo mode never leaves the machine.
        if demo { alkuweb_open_html(web, url == DemoPayments.bankAddress ? DemoPayments.bankPage : DemoPayments.cardPage, url) } else { alkuweb_open(web, url) }
    }

    func press() { if let web { alkuweb_run(web, "document.querySelector('button').click()") } }
    func shot(_ path: String) -> Bool { web.map { alkuweb_shot($0, path) != 0 } ?? false }
    func setHidden(_ hidden: Bool) { if let web { alkuweb_hide(web, hidden ? 1 : 0) } }

    func close() {
        guard let web else { return }
        self.web = nil
        (onEvent, onAddress, onClosed) = (nil, nil, nil)
        alkuweb_close(web)
        // After WebKit's last signals.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { Unmanaged.passUnretained(self).release() }
    }
}
