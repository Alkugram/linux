import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import TDClient

/// The clock of the pages that count down (`time.now(interval, active)`): seconds since 1970, again every `interval`
/// milliseconds while `active`.
/// `time.now`: the clock some documents count down with.
func implementClock(_ libraries: LoomLibraries) {
    libraries.implementSource("time.now") { args, _, emit in
        let now = { Value.double(Date().timeIntervalSince1970) }
        emit(now())
        guard args.count < 2 || args[1] == .bool(true) else { return {} }
        let timer = Timer.scheduledTimer(withTimeInterval: max(args.first?.asDouble ?? 1000, 100) / 1000, repeats: true) { _ in emit(now()); LoomTransaction.flush() }
        return { timer.invalidate() }
    }
}

private let forever = Int(Int32.max)

/// What a link's editor shares between the list and the link's own card.
extension AdminPage {
    /// Opens the editor (invite.edit.loom) for a new link or one there is, then saves it; the link as TDLib answered.
    func editLink(_ link: TDObject?, done: @escaping (TDObject) -> Void) {
        guard rights?.canInviteByLink == true else { return }
        openModal(AdminLinkEditPage(admin, chat, link)) { [weak self] value in
            guard let self, case let .record(form)? = value else { return }
            let seconds = Int(form["date"]?.asDouble ?? Double(forever)), count = Int(form["count"]?.asDouble ?? Double(forever))
            let fee = form["fee"].flatMap { $0.isNull ? nil : Int($0.text) }
            self.run {
                await self.admin.change(self.chat) {
                    done(try await self.account.saveInviteLink(self.chat, link: link?.string("invite_link"), name: form["title"]?.text ?? "", expires: seconds >= forever ? 0 : Int(Date().timeIntervalSince1970) + seconds,
                                                               limit: count >= forever ? 0 : count, byRequest: form["approval"] == .bool(true), stars: (fee ?? 0) > 0 ? fee : nil))
                }
            }
        }
    }
}

// MARK: - The list (invite.links.loom)

public final class AdminLinksPage: AdminPage {
    /// Whose links: the account's own, or another administrator's (the owner looks at them).
    let creator: Int64
    private let isOther: Bool
    private var active: [TDObject]?, revoked: [TDObject] = []
    private var activeTotal = 0, revokedTotal = 0
    private var creators: [(id: Int64, count: Int)] = []
    private var joined: [Int64] = []
    private var isLoading = false

    init(_ admin: Admin, _ chat: Int64, creator: Int64? = nil) {
        let me = admin.account.store.myId ?? 0
        self.creator = creator ?? me
        isOther = creator != nil && creator != me
        super.init(admin, chat, "invite.links", ["inviteLinks", "time"])
        if isOther { title = admin.name(self.creator) }
    }

    override func start() { run { [self] in await admin.reload(chat); await read() } }

    private var primary: TDObject? { isOther ? active?.first { $0.bool("is_primary") } : full?.object("invite_link") }

    @MainActor func read() async {
        guard let rights, rights.canInviteByLink else { return }
        async let first = try? account.inviteLinks(chat, creator: creator, revoked: false), second = try? account.inviteLinks(chat, creator: creator, revoked: true)
        let pages = await (first ?? (links: [], total: 0), second ?? (links: [], total: 0))
        (active, activeTotal, revoked, revokedTotal) = (pages.0.links, pages.0.total, pages.1.links, pages.1.total)
        if rights.isCreator, !isOther {
            let counts = (try? await account.inviteLinkCounts(chat)) ?? []
            creators = counts.compactMap { count in
                guard let id = count.int("user_id"), id != creator, let links = count.int("invite_link_count"), links > 0 else { return nil }
                return (id, Int(links))
            }
            await admin.load(creators.map(\.id))
        }
        if let primary, (primary.int("member_count") ?? 0) > 0, let link = primary.string("invite_link"), let page = try? await account.inviteLinkMembers(chat, link, limit: 3) {
            joined = page.members.compactMap { $0.int("user_id") }
            await admin.load(joined)
        }
        update()
    }
    func loadMore() {
        guard !isLoading, let active, canLoadMore else { return }
        isLoading = true
        run { [self] in
            if active.count < activeTotal {
                let page = (try? await account.inviteLinks(chat, creator: creator, revoked: false, after: active.last)) ?? (links: [], total: 0)
                self.active = active + page.links
                activeTotal = page.links.isEmpty ? active.count : page.total
            } else {
                let page = (try? await account.inviteLinks(chat, creator: creator, revoked: true, after: revoked.last)) ?? (links: [], total: 0)
                revoked += page.links
                revokedTotal = page.links.isEmpty ? revoked.count : page.total
            }
            isLoading = false
            update()
        }
    }
    private var canLoadMore: Bool { (active?.count ?? 0) < activeTotal || revoked.count < revokedTotal }

    static func value(_ link: TDObject) -> Value {
        func some(_ field: String) -> Value { (link.int(field) ?? 0) > 0 ? .double(Double(link.int(field) ?? 0)) : .null }
        let name = link.string("name") ?? ""
        return .record([
            "url": .string(link.string("invite_link") ?? ""), "title": name.isEmpty ? .null : .string(name), "permanent": .bool(link.bool("is_primary")), "revoked": .bool(link.bool("is_revoked")),
            "approval": .bool(link.bool("creates_join_request")), "paid": .bool(link.object("subscription_pricing") != nil), "expires": some("expiration_date"),
            "start": (link.int("edit_date") ?? 0) > 0 ? some("edit_date") : some("date"), "limit": some("member_limit"), "joined": some("member_count"), "requested": some("pending_join_request_count"),
        ])
    }
    private func link(_ url: String) -> TDObject? { ([primary].compactMap { $0 } + (active ?? []) + revoked).first { $0.string("invite_link") == url } }

    override public func install(into libraries: LoomLibraries) {
        implementClock(libraries)
        source(libraries, "inviteLinks.state") { [unowned self] in
            guard let rights, full != nil else { return .record(["ready": .bool(false)]) }
            let main = primary?.string("invite_link"), name = rights.isPublic ? account.store.chats[chat].flatMap { _ in account.store.supergroups[rights.groupId]?.object("usernames")?.strings("active_usernames").first } : nil
            return .record([
                "ready": .bool(true), "isAdmin": .bool(isOther), "adminTitle": isOther ? .string(admin.name(creator)) : .null, "peerTitle": .string(admin.title(chat)), "isChannel": .bool(rights.isChannel),
                "adminIsBot": .bool(isOther && admin.isBot(creator)), "totalCount": .double(Double(activeTotal)), "primary": primary.map(Self.value) ?? .null,
                "publicURL": name.map { .string("https://t.me/" + $0) } ?? .null, "publicLabel": name.map { .string("t.me/" + $0) } ?? .null,
                "active": active.map { .list($0.filter { $0.string("invite_link") != main }.map(Self.value)) } ?? .null, "revoked": .list(revoked.map(Self.value)),
                "creators": .list(creators.map { .record(["id": .string("\($0.id)"), "title": .string(admin.name($0.id)), "count": .double(Double($0.count)), "avatar": .string(admin.avatar($0.id, 30))]) }),
                "joined": .list(joined.map { .string(admin.avatar($0, 30)) }), "canLoadMore": .bool(canLoadMore),
            ])
        }
        libraries.implement("inviteLinks.shortNumber") { .string(Admin.short(Int($0.first?.asDouble ?? 0))) }
        libraries.implement("inviteLinks.expiryUnits") { args in
            let seconds = args.first?.asDouble ?? 0
            return .double((seconds / (args.count > 1 && args[1] == .bool(true) ? 604_800 : 86400)).rounded(.up))
        }
        action(libraries, "inviteLinks.navigationLabel") { _ in }
        action(libraries, "inviteLinks.loadMore") { [weak self] _ in self?.loadMore() }
        action(libraries, "inviteLinks.copy") { [weak self] args in self?.admin.onCopy?(Self.text(args, 0)) }
        action(libraries, "inviteLinks.share") { [weak self] args in self?.admin.onShare?(Self.text(args, 0)) }
        action(libraries, "inviteLinks.showQR") { [weak self] args in if let self { self.admin.onQR?(Self.text(args, 0), self.chat) } }
        action(libraries, "inviteLinks.open") { [weak self] args in
            guard let self, let link = self.link(Self.text(args, 0)) else { return }
            self.openModal(AdminLinkPage(self.admin, self.chat, link) { [weak self] in self?.run { await self?.read() } })
        }
        action(libraries, "inviteLinks.openAdmin") { [weak self] args in
            guard let self, self.rights?.isCreator == true, let id = Int64(Self.text(args, 0)) else { return }
            self.admin.push(AdminLinksPage(self.admin, self.chat, creator: id))
        }
        libraries.implementAction("inviteLinks.create") { [weak self] args, call in
            self?.editLink(nil) { link in
                call.send(Self.text(args, 0), [.string(link.string("invite_link") ?? "")])
                self?.run { await self?.read() }
            }
            call.reply()
        }
        libraries.implementAction("inviteLinks.edit") { [weak self] args, call in
            if let link = self?.link(Self.text(args, 0)), !link.bool("is_primary"), !link.bool("is_revoked") {
                self?.editLink(link) { _ in
                    call.send(Self.text(args, 1), [])
                    self?.run { await self?.read() }
                }
            }
            call.reply()
        }
        saving(libraries, "inviteLinks.revoke", event: 1) { page, args in
            guard let link = page.link(Self.text(args, 0)), !link.bool("is_revoked") else { return false }
            return await page.revoke(link)
        }
        saving(libraries, "inviteLinks.delete", event: 1) { page, args in
            guard let link = page.link(Self.text(args, 0)), link.bool("is_revoked"), let url = link.string("invite_link") else { return false }
            guard await page.admin.confirm(page.strings("ManageLinks.Delete"), url, ok: page.strings("ManageLinks.Delete")) else { return false }
            return await page.admin.change(page.chat) { try await page.account.deleteRevokedLink(page.chat, url) }
        }
        saving(libraries, "inviteLinks.deleteAll", event: 0) { page, _ in
            await page.admin.change(page.chat) { try await page.account.deleteAllRevokedLinks(page.chat, creator: page.creator) }
        }
    }
    /// An action that changes the links, says so with its event and reads them again.
    private func saving(_ libraries: LoomLibraries, _ name: String, event: Int, _ body: @escaping @MainActor (AdminLinksPage, [Value]) async -> Bool) {
        libraries.implementAction(name) { [weak self] args, call in
            self?.run {
                guard let self, self.rights?.canInviteByLink == true, await body(self, args) else { return }
                call.send(Self.text(args, event), [])
                await self.read()
            }
            call.reply()
        }
    }
}

extension AdminPage {
    /// The link stops working; a primary one is replaced by a new one. The document asked before.
    @MainActor func revoke(_ link: TDObject) async -> Bool {
        guard rights?.canInviteByLink == true, let url = link.string("invite_link") else { return false }
        return await admin.change(chat) { [self] in
            if link.bool("is_primary"), link.int("creator_user_id") == account.store.myId { _ = try await account.replacePrimaryLink(chat) } else { try await account.revokeInviteLink(chat, url) }
        }
    }
}

// MARK: - A link's editor (invite.edit.loom)

public final class AdminLinkEditPage: AdminPage {
    init(_ admin: Admin, _ chat: Int64, _ link: TDObject?) {
        super.init(admin, chat, "invite.edit", ["inviteEdit", "navigate"])
        guard let link else { return }
        let now = Int64(Date().timeIntervalSince1970), expires = link.int("expiration_date") ?? 0, limit = link.int("member_limit") ?? 0, stars = link.object("subscription_pricing")?.int("star_count") ?? 0
        state = ["isEditing": .bool(true), "expires": .double(Double(expires > 0 ? max(expires - now, 1) : Int64(forever))), "uses": .double(Double(limit > 0 ? limit : Int64(forever))),
                 "approval": .bool(link.bool("creates_join_request")), "name": .string(link.string("name") ?? ""), "feeOn": .bool(stars > 0), "fee": .string(stars > 0 ? "\(stars)" : "")]
    }

    private func option(_ name: String) -> Int? { (account.store.options[name] as? NSNumber)?.intValue }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "inviteEdit.peer") { [unowned self] in .record(["ready": .bool(rights != nil), "isPublic": .bool(rights?.isPublic == true), "channel": .bool(rights?.isChannel == true)]) }
        source(libraries, "inviteEdit.maxFee") { [unowned self] in .double(Double(option("subscription_star_count_max") ?? 2500)) }
        libraries.implement("inviteEdit.usd") { [weak self] args in
            let stars = args.first?.asDouble ?? 0, cents = Double(self?.option("thousand_star_to_usd_rate") ?? 1300), price = stars * cents / 100_000
            guard stars > 0 else { return .string("") }
            return .string("~$" + String(format: price == price.rounded() ? "%.0f" : "%.2f", price) + "/" + (self?.strings("Stars.Subscription.Period.Month", fallback: "month") ?? "month"))
        }
        libraries.implement("inviteEdit.number") { .string(Admin.short(Int($0.first?.asDouble ?? 0))) }
        libraries.implement("inviteEdit.expiry") { [weak self] args in
            .string(self?.admin.date(Int64(Date().timeIntervalSince1970) + Int64(args.first?.asDouble ?? 0)) ?? "")
        }
        libraries.implementAction("inviteEdit.pickDate") { [weak self] args, call in
            let seconds = Self.number(args, 1) ?? forever
            let start = Date().addingTimeInterval(TimeInterval(seconds >= forever ? 604_800 : seconds))
            if let self {
                self.admin.modals.onPickDate?(start, self.strings("EditInvitation.ExpiryDate"), self.strings("Modal.Save", fallback: "Save")) { date in
                    call.send(Self.text(args, 0), [.double(max(date.timeIntervalSinceNow.rounded(), 60))])
                    LoomTransaction.flush()
                }
            }
            call.reply()
        }
        libraries.implementAction("inviteEdit.pickCount") { [weak self] args, call in
            let count = Self.number(args, 1) ?? forever
            self?.run {
                guard let self else { return }
                let form = ModalForm(title: self.strings("EditInvitation.NumberOfUsers"), sections: [.init(rows: [.text("count", placeholder: self.strings("EditInvitation.Unlimited"), value: count >= forever ? "" : "\(count)", limit: 5, allow: "0123456789")])], ok: self.strings("Modal.Save", fallback: "Save"))
                guard let values = await self.admin.modals.form(form) else { return }
                let picked = Int(values.text("count")) ?? 0
                call.send(Self.text(args, 0), [picked > 0 ? .double(Double(min(picked, 99999))) : .null])
            }
            call.reply()
        }
        action(libraries, "navigate.link") { [weak self] args in self?.admin.onOpenLink?(Self.text(args, 0)) }
    }
}

// MARK: - A link and who came by it (invite.details.loom)

public final class AdminLinkPage: AdminPage {
    private var link: TDObject
    private let changed: () -> Void
    private var joined: [TDObject] = [], requested: [TDObject] = []
    private var joinedTotal = 0, requestedTotal = 0
    private var isLoading = false, isRead = false
    private var url: String { link.string("invite_link") ?? "" }

    init(_ admin: Admin, _ chat: Int64, _ link: TDObject, changed: @escaping () -> Void) {
        self.link = link
        self.changed = changed
        super.init(admin, chat, "invite.details", ["inviteDetails", "time"])
    }

    override func start() {
        run { [self] in
            if let fresh = try? await account.inviteLink(chat, url) { link = fresh }
            await admin.load([link.int("creator_user_id") ?? 0].filter { $0 != 0 })
            await load("requested")
            await load("joined")
            isRead = true
            update()
        }
    }
    @MainActor private func load(_ kind: String) async {
        if kind == "requested" {
            guard (link.int("pending_join_request_count") ?? 0) > 0 || !requested.isEmpty else { return }
            let page = (try? await account.joinRequests(chat, link: url, after: requested.last)) ?? (requests: [], total: 0)
            requested += page.requests
            requestedTotal = page.requests.isEmpty ? requested.count : page.total
            await admin.load(page.requests.compactMap { $0.int("user_id") })
        } else {
            guard (link.int("member_count") ?? 0) > 0 || !joined.isEmpty else { return }
            let page = (try? await account.inviteLinkMembers(chat, url, after: joined.last)) ?? (members: [], total: 0)
            joined += page.members
            joinedTotal = page.members.isEmpty ? joined.count : page.total
            await admin.load(page.members.compactMap { $0.int("user_id") })
        }
    }

    override public func install(into libraries: LoomLibraries) {
        implementClock(libraries)
        source(libraries, "inviteDetails.data") { [unowned self] in
            func some(_ field: String) -> Value { (link.int(field) ?? 0) > 0 ? .double(Double(link.int(field) ?? 0)) : .null }
            func person(_ item: TDObject, _ date: String) -> Value {
                let id = item.int("user_id") ?? 0
                return .record(["id": .string("\(id)"), "date": .double(Double(item.int(date) ?? 0)), "avatar": .string(admin.avatar(id, 30)), "title": .string(admin.name(id)), "viaFolder": .bool(item.bool("via_chat_folder_invite_link")), "anonymous": .bool(false)])
            }
            let creator = link.int("creator_user_id") ?? 0, user = account.store.users[creator]?.raw, stars = link.object("subscription_pricing")?.int("star_count") ?? 0
            let cents = Double((account.store.options["thousand_star_to_usd_rate"] as? NSNumber)?.intValue ?? 1300)
            return .record([
                "link": .string(url), "revoked": .bool(link.bool("is_revoked")), "permanent": .bool(link.bool("is_primary")), "expiresAt": some("expiration_date"), "usageLimit": some("member_limit"), "usedCount": some("member_count"),
                "admin": creator == 0 ? .null : .record(["id": .string("\(creator)"), "date": .double(Double(link.int("date") ?? 0)), "title": .null, "viaFolder": .bool(false),
                                                         "user": .record(["firstName": .string(user?.string("first_name") ?? admin.name(creator)), "lastName": user?.string("last_name").flatMap { $0.isEmpty ? nil : .string($0) } ?? .null, "phone": .null, "anonymous": .bool(false), "isBot": .bool(admin.isBot(creator))])]),
                "pricing": stars > 0 ? .record(["stars": .string("\(stars)"), "nanos": .double(0), "usdPerStar": .double(cents / 100_000)]) : .null,
                "joinedCount": .double(Double(max(joinedTotal, Int(link.int("member_count") ?? 0)))), "requestedCount": .double(Double(max(requestedTotal, Int(link.int("pending_join_request_count") ?? 0)))),
                "joined": .list(joined.map { person($0, "joined_chat_date") }), "requested": .list(requested.map { person($0, "date") }),
                "moreJoined": .bool(isRead && joined.count < joinedTotal), "moreRequested": .bool(isRead && requested.count < requestedTotal),
            ])
        }
        libraries.implement("inviteDetails.dateTime") { [weak self] args in .string(self?.admin.date(Int64(args.first?.asDouble ?? 0)) ?? "") }
        action(libraries, "inviteDetails.loadMore") { [weak self] args in
            guard let self, self.isRead, !self.isLoading else { return }
            self.isLoading = true
            self.run { await self.load(Self.text(args, 0)); self.isLoading = false; self.update() }
        }
        action(libraries, "inviteDetails.copy") { [weak self] _ in if let self { self.admin.onCopy?(self.url) } }
        action(libraries, "inviteDetails.share") { [weak self] _ in if let self { self.admin.onShare?(self.url) } }
        action(libraries, "inviteDetails.showQR") { [weak self] _ in if let self { self.admin.onQR?(self.url, self.chat) } }
        action(libraries, "inviteDetails.edit") { [weak self] _ in
            guard let self, !self.link.bool("is_primary"), !self.link.bool("is_revoked") else { return }
            let changed = self.changed
            self.editLink(self.link) { _ in changed() }
        }
        libraries.implementAction("inviteDetails.revoke") { [weak self] args, call in
            if let self, !self.link.bool("is_revoked") {
                let changed = self.changed, link = self.link
                self.run { if await self.revoke(link) { changed() } }
                call.send(Self.text(args, 0), [])
            }
            call.reply()
        }
        action(libraries, "inviteDetails.openProfile") { [weak self] args in if let id = Int64(Self.text(args, 0)) { self?.admin.onProfile?(id) } }
    }
}

// MARK: - Join requests (invitelinks.joinrequests.loom)

public final class AdminRequestsPage: AdminPage {
    private struct Found { var requests: [TDObject] = [], total = 0, ready = false }
    private var all = Found(), found = Found()
    private var search: (query: String, emit: (Value) -> Void)?
    private var isLoading = false

    public init(_ admin: Admin, _ chat: Int64) { super.init(admin, chat, "invitelinks.joinrequests", ["RequestJoinMemberList", "inviteDetails"]) }

    override func start() { run { [self] in await admin.reload(chat); await read() } }

    @MainActor func read() async {
        guard rights?.canInviteByLink == true else { return }
        all = await page("", after: nil, Found())
        update()
    }
    @MainActor private func page(_ query: String, after: TDObject?, _ old: Found) async -> Found {
        let page = (try? await account.joinRequests(chat, query: query, after: after)) ?? (requests: [], total: 0)
        await admin.load(page.requests.compactMap { $0.int("user_id") })
        return Found(requests: old.requests + page.requests, total: page.requests.isEmpty ? old.requests.count : max(page.total, old.requests.count + page.requests.count), ready: true)
    }
    private func value(_ requests: [TDObject]) -> Value {
        .list(requests.map { request in
            let id = request.int("user_id") ?? 0, bio = request.string("bio") ?? ""
            return .record(["id": .string("\(id)"), "avatar": .string(admin.avatar(id, 40)), "title": .string(admin.name(id)), "about": bio.isEmpty ? .null : .string(bio), "date": .string(admin.date(request.int("date") ?? 0))])
        })
    }
    private var searchValue: Value {
        guard let query = search?.query, !query.isEmpty else { return .null }
        return .record(["query": .string(query), "ready": .bool(found.ready), "count": .double(Double(found.total)), "requests": value(found.requests)])
    }
    override public func update() {
        search?.emit(searchValue)
        super.update()
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "RequestJoinMemberList.state") { [unowned self] in
            .record(["ready": .bool(true), "hasChat": .bool(rights != nil), "channel": .bool(rights?.isChannel == true), "loaded": .bool(all.ready), "count": .double(Double(all.total)), "requests": value(all.requests)])
        }
        libraries.implementSource("RequestJoinMemberList.search") { [weak self] args, _, emit in
            guard let self else { return {} }
            let query = Self.text(args, 0)
            self.search = (query, emit)
            self.found = Found()
            emit(self.searchValue)
            guard !query.isEmpty else { return {} }
            self.run {
                let page = await self.page(query, after: nil, Found())
                guard self.search?.query == query else { return }
                self.found = page
                self.update()
            }
            return {}
        }
        action(libraries, "RequestJoinMemberList.review") { [weak self] args in
            if let id = Int64(Self.text(args, 0)) { let approve = Self.flag(args, 1); self?.run { await self?.review(id, approve) } }
        }
        action(libraries, "RequestJoinMemberList.reviewAll") { [weak self] args in let approve = Self.flag(args, 0); self?.run { await self?.reviewAll(approve) } }
        action(libraries, "RequestJoinMemberList.loadMore") { [weak self] args in
            guard let self, !self.isLoading else { return }
            let query = Self.text(args, 0), old = query.isEmpty ? self.all : self.found
            guard old.ready, old.requests.count < old.total else { return }
            self.isLoading = true
            self.run {
                let page = await self.page(query, after: old.requests.last, old)
                if query.isEmpty { self.all = page } else if self.search?.query == query { self.found = page }
                self.isLoading = false
                self.update()
            }
        }
        action(libraries, "RequestJoinMemberList.openInviteLinks") { [weak self] _ in if let self { self.admin.push(AdminLinksPage(self.admin, self.chat)) } }
        action(libraries, "inviteDetails.openProfile") { [weak self] args in if let id = Int64(Self.text(args, 0)) { self?.admin.onProfile?(id) } }
        // The document names no other function of `inviteDetails`.
    }

    @MainActor func review(_ user: Int64, _ approve: Bool) async {
        guard rights?.canInviteByLink == true else { return }
        do { try await account.answerJoinRequest(chat, user, approve: approve) } catch { admin.fail(error); await read(); return }
        for keyPath in [\AdminRequestsPage.all, \.found] where self[keyPath: keyPath].requests.contains(where: { $0.int("user_id") == user }) {
            self[keyPath: keyPath].requests.removeAll { $0.int("user_id") == user }
            self[keyPath: keyPath].total -= 1
        }
        admin.onChanged?(chat)
        update()
    }
    /// Asks, then lets everyone in or turns everyone away.
    @MainActor func reviewAll(_ approve: Bool) async {
        guard rights?.canInviteByLink == true, all.total > 0 else { return }
        let what = strings(approve ? "RequestJoin.List.Approve.All" : "RequestJoin.List.Dismiss.All")
        guard await admin.confirm(what, strings.plural("RequestJoin.List.ListHeader", all.total), ok: what, destructive: !approve) else { return }
        if await admin.change(chat, { [self] in try await account.answerAllJoinRequests(chat, approve: approve) }) { await read() }
    }
}
