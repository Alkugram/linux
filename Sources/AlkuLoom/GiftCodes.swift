import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// A Telegram Premium gift code (boost.giftlink.loom, t.me/giftcode/…): who gave it to whom, for how long and why. Looking
/// changes nothing; using it is asked about first.
extension StarsLibrary {
    /// A code is letters, digits, "-" and "_": nothing else is put in a link or sent.
    static func isGiftCode(_ code: String) -> Bool { code.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil }

    /// `sender`: who sent the message the code came in, when TDLib does not know its creator.
    public func openGiftCode(_ code: String, sender: Int64? = nil) {
        guard Self.isGiftCode(code) else { return giftCodeFailed(nil) }
        account.client.send(TDObject("checkPremiumGiftCode", ["code": code])) { [weak self] info in
            guard let self else { return }
            guard info.type == "premiumGiftCodeInfo" else { return self.giftCodeFailed(info) }
            self.show(code, info, sender: sender)
        }
    }
    private func giftCodeFailed(_ error: TDObject?) {
        modals.info(text: strings("AlkuGram.GiftLink.NotFound", fallback: "This gift link does not work: it may have expired or been typed wrong."))
    }

    private func show(_ code: String, _ info: TDObject, sender: Int64?) {
        let from = StarDeal.sender(info.object("creator_id")) ?? sender, to = info.int("user_id").flatMap { $0 == 0 ? nil : $0 }
        need([from, to].compactMap { $0 })
        weak var shown: Modal?
        let texts = HostTexts()
        let modal = open("boost.giftlink", libraries: ["giftLink"], implement: { [weak self] libraries in
            guard let self else { return }
            self.source(libraries, "giftLink.state") { [weak self] _ in self?.giftCode(code, info, from: from, to: to) ?? .null }
            libraries.implement("giftLink.columnWidth") { args in
                let limit = max(1, (args.dropFirst().first?.asDouble ?? 340) / 1.5 - 40)
                return .double(20 + ((args.first?.asList ?? []).map { Double(Self.size(texts, $0.text, 400, limit).width) }.max() ?? 0))
            }
            libraries.implement("giftLink.tableRow") { args in Self.giftRow(texts, args) }
            self.action(libraries, "giftLink.copy") { me, _, _ in me.copy("https://t.me/giftcode/" + code) }
            self.action(libraries, "giftLink.share") { me, _, _ in shown?.finish(nil); me.share?("https://t.me/giftcode/" + code) }
            self.action(libraries, "giftLink.openPeer") { me, args, call in
                guard args.count == 2, let id = Int64(args[1].text) else { return }
                call.send(args[0].text, [])
                me.openChat(id)
            }
            self.action(libraries, "giftLink.openMessage") { me, args, call in
                guard let from, let message = info.int("giveaway_message_id"), message != 0 else { return }
                call.send(args.first?.text ?? "close", [])
                me.openMessage?(from, message)
            }
            self.action(libraries, "giftLink.apply") { _, _, _ in }
        }, result: { [weak self] value in if value?.text == "use" { self?.useGiftCode(code, info) } })
        shown = modal
    }

    private func giftCode(_ code: String, _ info: TDObject, from: Int64?, to: Int64?) -> Value {
        func peer(_ id: Int64?) -> Value {
            guard let id else { return .null }
            return .record(["id": .string("\(id)"), "title": .string(name(id)), "avatar": .string(avatar(id, 20))])
        }
        let used = info.int("use_date") ?? 0, message = info.int("giveaway_message_id") ?? 0
        return .record([
            "ready": .bool(true), "appearanceRevision": .int(palette().isDark ? 1 : 0), "linkBase": .string("t.me/giftcode/"), "slug": .string(code),
            "fromPeerId": from.map { .string("\($0)") } ?? .null, "toPeerId": to.map { .string("\($0)") } ?? .null, "accountPeerId": .string("\(account.store.myId ?? 0)"),
            "isGiveaway": .bool(info.bool("is_from_giveaway")), "messageId": message == 0 || from == nil ? .null : .int(Int(message)), "months": .int(Self.months(info)),
            "date": .string(StarsFormat.fullDate(info.int("creation_date") ?? 0)), "usedDate": used > 0 ? .string(StarsFormat.fullDate(used)) : .null, "from": peer(from), "to": peer(to),
        ])
    }
    /// The document speaks of months only: days are rounded to the nearest.
    static func months(_ info: TDObject) -> Int {
        let months = Int(info.int("month_count") ?? 0)
        return months > 0 ? months : max(1, Int((Double(info.int("day_count") ?? 0) / 30.4).rounded()))
    }

    private static func size(_ texts: HostTexts, _ text: String, _ weight: Int, _ width: Double) -> CGSize {
        texts.shape("giftLink.\(weight).\(text)", [TextPiece(text, LoomShapedFont.systemFont(ofSize: 13, weight: weight == 500 ? .medium : .regular), RGBA(1, 1, 1))], maxWidth: max(1, width)).size
    }
    /// GiftLinkTableText.row: both sides' words, measured.
    private static func giftRow(_ texts: HostTexts, _ args: [Value]) -> Value {
        guard args.count >= 6, let view = args[4].asDouble, let column = args[5].asDouble else { return .null }
        let style = args[3].text, isLink = args[2].text.hasPrefix("["), weight = style == "plain" ? 400 : 500
        let value = isLink ? String(args[2].text.dropFirst().prefix { $0 != "]" }) : args[2].text
        let left = size(texts, args[1].text, 400, view / 1.5 - 40), right = size(texts, value, weight, view - column - 60 - (style == "peer" ? 25 : 0))
        let color = style == "peer" || isLink ? "accent" : "text"
        return .record(["left": .list([.record(["text": .string(args[1].text), "color": .string("text")])]), "leftWidth": .double(Double(left.width) + 1), "leftHeight": .double(Double(left.height)),
                        "right": .list([.record(["text": .string(value), "color": .string(color), "weight": .string(weight == 500 ? "medium" : "regular")])]), "rightWidth": .double(Double(right.width) + 1), "rightHeight": .double(Double(right.height))])
    }

    private func useGiftCode(_ code: String, _ info: TDObject) {
        let months = Self.months(info), what = months == 12 ? strings("GiftLink.PremiumDuration.Year") : strings.plural("GiftLink.PremiumDuration.Months", months)
        Task { @MainActor [weak self] in
            guard let self, await self.modals.confirm(title: self.strings("GiftLink.Title"), text: self.strings.filled("AlkuGram.GiftLink.Confirm", what), ok: self.strings("GiftLink.UseLink")) else { return }
            do {
                _ = try await self.account.client.request(TDObject("applyPremiumGiftCode", ["code": code]))
                self.modals.toast(self.strings("GiftLink.UseSuccess"))
            } catch { self.modals.info(text: (error as? TDError)?.message ?? self.strings("UnknownError")) }
        }
    }
}
