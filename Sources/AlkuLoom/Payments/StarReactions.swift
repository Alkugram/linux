import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// Reactions with Stars to a channel's posts: the Mac's stars.reaction.loom, which shows the balance, the channel and, on its
/// button, how many Stars go. A click on the star chip opens it too: here nothing is sent without that button (on the Mac one
/// click on the chip sends a Star).
public final class StarReactions {
    let desk: PaymentDesk
    private var stars: StarsLibrary { desk.stars }
    private var account: Account { desk.account }

    public init(desk: PaymentDesk) { self.desk = desk }

    /// getOption("paid_reaction_star_count_max").
    var maximum: Int64 { max(1, (account.store.options["paid_reaction_star_count_max"] as? NSNumber)?.int64Value ?? 2500) }

    final class Page {
        let message: HistoryMessage
        var reactors: [TDObject] = [], senders: [Int64] = []
        var isReady = false
        weak var modal: Modal?
        var openedAt: TimeInterval = 0
        init(_ message: HistoryMessage) { self.message = message }
        var isMine: Bool { reactors.contains { $0.bool("is_me") } }
    }

    @discardableResult
    public func open(_ message: HistoryMessage) -> Modal? {
        guard message.deletedAt == nil, message.delivery == .sent else { return nil }
        let page = Page(message)
        desk.loadBalance(.stars(0))
        stars.need([account.store.myId ?? 0])
        let modal = stars.open("stars.reaction", state: ["maximum": .int(Int(maximum))], libraries: ["starReactions"], meta: ["returnKey": .null]) { [weak self] in self?.install($0, page) }
        page.modal = modal
        page.openedAt = desk.clock()
        load(page)
        return modal
    }

    private func load(_ page: Page) {
        account.client.send(TDObject("getMessage", ["chat_id": page.message.chatId, "message_id": page.message.id])) { [weak self] full in
            guard let self else { return }
            page.reactors = full.object("interaction_info")?.object("reactions")?.objects("paid_reactors") ?? []
            page.isReady = true
            self.stars.need(page.reactors.compactMap { StarDeal.sender($0.object("sender_id")) })
            self.stars.setNeedsUpdate()
        }
        account.client.send(TDObject("getChatAvailablePaidMessageReactionSenders", ["chat_id": page.message.chatId])) { [weak self] result in
            guard let self else { return }
            page.senders = result.objects("senders").compactMap(StarDeal.sender).filter { $0 < 0 }
            self.stars.need(page.senders)
            self.stars.setNeedsUpdate()
        }
    }

    private func install(_ libraries: LoomLibraries, _ page: Page) {
        stars.source(libraries, "starReactions.details") { [weak self] _ in self?.details(page) ?? .null }
        stars.source(libraries, "starReactions.balance") { [weak self] _ in .int(Int(self?.desk.balance(.stars(0)) ?? 0)) }
        stars.source(libraries, "starReactions.identities") { [weak self] _ in .list(page.senders.compactMap { self?.peer($0) }) }
        libraries.implement("starReactions.sliderPosition") { args in .int(StarSlider.position(args[0].asInt ?? 1, of: args[1].asInt ?? 1)) }
        libraries.implement("starReactions.amountAt") { args in .int(StarSlider.amount(at: args[0].asInt ?? 0, of: args[1].asInt ?? 1)) }
        libraries.implement("starReactions.shortCount") { args in .string(Admin.short(args[0].asInt ?? 0)) }
        libraries.implement("starReactions.badgeText") { args in
            .record(["width": .double(Double(ChatPaneLibrary.width(args[0].text, .systemFont(ofSize: 25, weight: .bold)))), "height": .double(30), "spans": .null])
        }
        stars.action(libraries, "starReactions.haptic") { _, _, _ in }
        // Whose name stands by what was given already; free.
        libraries.implementAction("starReactions.updatePrivacy") { [weak self] args, call in
            if let self, page.isMine {
                self.account.client.send(TDObject("setPaidMessageReactionType", ["chat_id": page.message.chatId, "message_id": page.message.id, "type": self.kind(args.first)]))
            }
            call.reply()
        }
        libraries.implementAction("starReactions.topUp") { [weak self] args, call in
            if let self, let count = args.first?.asInt {
                if let balance = self.desk.balance(.stars(0)) { self.desk.topUp(.stars(Int64(count)), Int64(count) - balance) } else { self.desk.modals.toast(self.desk.text("NoBalance", "Your balance is not known yet. Try again in a moment.")) }
            }
            call.reply()
        }
        libraries.implementAction("starReactions.send") { [weak self] args, call in
            if let self, let count = args.first?.asInt, (1...self.maximum).contains(Int64(count)) { self.send(Int64(count), self.kind(args.dropFirst().first), page) }
            call.reply()
        }
        libraries.implementAction("starReactions.openSender") { [weak self] args, call in
            if let id = StarsLibrary.id(args.first) { DispatchQueue.main.async { self?.stars.openChat(id) } }
            call.reply()
        }
    }

    /// PaidReactionType: anonymous, the user's own name, or a channel's.
    func kind(_ id: Value?) -> [String: Any] {
        guard let id = StarsLibrary.id(id) else { return ["@type": "paidReactionTypeAnonymous"] }
        return id == account.store.myId ? ["@type": "paidReactionTypeRegular"] : ["@type": "paidReactionTypeChat", "chat_id": id]
    }

    private func peer(_ id: Int64) -> Value {
        let name = stars.name(id)
        return .record(["id": .string(String(id)), "title": .string(name), "name": .string(id > 0 ? account.store.users[id]?.raw.string("first_name") ?? name : name), "avatar": .string(stars.avatar(id, 50))])
    }

    func details(_ page: Page) -> Value {
        let me = account.store.myId ?? 0, mine = page.reactors.first { $0.bool("is_me") }
        return .record([
            "ready": .bool(page.isReady), "targetTitle": .string(stars.name(page.message.chatId)), "anonymous": .bool(mine?.bool("is_anonymous") ?? false), "own": peer(me),
            "leaders": .list(page.reactors.map { reactor in
                .record(["peer": StarDeal.sender(reactor.object("sender_id")).map(peer) ?? .null, "mine": .bool(reactor.bool("is_me")), "amount": .int(Int(reactor.int("star_count") ?? 0)), "anonymous": .bool(reactor.bool("is_anonymous"))])
            }),
        ])
    }

    /// Adds the Stars and commits them at once: the button was the question, there is nothing to take back.
    func send(_ count: Int64, _ type: [String: Any], _ page: Page) {
        let ids: [String: Any] = ["chat_id": page.message.chatId, "message_id": page.message.id], client = account.client, name = stars.name(page.message.chatId)
        var order = PaymentOrder(key: "reaction:\(page.message.chatId):\(page.message.id)", price: .stars(count), recipient: page.message.chatId, title: desk.strings("Stars.ReactScreen.Title"),
                                 text: desk.text("Reaction", "Send **%1$@** to **%2$@** for this post?"), values: [PaymentPrice.stars(count).words(desk.strings), name],
                                 button: desk.text("Send", "Send %@"), done: PayText.fill(desk.text("Reaction.Done", "%1$@ sent to %2$@."), [PaymentPrice.stars(count).words(desk.strings), name]),
                                 request: { _ in TDObject("commitPendingPaidMessageReactions", ids) })
        order.perform = { _, answer in
            client.pay(TDObject("addPendingPaidMessageReaction", ids.merging(["star_count": count, "type": type]) { $1 })) { added in
                guard added.type != "error" else { return answer(added) }
                client.pay(TDObject("commitPendingPaidMessageReactions", ids)) { result in
                    // What was refused must not go out with the next reaction.
                    if result.type == "error", let code = result.int("code"), (1..<500).contains(code) { client.send(TDObject("removePendingPaidMessageReactions", ids)) }
                    answer(result)
                }
            }
        }
        order.onPaid = { [weak self] _ in self?.desk.changed() }
        desk.charge(order, openedAt: page.openedAt)
    }
}

/// Star_SliderAmount: the slider is slower where the numbers are small.
enum StarSlider {
    private static func steps(_ limit: Int) -> [Int] { [1, 10, 50, 100, 500, 1000, 2000, 5000, 7500, 10_000].filter { $0 < limit } + [limit] }

    static func position(_ amount: Int, of limit: Int) -> Int {
        let limit = max(1, limit), amount = min(limit, max(1, amount)), steps = steps(limit)
        guard steps.count > 1, let i = steps.indices.dropLast().first(where: { amount <= steps[$0 + 1] }) else { return limit }
        let part = Double(limit) / Double(steps.count - 1)
        return Int(Double(i) * part) + Int(Double(amount - steps[i]) / Double(steps[i + 1] - steps[i]) * part)
    }

    static func amount(at position: Int, of limit: Int) -> Int {
        guard limit > 1 else { return 1 }
        let steps = steps(limit), place = Double(min(limit, max(0, position))) / Double(limit) * Double(steps.count - 1), i = Int(place)
        return i >= steps.count - 1 ? limit : steps[i] + Int((place - Double(i)) * Double(steps[i + 1] - steps[i]))
    }
}

/// The badge over the slider: generateRoundedRectWithTailPath in the Stars' gradient.
final class StarBadge: LoomHostedLayer {
    let layer = LoomCALayer()
    private var drawn = ""

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        let tail = min(1, max(0, Double(element.style.value))), key = "\(size)\(scale)\(tail)"
        guard key != drawn, size.width > 0 else { return }
        drawn = key
        let s = Double(scale), w = Double(size.width), pw = Int((w * s).rounded()), ph = Int((Double(size.height) * s).rounded())
        guard let canvas = Canvas(width: pw, height: ph) else { return }
        for (offset, color) in [(0.0, RGBA(1, 0.675, 0.016, 1)), (1.0, RGBA(1, 0.792, 0.208, 1))] { canvas.addStop(offset, color.canvas) }
        canvas.fillLinearGradient(0, 0, Double(pw), 0)
        // The tail is as wide as the end it stands at leaves room for.
        let tip = min(w - 4, max(4, w * tail)), left = max(tip - 10, 0), right = min(tip + 10, w)
        let mask = PathBuilder()
        mask.moveTo(left * s, 40 * s)
        mask.lineTo(left * s + (left == 0 ? 0 : 3 * s), 48 * s)
        mask.cubicTo((left + 5) * s, 48 * s, (tip - 3) * s, 57 * s, tip * s, 57 * s)
        mask.cubicTo((tip + 3) * s, 57 * s, (right - 5) * s, 48 * s, right * s - (right == w ? 0 : 3 * s), 48 * s)
        mask.lineTo(right * s, 40 * s)
        mask.close()
        guard let shape = Canvas(width: pw, height: ph) else { return }
        shape.fillPath(SettingsImages.rounded(0, 0, w * s, 48 * s, 24 * s), false, RGBA.white.canvas)
        shape.fillPath(mask, false, RGBA.white.canvas)
        var pixels = canvas.pixels()
        let cover = shape.pixels()
        for i in stride(from: 0, to: min(pixels.count, cover.count), by: 4) {
            let a = Int(cover[i + 3])
            for k in 0..<4 { pixels[i + k] = UInt8(Int(pixels[i + k]) * a / 255) }
        }
        layer.contents = LoomCGImage.bgra(pixels, width: pw, height: ph)
    }
}
