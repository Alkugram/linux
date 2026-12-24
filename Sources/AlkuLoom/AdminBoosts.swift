import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// A group's or channel's boosts (channel.booststats.loom): its level, who boosted it and until when, the link.
/// Giveaways are bought on a phone or a Mac: this client takes no payments.
public final class AdminBoostsPage: AdminPage {
    private var status: TDObject?
    private var boosts: [TDObject] = [], total: Int?, next = ""
    private var loading = false
    private let texts = HostTexts()

    init(_ admin: Admin, _ chat: Int64) {
        super.init(admin, chat, "channel.booststats", ["channelBoostStats"])
        state = ["isGroup": .bool(rights?.isChannel == false), "hostedBoostTrack": .bool(false)]
    }

    override func start() {
        run { [self] in
            do { status = try await account.boostStatus(chat) } catch { admin.fail(error); return }
            update()
            if full?.bool("can_get_statistics") != false || rights?.isAdmin == true { await more() } else { total = nil }
        }
    }
    @MainActor private func more() async {
        guard !loading, total == nil || !next.isEmpty else { return }
        loading = true
        update()
        if let page = try? await account.boosts(chat, offset: next) {
            boosts += page.boosts
            total = page.total
            next = page.next
            await admin.load(page.boosts.compactMap { $0.object("source")?.int("user_id") })
        }
        loading = false
        guard !isClosed else { return }
        update()
    }

    static func counterWidth(_ count: String, _ texts: HostTexts) -> Double {
        let font = LoomShapedFont.systemFont(ofSize: 20, weight: .bold)
        let digit = texts.shape("boost.digit", [TextPiece("0", font, RGBA(1, 1, 1))], maxWidth: 1000).size.width
        return Double(digit) * Double(count.count) + 30 + 20
    }
    static func labelWidth(_ text: String, _ texts: HostTexts) -> Double {
        Double(texts.shape("boost.label", [TextPiece(text, LoomShapedFont.systemFont(ofSize: 13, weight: .medium), RGBA(1, 1, 1))], maxWidth: 1000).size.width)
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "channelBoostStats.state") { [unowned self] in
            let link = status?.string("boost_url") ?? ""
            return .record([
                "status": status.map { status in
                    let level = Int(status.int("level") ?? 0), count = Int(status.int("boost_count") ?? 0), next = Int(status.int("next_level_boost_count") ?? 0)
                    return .record(["level": .int(level), "boosts": .int(count), "current": .int(Int(status.int("current_level_boost_count") ?? 0)), "next": next > 0 ? .int(next) : .null,
                                    "counterWidth": .double(Self.counterWidth("\(count)", texts)), "levelLabelWidth": .double(Self.labelWidth(strings.filled("Boost.Badge.Level", "\(level)"), texts)),
                                    "premiumCount": .int(Int(status.int("premium_member_count") ?? 0)), "premiumFraction": .double(status.number("premium_member_percentage") / 100)])
                } ?? .null,
                "prepaid": .list((status?.objects("prepaid_giveaways") ?? []).map { giveaway in
                    let winners = Int(giveaway.int("winner_count") ?? 0), prize = giveaway.object("prize"), stars = prize?.type == "giveawayPrizeStars"
                    var fields: [String: Value] = ["id": .string("\(giveaway.fields["id"] ?? "")"), "quantity": .int(winners), "countArt": .string("avatar:letters:24:5:\(stars ? Int(giveaway.int("boost_count") ?? 0) : winners)")]
                    if stars { fields["stars"] = .int(Int(prize?.int("star_count") ?? 0)); fields["art"] = .string("icon.boostStats.stars") } else { fields["months"] = .int(Int(prize?.int("month_count") ?? 0)); fields["art"] = .string("icon.boostStats.gift") }
                    return .record(fields)
                }),
                "boosters": .list(boosts.map(booster)), "boosterCount": total.map { .int($0) } ?? .null, "loadingMore": .bool(loading), "canLoadMore": .bool(!next.isEmpty), "giftsAvailable": .bool(false),
                "link": .string(link), "premiumColors": .list(["#6B93FF", "#976FFF", "#E46ACE"].map { .string($0) }),
            ])
        }
        action(libraries, "channelBoostStats.showMore") { [weak self] _ in self?.run { await self?.more() } }
        action(libraries, "channelBoostStats.boost") { [weak self] args in
            guard let self, let status = self.status else { return }
            self.admin.openBoost(self.chat, status, onlyFeatures: Self.flag(args, 0)) { [weak self] in self?.run { await self?.again() } }
        }
        action(libraries, "channelBoostStats.giveaway") { [weak self] _ in
            guard let self else { return }
            self.admin.modals.info(text: self.strings("AlkuGram.Boosts.GiveawayElsewhere", fallback: "Giveaways are paid for. Set one up in Telegram on a phone or in AlkuGram for Mac."))
        }
        action(libraries, "channelBoostStats.openProfile") { [weak self] args in Int64(Self.text(args, 0)).map { self?.admin.onProfile?($0) } }
        action(libraries, "channelBoostStats.openGift") { [weak self] args in if let slug = Self.optional(args, 0), !slug.isEmpty { self?.admin.onOpenLink?("https://t.me/giftcode/" + slug) } }
        action(libraries, "channelBoostStats.copyLink") { [weak self] _ in self?.status?.string("boost_url").map { self?.admin.onCopy?($0) } }
        action(libraries, "channelBoostStats.shareLink") { [weak self] _ in self?.status?.string("boost_url").map { self?.admin.onShare?($0) } }
    }
    @MainActor private func again() async {
        status = (try? await account.boostStatus(chat)) ?? status
        boosts = []
        total = nil
        next = ""
        await more()
    }

    private func booster(_ boost: TDObject) -> Value {
        let source = boost.object("source"), user = source?.int("user_id") ?? 0, gift = source?.type == "chatBoostSourceGiftCode", giveaway = source?.type == "chatBoostSourceGiveaway"
        let expires = boost.int("expiration_date") ?? 0
        let slug = source?.string("gift_code") ?? ""
        var fields: [String: Value] = ["id": .string(boost.string("id") ?? ""), "slug": slug.isEmpty ? .null : .string(slug), "expires": .string(admin.date(expires, "dMMMy")), "multiplier": .int(max(1, Int(boost.int("count") ?? 1))),
                                       "giveaway": .bool(giveaway), "gift": .bool(gift)]
        if user != 0 {
            fields["peerId"] = .string("\(user)")
            fields["name"] = .string(admin.name(user))
            fields["avatar"] = .string(admin.avatar(user, 36))
        } else if let stars = source?.int("star_count"), stars > 0 {
            fields["stars"] = .int(Int(stars))
            fields["avatar"] = .string("icon.boostStats.stars")
        } else {
            fields["months"] = .int(Int((Double(expires - (boost.int("start_date") ?? 0)) / (86_400 * 30)).rounded()))
            fields["unclaimed"] = .bool(source?.bool("is_unclaimed") == true)
            fields["avatar"] = .string("icon.boostStats.gift")
        }
        return .record(fields)
    }
}

extension Admin {
    /// The Mac's boost window (boosts.overview.loom): boost the chat, or see what each level opens.
    public func openBoost(_ chat: Int64, _ status: TDObject, onlyFeatures: Bool = false, target: (kind: String, amount: Int) = ("basic", 0), done: (() -> Void)? = nil) {
        Task { @MainActor in
            let isChannel = rights(chat)?.isChannel == true
            let features = (try? await account.boostFeatures(isChannel: isChannel)) ?? TDObject("chatBoostFeatures")
            let slots = (try? await account.boostSlots()) ?? []
            await load(slots.compactMap { $0.int("currently_boosted_chat_id") }.filter { $0 != 0 })
            let page = AdminBoostPage(self, chat, status, features, slots, onlyFeatures: onlyFeatures, target: target)
            page.openModal(page) { _ in done?() }
            LoomTransaction.flush()
        }
    }
}

final class AdminBoostPage: AdminPage {
    private var status: TDObject, slots: [TDObject]
    private let texts = HostTexts()
    private var applying = false

    init(_ admin: Admin, _ chat: Int64, _ status: TDObject, _ features: TDObject, _ slots: [TDObject], onlyFeatures: Bool, target: (kind: String, amount: Int)) {
        self.status = status
        self.slots = slots
        super.init(admin, chat, "boosts.overview", ["boost", "account"])
        func level(_ key: String) -> Value { .int(Int(features.int("min_\(key)_boost_level") ?? 0)) }
        let levels = features.objects("features")
        var colors: [Value] = [], known = 0
        for entry in levels {
            let count = Int(entry.int("accent_color_count") ?? 0)
            if count > known { colors += Array(repeating: .int(Int(entry.int("level") ?? 0)), count: count - known); known = count }
        }
        let isGroup = rights?.isChannel != true
        state = [
            "peerTitle": .string(admin.title(chat)), "compactTitle": .string(admin.title(chat)), "avatar": .string(admin.avatar(chat, 30)), "group": .bool(isGroup), "peerId": .string("\(chat)"), "locationPeerId": .string("\(chat)"),
            "infoOnly": .bool(target.kind != "basic"), "creator": .bool(rights?.isCreator == true), "onlyFeatures": .bool(onlyFeatures), "target": .record(["kind": .string(target.kind), "amount": .int(target.amount)]),
            "boostLink": .string(status.string("boost_url") ?? ""),
            "settings": .record([
                "autoTranslation": level("automatic_translation"), "audioTranscription": level("speech_recognition"), "emojiPack": level("custom_emoji_sticker_set"),
                "profileColor": .int(levels.first { ($0.int("profile_accent_color_count") ?? 0) > 0 }.flatMap { $0.int("level") }.map { Int($0) } ?? 100), "profileIcon": level("profile_background_custom_emoji"),
                "linkIcon": level("background_custom_emoji"), "emojiStatus": level("emoji_status"), "wallpaper": level("chat_theme_background"), "customWallpaper": level("custom_background"),
                "noAds": level("sponsored_message_disable"), "nameColors": .list(colors),
            ]),
        ]
    }

    override func install(into libraries: LoomLibraries) {
        source(libraries, "boost.status") { [unowned self] in
            let next = Int(status.int("next_level_boost_count") ?? 0)
            return .record(["level": .int(Int(status.int("level") ?? 0)), "count": .int(Int(status.int("boost_count") ?? 0)), "floor": .int(Int(status.int("current_level_boost_count") ?? 0)), "next": next > 0 ? .int(next) : .null,
                            "boosted": .bool(!status.ids("applied_slot_ids").isEmpty), "slots": .list(slots.map {
                                let peer = $0.int("currently_boosted_chat_id") ?? 0
                                return .record(["id": .int(Int($0.int("slot_id") ?? 0)), "peerId": peer == 0 ? .null : .string("\(peer)")])
                            })])
        }
        source(libraries, "account.isPremium") { [unowned self] in .bool((account.store.options["is_premium"] as? Bool) == true) }
        libraries.implement("boost.levelLabelWidth") { [texts] args in .double(AdminBoostsPage.labelWidth(Self.text(args, 0), texts)) }
        libraries.implement("boost.counterWidth") { [texts] args in .double(AdminBoostsPage.counterWidth(Self.text(args, 0), texts)) }
        libraries.implementAction("boost.apply") { [weak self] args, call in
            defer { call.reply() }
            guard let self, !self.applying, let slot = Self.number(args, 0) else { return }
            guard self.slots.contains(where: { $0.int("slot_id") == Int64(slot) && ($0.int("currently_boosted_chat_id") ?? 0) == 0 }) else { call.send("applied", [.bool(false)]); return }
            self.applying = true
            Task { @MainActor in
                let done = await self.apply([Int64(slot)])
                self.applying = false
                call.send("applied", [.bool(done)])
                LoomTransaction.flush()
            }
        }
        action(libraries, "boost.reassign") { [weak self] _ in
            guard let self else { return }
            let page = AdminReassignPage(self.admin, self.chat, self.slots)
            page.openModal(page)
        }
        action(libraries, "boost.copyLink") { [weak self] _ in self?.status.string("boost_url").map { self?.admin.onCopy?($0) } }
        action(libraries, "boost.openPeer") { _ in }
        action(libraries, "boost.celebrate") { _ in }
        action(libraries, "boost.premium") { [weak self] _ in
            guard let self else { return }
            self.admin.modals.info(text: self.strings("AlkuGram.Boosts.Premium", fallback: "Only Telegram Premium subscribers can boost chats."))
        }
        action(libraries, "boost.giveaway") { [weak self] _ in
            guard let self else { return }
            self.admin.modals.info(text: self.strings("AlkuGram.Boosts.GiveawayElsewhere", fallback: "Giveaways are paid for. Set one up in Telegram on a phone or in AlkuGram for Mac."))
        }
    }
    @MainActor private func apply(_ ids: [Int64]) async -> Bool {
        guard let left = try? await account.boost(chat, slots: ids) else { return false }
        slots = left
        status = (try? await account.boostStatus(chat)) ?? status
        update()
        return true
    }
}

/// Moves boosts from other chats here (boost.reassign.loom).
final class AdminReassignPage: AdminPage {
    private let slots: [TDObject]
    init(_ admin: Admin, _ chat: Int64, _ slots: [TDObject]) {
        self.slots = slots.filter { let peer = $0.int("currently_boosted_chat_id") ?? 0; return peer != 0 && peer != chat }
        super.init(admin, chat, "boost.reassign", ["boostReassign", "time"])
    }
    override func install(into libraries: LoomLibraries) {
        implementClock(libraries)
        source(libraries, "boostReassign.state") { [unowned self] in
            .record(["ready": .bool(true), "title": .string(admin.title(chat)), "avatar": .string(admin.avatar(chat, 60)), "boostsPerGift": .int(Int(account.store.options["premium_gift_boost_count"] as? Int64 ?? 3)), "slots": .list(slots.map { slot in
                let peer = slot.int("currently_boosted_chat_id") ?? 0, cooldown = Int(slot.int("cooldown_until_date") ?? 0)
                return .record(["slot": .int(Int(slot.int("slot_id") ?? 0)), "peerId": .string("\(peer)"), "avatar": .string(admin.avatar(peer, 36)), "title": .string(admin.title(peer)),
                                "cooldownUntil": cooldown > 0 ? .int(cooldown) : .null, "expirationDate": .string(admin.date(slot.int("expiration_date") ?? 0, "dMMMy"))])
            })])
        }
        answering(libraries, "boostReassign.apply") { [weak self] args in
            guard let self else { return nil }
            let ids = (args.indices.contains(1) ? args[1].asList ?? [] : []).compactMap { $0.asDouble.map { Int64($0) } }, now = Int64(Date().timeIntervalSince1970)
            guard !ids.isEmpty, ids.allSatisfy({ id in self.slots.contains { $0.int("slot_id") == id && ($0.int("cooldown_until_date") ?? 0) <= now } }) else { return [.bool(false)] }
            return [.bool((try? await self.account.boost(self.chat, slots: ids)) != nil)]
        }
        action(libraries, "boostReassign.celebrate") { _ in }
    }
}
