import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Affiliate programs (the Mac's affiliate.programs, affiliate.program and affiliate.link): the ones to join, the ones
/// joined by the account, a bot of one's own or a channel, and their referral links. Nothing here costs anything.
extension Account {
    /// Who earns: the account itself, a bot of its own, or a channel.
    func affiliate(_ peer: Int64) -> [String: Any] {
        if peer == store.myId { return ["@type": "affiliateTypeCurrentUser"] }
        if store.users[peer] != nil { return ["@type": "affiliateTypeBot", "user_id": peer] }
        return ["@type": "affiliateTypeChannel", "chat_id": peer]
    }
}

private enum Affiliate {
    /// The documents' months: Int32.max stands for a program without an end.
    static func months(_ parameters: TDObject?) -> Value {
        let months = Int(parameters?.int("month_count") ?? 0)
        return .int(months == 0 ? Int(Int32.max) : months)
    }
    static func commission(_ parameters: TDObject?) -> Value { .int(Int(parameters?.int("commission_per_mille") ?? 0)) }
    static func link(_ admin: Admin, _ connected: TDObject) -> Value {
        // Linux: "disc", what the white chain lies on: the dark Monochrome's accent is white too.
        let palette = admin.settings?.palette
        return .record(["disc": .string(palette?.isMonochrome == true && palette?.isDark == true ? "track" : "accent"), "url": .string(connected.string("url") ?? ""), "participants": .int(Int(connected.int("user_count") ?? 0))])
    }
}

public final class AdminAffiliatePage: AdminPage {
    private static let orders = ["profitability": "Profitability", "date": "CreationDate", "revenue": "Revenue"]
    private struct List { var programs: [TDObject] = [], next: String? = "", loading = false }
    private var connected: [TDObject] = []
    private var lists: [String: List] = [:]

    public init(_ admin: Admin, _ peer: Int64) { super.init(admin, peer, "affiliate.programs", ["affiliate"]) }

    override func start() {
        run { [self] in await loadConnected() }
        for order in Self.orders.keys { load(order) }
    }

    @MainActor private func loadConnected() async {
        var all: [TDObject] = [], offset = ""
        repeat {
            guard let page = try? await account.client.request(TDObject("getConnectedAffiliatePrograms", ["affiliate": account.affiliate(chat), "offset": offset, "limit": 100])) else { break }
            all += page.objects("programs").filter { !$0.bool("is_disconnected") }
            offset = page.objects("programs").isEmpty ? "" : page.string("next_offset") ?? ""
        } while !offset.isEmpty && all.count < 1000
        await admin.load(all.compactMap { $0.int("bot_user_id") })
        connected = all
        if !isClosed { update() }
    }

    private func load(_ order: String) {
        guard let type = Self.orders[order] else { return }
        let list = lists[order] ?? List()
        guard !list.loading, let next = list.next else { return }
        lists[order, default: List()].loading = true
        run { [self] in
            let request = TDObject("searchAffiliatePrograms", ["affiliate": account.affiliate(chat), "sort_order": ["@type": "affiliateProgramSortOrder" + type], "offset": next, "limit": 50])
            let page = try? await account.client.request(request)
            let found = page?.objects("programs") ?? []
            await admin.load(found.compactMap { $0.int("bot_user_id") })
            var list = lists[order] ?? List()
            let known = Set(list.programs.compactMap { $0.int("bot_user_id") })
            list.programs += found.filter { !known.contains($0.int("bot_user_id") ?? 0) }
            list.next = page?.string("next_offset").flatMap { $0.isEmpty || found.isEmpty ? nil : $0 }
            list.loading = false
            lists[order] = list
            if !isClosed { update() }
        }
    }

    private func row(_ program: TDObject, _ parameters: TDObject?, link: String?, id: String) -> Value {
        let bot = program.int("bot_user_id") ?? 0
        return .record(["id": .string(id), "peerId": .string("\(bot)"), "title": .string(admin.name(bot)), "avatar": .string(admin.avatar(bot, 36)), "commission": Affiliate.commission(parameters), "bonus": .int(0),
                        "months": Affiliate.months(parameters), "linkURL": link.map { .string($0) } ?? .null])
    }
    private func program(_ id: String) -> TDObject? { connected.first { "connected:" + ($0.string("url") ?? "") == id } }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "affiliate.programs") { [unowned self] in
            let links = Dictionary(connected.map { ($0.int("bot_user_id") ?? 0, $0.string("url") ?? "") }) { first, _ in first }
            return .record([
                "connected": .list(connected.map { row($0, $0.object("parameters"), link: $0.string("url"), id: "connected:" + ($0.string("url") ?? "")) }),
                "suggested": .record(lists.mapValues { list in
                    .list(list.programs.map { row($0, $0.object("info")?.object("parameters"), link: links[$0.int("bot_user_id") ?? 0], id: "\($0.int("bot_user_id") ?? 0)") })
                }),
            ])
        }
        action(libraries, "affiliate.loadMore") { [weak self] args in self?.load(Self.text(args, 0)) }
        action(libraries, "affiliate.openApp") { [weak self] args in if let bot = Int64(Self.text(args, 0)) { self?.admin.onProfile?(bot) } }
        action(libraries, "affiliate.openProgram") { [weak self] args in
            guard let self, let program = self.lists[Self.text(args, 0)]?.programs.first(where: { "\($0.int("bot_user_id") ?? 0)" == Self.text(args, 1) }) else { return }
            self.openModal(AdminAffiliateProgramPage(self.admin, self.chat, program) { [weak self] joined in self?.joined(joined) })
        }
        action(libraries, "affiliate.openLink") { [weak self] args in if let self, let program = self.program(Self.text(args, 0)) { self.openModal(AdminAffiliateLinkPage(self.admin, self.chat, program)) } }
        libraries.implementAction("affiliate.copyLink") { [weak self] args, call in
            if let url = self?.program(Self.text(args, 0))?.string("url") {
                self?.admin.onCopy?(url)
                call.send(Self.text(args, 1), [])
            }
            call.reply()
        }
        action(libraries, "affiliate.leave") { [weak self] args in
            guard let self, let url = self.program(Self.text(args, 0))?.string("url") else { return }
            self.run {
                do { _ = try await self.account.client.request(TDObject("disconnectAffiliateProgram", ["affiliate": self.account.affiliate(self.chat), "url": url])) } catch { return self.admin.fail(error) }
                self.connected.removeAll { $0.string("url") == url }
                self.update()
            }
        }
    }

    private func joined(_ program: TDObject) {
        connected.removeAll { $0.int("bot_user_id") == program.int("bot_user_id") }
        connected.insert(program, at: 0)
        update()
    }
}

/// What a program gives, and Join (affiliate.program.loom).
final class AdminAffiliateProgramPage: AdminPage {
    private let program: TDObject
    private let joined: (TDObject) -> Void

    init(_ admin: Admin, _ peer: Int64, _ program: TDObject, joined: @escaping (TDObject) -> Void) {
        self.program = program
        self.joined = joined
        super.init(admin, peer, "affiliate.program", ["affiliateProgram", "navigate"])
    }

    override func install(into libraries: LoomLibraries) {
        let bot = program.int("bot_user_id") ?? 0, info = program.object("info"), parameters = info?.object("parameters"), revenue = info?.object("daily_revenue_per_user_amount")
        source(libraries, "affiliateProgram.programPreview") { [unowned self] in
            let users = account.store.users[bot]?.raw.object("type")?.int("active_user_count") ?? 0
            return .record(["botName": .string(admin.name(bot)), "botAvatar": .string(admin.avatar(bot, 80)), "peerAvatar": .string(admin.avatar(chat, 80)), "commission": Affiliate.commission(parameters),
                            "duration": Affiliate.months(parameters), "monthlyUsers": users > 0 ? .int(Int(users)) : .null,
                            "revenue": .record(["whole": .int(Int(revenue?.int("star_count") ?? 0)), "nanos": .int(Int(revenue?.int("nanostar_count") ?? 0))])])
        }
        answering(libraries, "affiliateProgram.join") { [weak self] _ in
            guard let self else { return nil }
            do {
                self.joined(try await self.account.client.request(TDObject("connectAffiliateProgram", ["affiliate": self.account.affiliate(self.chat), "bot_user_id": bot])))
                return [.string("connected")]
            } catch { return [.string("failed")] }
        }
        action(libraries, "navigate.link") { [weak self] args in self?.admin.onOpenLink?(Self.text(args, 0)) }
    }
}

/// The referral link of a joined program (affiliate.link.loom), for the account or another of its earners.
final class AdminAffiliateLinkPage: AdminPage {
    private let bot: Int64
    private var choices: [Int64] = []

    init(_ admin: Admin, _ peer: Int64, _ program: TDObject) {
        bot = program.int("bot_user_id") ?? 0
        super.init(admin, peer, "affiliate.link", ["affiliateLink", "navigate"])
        let parameters = program.object("parameters")
        state = ["bot": .string(admin.name(bot)), "commission": Affiliate.commission(parameters), "months": Affiliate.months(parameters), "link": Affiliate.link(admin, program)]
    }

    /// The account, its bots and the channels it posts in.
    override func start() {
        run { [self] in
            let bots = ((try? await account.client.request(TDObject("getOwnedBots")))?.ints("user_ids") ?? []).filter { $0 != bot }
            await admin.load(bots)
            let channels = account.store.chats.keys.filter { account.chatRights($0).map { $0.isChannel && ($0.isCreator || $0.rights.contains("postMessages")) } ?? false }
            choices = [account.store.myId ?? 0] + bots + channels.sorted { admin.name($0) < admin.name($1) }
            update()
        }
    }
    private func peer(_ id: Int64) -> Value { .record(["id": .string("\(id)"), "title": .string(admin.name(id)), "avatar": .string(admin.avatar(id, 26))]) }

    override func install(into libraries: LoomLibraries) {
        source(libraries, "affiliateLink.recipients") { [unowned self] in .record(["initial": peer(chat), "choices": .list(choices.map { .string("\($0)") })]) }
        libraries.implementAction("affiliateLink.recipientMenu") { [weak self] args, call in
            guard let self else { return call.reply() }
            let event = Self.text(args, 0), selected = Self.text(args, 1)
            self.admin.onMenu?(self.choices.map { MenuItem("\($0)", "", self.admin.name($0), icon: "\($0)" == selected ? "menu_check_selected" : "") }) { call.send(event, [.string($0)]) }
            call.reply()
        }
        answering(libraries, "affiliateLink.connect") { [weak self] args in
            guard let self, let id = Int64(Self.text(args, 1)), self.choices.contains(id) else { return [.null, .null] }
            do {
                let request = TDObject("connectAffiliateProgram", ["affiliate": self.account.affiliate(id), "bot_user_id": self.bot])
                return [self.peer(id), Affiliate.link(self.admin, try await self.account.client.request(request))]
            } catch { return [.null, .null] }
        }
        action(libraries, "affiliateLink.copyLink") { [weak self] args in self?.admin.onCopy?(Self.text(args, 0)) }
        libraries.implement("affiliateLink.displayLink") { .string(String(($0.first?.text ?? "").prefix(16_384))) }
        libraries.implement("affiliateLink.replacePlaceholder") { args in
            args.count == 3 ? .string(args[0].text.replacingOccurrences(of: args[1].text, with: args[2].text)) : .null
        }
        action(libraries, "navigate.link") { [weak self] args in self?.admin.onOpenLink?(Self.text(args, 0)) }
    }
}
