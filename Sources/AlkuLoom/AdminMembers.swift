import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import TDClient

/// A list of members read page by page, by TDLib's filter.
struct MemberList {
    var filter: String
    var query = ""
    var members: [TDObject] = []
    var total = 0
    var isLoaded = false
    var isLoading = false
    var hasMore: Bool { members.count < total }

    @MainActor mutating func add(_ page: (members: [TDObject], total: Int)) {
        let known = Set(members.map(Admin.peer))
        members += page.members.filter { !known.contains(Admin.peer($0)) }
        total = page.members.isEmpty ? members.count : page.total
        isLoaded = true
        isLoading = false
    }
}

extension Admin {
    static func status(_ member: TDObject) -> TDObject? { member.object("status") }
    static func isOwner(_ member: TDObject) -> Bool { status(member)?.type == "chatMemberStatusCreator" }
    static func isAdmin(_ member: TDObject) -> Bool { ["chatMemberStatusCreator", "chatMemberStatusAdministrator"].contains(status(member)?.type ?? "") }
    /// The account may take the member's rights or the member away: never the owner or itself; an administrator only when
    /// it made them one (or owns the chat).
    func canTouch(_ member: TDObject, _ rights: ChatRights) -> Bool {
        let peer = Self.peer(member)
        guard peer != account.store.myId, !Self.isOwner(member) else { return false }
        return !Self.isAdmin(member) || rights.isCreator || Self.status(member)?.bool("can_be_edited") == true
    }
    /// Picks one of the chat's members.
    @MainActor func pickMember(_ chat: Int64, _ title: String) async -> Int64? {
        await pickers.pickOne(PeerPickerRequest(title: title, source: .members(of: chat), kinds: [.users, .bots], limit: 1))
    }
}

// MARK: - Members (peer.members.loom)

public final class AdminMembersPage: AdminPage {
    private var contacts = MemberList(filter: "Contacts"), recent = MemberList(filter: "Recent")
    private var removing: Set<Int64> = []

    init(_ admin: Admin, _ chat: Int64) { super.init(admin, chat, "peer.members", ["members"]) }

    override func start() { run { [self] in await read() } }

    @MainActor func read() async {
        await admin.reload(chat)
        var contacts = MemberList(filter: "Contacts"), recent = MemberList(filter: "Recent")
        if rights?.kind != .basicGroup { contacts.add((try? await account.members(chat, "Contacts")) ?? (members: [], total: 0)) }
        recent.add((try? await account.members(chat, "Recent")) ?? (members: [], total: 0))
        await admin.load((contacts.members + recent.members).map(Admin.peer))
        (self.contacts, self.recent) = (contacts, recent)
        update()
    }
    func loadMore() {
        guard recent.isLoaded, recent.hasMore, !recent.isLoading else { return }
        recent.isLoading = true
        run { [self] in
            let page = (try? await account.members(chat, "Recent", offset: recent.members.count)) ?? (members: [], total: 0)
            await admin.load(page.members.map(Admin.peer))
            recent.add(page)
            update()
        }
    }

    private func row(_ member: TDObject, _ rights: ChatRights) -> Value {
        let peer = Admin.peer(member), owner = Admin.isOwner(member), isAdmin = Admin.isAdmin(member), tag = member.string("tag") ?? ""
        let touch = admin.canTouch(member, rights), mine = peer == account.store.myId
        return .record([
            "id": .string("\(peer)"), "title": .string(admin.name(peer)), "avatar": .string(admin.avatar(peer, 32)), "presence": .string(admin.presence(peer).text), "isBot": .bool(admin.isBot(peer)),
            "role": .string(owner ? "owner" : isAdmin ? "admin" : "member"), "rank": tag.isEmpty ? .null : .string(tag), "labelColor": .string(owner ? "accent" : isAdmin ? "green" : ""),
            "removable": .bool(rights.canRestrict && touch), "removing": .bool(removing.contains(peer)),
            "editTag": .bool(!rights.isChannel && !admin.isBot(peer) && (mine ? isAdmin || rights.permissions.contains("editRank") : rights.has("manageTags") && touch)),
        ])
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "members.state") { [unowned self] in
            guard let rights, recent.isLoaded else {
                return .record(["ready": .bool(false), "isChannel": .bool(self.rights?.isChannel == true), "canAdd": .bool(false), "hideMembers": .null, "contacts": .list([]), "others": .list([])])
            }
            let known = Set(contacts.members.map(Admin.peer))
            let offersHiding = rights.kind == .supergroup && rights.canRestrict && full?.bool("can_hide_members") == true
            return .record([
                "ready": .bool(true), "isChannel": .bool(rights.isChannel), "canAdd": .bool(rights.canAddMembers), "hideMembers": offersHiding ? .bool(full?.bool("has_hidden_members") == true) : .null,
                "contacts": .list(contacts.members.map { row($0, rights) }), "others": .list(recent.members.filter { !known.contains(Admin.peer($0)) }.map { row($0, rights) }),
            ])
        }
        action(libraries, "members.loadMore") { [weak self] _ in self?.loadMore() }
        action(libraries, "members.toggleHideMembers") { [weak self] args in
            guard let self, self.rights?.canRestrict == true else { return }
            let hidden = Self.flag(args, 0)
            self.run { await self.admin.change(self.chat) { try await self.account.setHiddenMembers(self.chat, hidden) } }
        }
        action(libraries, "members.remove") { [weak self] args in if let id = Int64(Self.text(args, 0)) { self?.run { await self?.remove(id) } } }
        action(libraries, "members.openInfo") { [weak self] args in if let id = Int64(Self.text(args, 0)) { self?.admin.onProfile?(id) } }
        action(libraries, "members.editTag") { [weak self] args in
            guard let self, let id = Int64(Self.text(args, 0)), let member = (self.contacts.members + self.recent.members).first(where: { Admin.peer($0) == id }) else { return }
            self.openModal(AdminTagPage(self.admin, self.chat, id, member.string("tag") ?? "") { [weak self] in self?.run { await self?.read() } })
        }
        action(libraries, "members.add") { [weak self] _ in self?.run { await self?.add() } }
        action(libraries, "members.search") { [weak self] _ in
            guard let self else { return }
            self.run {
                let title = self.strings(self.rights?.isChannel == true ? "PeerInfo.Subscribers" : "PeerInfo.Members")
                if let id = await self.admin.pickMember(self.chat, title) { self.admin.onProfile?(id) }
            }
        }
    }

    /// Asks, then removes the member for good (the list of removed users keeps them).
    @MainActor func remove(_ peer: Int64) async {
        guard let rights, rights.canRestrict, let member = (contacts.members + recent.members).first(where: { Admin.peer($0) == peer }), admin.canTouch(member, rights) else { return }
        guard await admin.confirm("", removeText(peer, rights), ok: strings("Confirm.Delete", fallback: "Delete")) else { return }
        removing.insert(peer)
        update()
        let ok = await admin.change(chat) { [self] in try await account.ban(chat, peer) }
        removing.remove(peer)
        if ok { await read() } else { update() }
    }

    @MainActor func add() async {
        guard let rights, rights.canAddMembers else { return }
        var request = PeerPickerRequest(title: strings(rights.isChannel ? "ChannelMembers.AddSubscribers" : "ChannelMembers.AddMembers"), ok: strings("Modal.Add", fallback: "Add"), source: .contacts, kinds: [.users, .bots], limit: 200)
        request.excluded = Set((contacts.members + recent.members).map(Admin.peer))
        guard let ids = await admin.pickers.pick(request), !ids.isEmpty else { return }
        await add(ids)
    }
    @MainActor func add(_ ids: [Int64]) async {
        let text = ids.count == 1 ? strings.filled("PeerInfo.Confirm.AddMember", admin.name(ids[0])) : strings.plural("PeerInfo.Confirm.AddMembers1", ids.count)
        guard rights?.isChannel == true ? true : await admin.confirm("", text, ok: strings("Modal.Add", fallback: "Add"), destructive: false) else { return }
        var refused: [Int64] = []
        let ok = await admin.change(chat) { [self] in refused = try await account.addMembers(ids, to: chat) }
        if !refused.isEmpty { admin.modals.info(text: strings("Privacy.GroupsAndChannels.InviteToChannel.MultipleError")) }
        if ok { await read() }
    }
}

extension AdminPage {
    /// "Remove X from the group?"
    func removeText(_ peer: Int64, _ rights: ChatRights) -> String {
        strings.filled(rights.isChannel ? "VoiceChat.RemovePeer.Confirm.Channel" : "PeerInfo.Confirm.RemovePeer", admin.name(peer))
    }
}

// MARK: - A member's tag (channel.participant.loom)

public final class AdminTagPage: AdminPage {
    let peer: Int64
    let changed: () -> Void

    init(_ admin: Admin, _ chat: Int64, _ peer: Int64, _ tag: String, changed: @escaping () -> Void) {
        self.peer = peer
        self.changed = changed
        super.init(admin, chat, "channel.participant", ["channelParticipant"])
        state = ["initialTag": .string(tag), "tagInput": .string(tag), "memberName": .string(admin.name(peer)), "isSelf": .bool(peer == admin.account.store.myId)]
    }
    override public func install(into libraries: LoomLibraries) {
        source(libraries, "channelParticipant.ready") { [unowned self] in .bool(rights.map { !$0.isChannel } ?? false) }
        answering(libraries, "channelParticipant.saveTag") { [weak self] args in
            guard let self else { return nil }
            do {
                try await self.account.setTag(self.chat, self.peer, Self.text(args, 1))
                self.changed()
                return [.string("success")]
            } catch { return [.string("error")] }
        }
    }
}

// MARK: - Removed users (peer.blocklist.loom)

public final class AdminRemovedPage: AdminPage {
    private var banned = MemberList(filter: "Banned"), found = MemberList(filter: "Banned")
    private var removing: Set<Int64> = []
    private var search: (query: String, emit: (Value) -> Void)?

    init(_ admin: Admin, _ chat: Int64) { super.init(admin, chat, "peer.blocklist", ["blocklist"]) }

    override func start() { run { [self] in await admin.reload(chat); await read() } }

    @MainActor func read() async {
        var list = MemberList(filter: "Banned")
        list.add((try? await account.members(chat, "Banned")) ?? (members: [], total: 0))
        await admin.load(list.members.map(Admin.peer))
        banned = list
        if let query = search?.query, !query.isEmpty { await find(query) }
        update()
    }
    /// The Mac's search finds the removed and the restricted.
    @MainActor private func find(_ query: String) async {
        var list = MemberList(filter: "Banned", query: query)
        for filter in ["Banned", "Restricted"] { list.add((try? await account.members(chat, filter, query: query)) ?? (members: [], total: 0)) }
        await admin.load(list.members.map(Admin.peer))
        guard search?.query == query else { return }
        found = list
        update()
    }

    private func value(_ list: MemberList) -> Value {
        let rights = self.rights
        return .record([
            "ready": .bool(rights != nil && list.isLoaded), "channel": .bool(rights != nil && rights?.kind != .basicGroup), "loading": .bool(!list.isLoaded), "canBan": .bool(rights?.canRestrict == true),
            "isGroup": .bool(rights?.isChannel == false), "isChannel": .bool(rights?.isChannel == true), "isCommunity": .bool(false),
            "peers": .list(list.members.map { member in
                let peer = Admin.peer(member), blocked = Admin.status(member)?.type == "chatMemberStatusBanned"
                let by = member.int("inviter_user_id") ?? 0
                return .record(["id": .string("\(peer)"), "title": .string(admin.name(peer)), "avatar": .string(admin.avatar(peer)), "editable": .bool(rights?.canRestrict == true && !Admin.isOwner(member)), "removing": .bool(removing.contains(peer)),
                                "status": .record(["restrictedBy": by != 0 ? .string(admin.name(by)) : .null, "blocked": .bool(blocked), "botAccess": .null, "presence": .string(admin.presence(peer).text)])])
            }),
        ])
    }
    override public func update() {
        search?.emit(value(search?.query.isEmpty == false ? found : banned))
        super.update()
    }

    override public func install(into libraries: LoomLibraries) {
        libraries.implementSource("blocklist.state") { [weak self] args, _, emit in
            guard let self else { return {} }
            let query = Self.text(args, 0)
            self.search = (query, emit)
            self.found = MemberList(filter: "Banned", query: query)
            emit(self.value(query.isEmpty ? self.banned : self.found))
            if !query.isEmpty { self.run { await self.find(query) } }
            return {}
        }
        action(libraries, "blocklist.loadMore") { [weak self] _ in
            guard let self, self.search?.query.isEmpty != false, self.banned.isLoaded, self.banned.hasMore, !self.banned.isLoading else { return }
            self.banned.isLoading = true
            self.run {
                let page = (try? await self.account.members(self.chat, "Banned", offset: self.banned.members.count)) ?? (members: [], total: 0)
                await self.admin.load(page.members.map(Admin.peer))
                self.banned.add(page)
                self.update()
            }
        }
        action(libraries, "blocklist.unban") { [weak self] args in if let id = Int64(Self.text(args, 0)) { self?.run { await self?.unban(id) } } }
        action(libraries, "blocklist.returnToGroup") { [weak self] args in if let id = Int64(Self.text(args, 0)) { self?.run { await self?.returnToGroup(id) } } }
        action(libraries, "blocklist.add") { [weak self] _ in
            guard let self else { return }
            self.run { if let peer = await self.admin.pickMember(self.chat, self.strings("Channel.Blacklist.RemoveUser")) { await self.ban(peer) } }
        }
        action(libraries, "blocklist.openInfo") { [weak self] args in if let id = Int64(Self.text(args, 0)) { self?.admin.onProfile?(id) } }
    }

    @MainActor func unban(_ peer: Int64) async {
        guard rights?.canRestrict == true else { return }
        removing.insert(peer)
        update()
        await admin.change(chat) { [self] in try await account.unban(chat, peer) }
        removing.remove(peer)
        await read()
    }
    @MainActor func returnToGroup(_ peer: Int64) async {
        guard let rights, rights.canRestrict, rights.canAddMembers else { return }
        removing.insert(peer)
        update()
        var refused: [Int64] = []
        await admin.change(chat) { [self] in
            try await account.unban(chat, peer)
            refused = try await account.addMembers([peer], to: chat)
        }
        if !refused.isEmpty { admin.modals.info(text: strings("Privacy.GroupsAndChannels.InviteToChannel.MultipleError")) }
        removing.remove(peer)
        await read()
    }
    /// Asks, then bans a member the account may ban.
    @MainActor func ban(_ peer: Int64) async {
        guard let rights, rights.canRestrict else { return }
        guard let member = try? await account.member(chat, peer) else { return }
        guard admin.canTouch(member, rights) else { admin.modals.info(text: strings("Channel.Blacklist.DemoteAdminError")); return }
        guard await admin.confirm("", removeText(peer, rights), ok: strings("Confirm.Delete", fallback: "Delete")) else { return }
        if await admin.change(chat, { [self] in try await account.ban(chat, peer) }) { await read() }
    }
}

// MARK: - Permissions (peer.permissions.loom)

public final class AdminPermissionsPage: AdminPage {
    private var exceptions = MemberList(filter: "Restricted")
    private var removing: Set<Int64> = []
    private var priceTimer: Timer?
    private var pendingPrice: Int?
    /// The permissions sent and not yet told back: quick taps build on them.
    private var sent: Set<String>?

    init(_ admin: Admin, _ chat: Int64) { super.init(admin, chat, "peer.permissions", ["permissions"]) }

    override func start() { run { [self] in await admin.reload(chat); await read() } }
    override func closed() { if priceTimer != nil { savePrice() } }

    @MainActor func read() async {
        var list = MemberList(filter: "Restricted")
        list.add((try? await account.members(chat, "Restricted")) ?? (members: [], total: 0))
        await admin.load(list.members.map(Admin.peer))
        exceptions = list
        update()
    }

    static func shown(forum: Bool) -> [String] { ChatRights.permissionNames.map(\.name).filter { forum || $0 != "topics" } }
    /// "12/15": how many of the permissions members have.
    static func count(_ permissions: Set<String>, forum: Bool) -> String { let all = shown(forum: forum); return "\(all.filter(permissions.contains).count)/\(all.count)" }
    var permissions: Set<String> { sent ?? ChatRights.permissions(account.store.chats[chat]?.raw.object("permissions")) }
    /// A public group's members can neither change its info nor pin.
    static func isFixed(_ name: String, _ rights: ChatRights) -> Bool { rights.isPublic && (name == "changeInfo" || name == "pinMessages") }

    private func option(_ name: String) -> Int { Int((account.store.options[name] as? NSNumber)?.int64Value ?? 0) }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "permissions.state") { [unowned self] in
            guard let rights, let full, exceptions.isLoaded else { return .record(["ready": .bool(false)]) }
            let isSuper = rights.kind != .basicGroup, current = permissions, media = ChatRights.permissionNames.filter(\.media).map(\.name)
            func item(_ name: String) -> Value {
                let isMedia = name == "media"
                return .record(["id": .string("perm." + name), "kind": .string(name), "selected": .bool(isMedia ? media.contains(where: current.contains) : current.contains(name) && !Self.isFixed(name, rights)), "enabled": .bool(!Self.isFixed(name, rights)),
                                "reveal": .bool(isMedia), "count": .string(isMedia ? "\(media.filter(current.contains).count)/\(media.count)" : "")])
            }
            var rows = ["text", "media"] + Self.shown(forum: rights.isForum).filter { $0 != "text" && !media.contains($0) }
            if rights.kind == .gigagroup { rows = [] }
            let limited = Restrictions.mask(["text"] + media) & ~Restrictions.mask(current) != 0 || (full.int("slow_mode_delay") ?? 0) > 0
            let price = Int(account.store.supergroups[rights.groupId]?.int("paid_message_star_count") ?? 0), boosts = Int(full.int("unrestrict_boost_count") ?? 0)
            let count = account.store.memberCounts["s\(rights.groupId)"] ?? 0, most = option("supergroup_size_max")
            return .record([
                "ready": .bool(true), "kind": .string(isSuper ? "channel" : "group"), "permissions": .list(rows.map(item)), "mediaSub": .list(media.map(item)), "gigagroup": .bool(rights.kind == .gigagroup),
                "canConvert": .bool(rights.isCreator && rights.kind == .supergroup && most > 0 && count >= most - 1000), "maxMembers": .string("\(most)"),
                "paidAvailable": .bool(full.bool("can_enable_paid_messages")), "price": price > 0 ? .double(Double(price)) : .null, "maxStars": .double(Double(max(option("paid_message_star_count_max"), 2))),
                "commission": .string("\(option("paid_message_earnings_per_mille") / 10)%"), "slowMode": .double(Double(full.int("slow_mode_delay") ?? 0)),
                "boosters": boosts > 0 ? .double(Double(boosts)) : .null, "boostsVisible": .bool(rights.kind == .supergroup && limited),
                "kicked": .string((full.int("banned_count") ?? 0) > 0 ? "\(full.int("banned_count") ?? 0)" : ""),
                "exceptions": .list(exceptions.members.map { member in
                    let peer = Admin.peer(member)
                    let lacking = Restrictions.all & ~Restrictions.mask(ChatRights.permissions(Admin.status(member)?.object("permissions")))
                    return .record(["id": .string("\(peer)"), "title": .string(admin.name(peer)), "avatar": .string(admin.avatar(peer)), "restrictions": .list(Restrictions.kinds(lacking).map { .string($0) }), "removing": .bool(removing.contains(peer))])
                }),
            ])
        }
        libraries.implement("permissions.usd") { [weak self] args in
            let stars = args.first?.asDouble ?? 0, share = Double(self?.option("paid_message_earnings_per_mille") ?? 0) / 1000, cents = Double(self?.option("thousand_star_to_usd_rate") ?? 1300)
            return .string(String(format: "$%.2f", stars * share * cents / 100_000))
        }
        action(libraries, "permissions.toggle") { [weak self] args in self?.toggle(Self.text(args, 0)) }
        action(libraries, "permissions.setSlowMode") { [weak self] args in if let seconds = Self.number(args, 0) { self?.run { await self?.setSlowMode(seconds) } } }
        action(libraries, "permissions.setBoosters") { [weak self] args in
            guard let self, self.rights?.canRestrict == true else { return }
            let count = Self.number(args, 0) ?? 0
            self.run { await self.admin.change(self.chat) { try await self.account.setBoostsToWrite(self.chat, count) } }
        }
        action(libraries, "permissions.setPrice") { [weak self] args in
            guard let self, self.rights?.canRestrict == true else { return }
            self.pendingPrice = Self.number(args, 0) ?? 0
            self.priceTimer?.invalidate()
            self.priceTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in self?.savePrice() }
        }
        action(libraries, "permissions.openKicked") { [weak self] _ in if let self { self.admin.push(AdminRemovedPage(self.admin, self.chat)) } }
        action(libraries, "permissions.convert") { [weak self] _ in self?.run { await self?.convert() } }
        action(libraries, "permissions.openException") { [weak self] args in if let id = Int64(Self.text(args, 0)) { self?.run { await self?.edit(id) } } }
        action(libraries, "permissions.addException") { [weak self] _ in
            guard let self else { return }
            self.run { if let peer = await self.admin.pickMember(self.chat, self.strings("GroupInfo.Permissions.AddException")) { await self.edit(peer) } }
        }
    }

    func savePrice() {
        priceTimer?.invalidate()
        priceTimer = nil
        guard let stars = pendingPrice else { return }
        pendingPrice = nil
        run { [self] in await admin.change(chat) { [self] in try await account.setPaidMessages(chat, stars: stars) } }
    }

    func toggle(_ id: String) {
        let name = id.replacingOccurrences(of: "perm.", with: "")
        guard let rights, rights.canRestrict, !Self.isFixed(name, rights) else { return }
        let mask = name == "media" ? Restrictions.media : Restrictions.mask([name])
        let flags = Restrictions.all & ~Restrictions.mask(permissions)
        let next = Restrictions.names(Restrictions.all & ~Restrictions.toggle(flags, mask, allowed: flags & mask == mask))
        sent = next
        update()
        run { [self] in
            await admin.change(chat) { [self] in try await account.setPermissions(chat, next) }
            if sent == next { sent = nil }
            update()
        }
    }

    @MainActor func setSlowMode(_ seconds: Int) async {
        guard let rights, rights.canRestrict, rights.kind != .basicGroup || rights.isCreator && seconds > 0 else { return }
        await admin.change(chat) { [self] in
            let id = try await admin.supergroup(self)
            try await account.setSlowMode(id, seconds)
        }
    }
    @MainActor func convert() async {
        guard rights?.isCreator == true, rights?.kind == .supergroup else { return }
        guard await admin.confirm(strings("BroadcastGroups.ConfirmationAlert.Title"), strings("BroadcastGroups.ConfirmationAlert.Text"), ok: strings("BroadcastGroups.ConfirmationAlert.Convert")) else { return }
        if await admin.change(chat, { [self] in try await account.convertToBroadcastGroup(chat) }) { admin.modals.toast(strings("BroadcastGroups.Success")) }
    }

    /// The restrictions of one member: opens the editor, then saves what it answered.
    @MainActor func edit(_ peer: Int64) async {
        guard let rights, rights.canRestrict else { return }
        await admin.load([peer])
        guard let member = try? await account.member(chat, peer) else { return }
        guard admin.canTouch(member, rights) else { admin.modals.info(text: strings("Channel.Blacklist.DemoteAdminError")); return }
        openModal(AdminRestrictPage(admin, chat, member)) { [weak self] value in
            guard let self, case let .record(answer)? = value, let flags = answer["flags"]?.asDouble, let until = answer["until"]?.asDouble else { return }
            self.run { await self.restrict(member, flags: Int(flags), until: Int(until)) }
        }
    }
    @MainActor func restrict(_ member: TDObject, flags: Int, until: Int) async {
        let peer = Admin.peer(member), status = Admin.status(member)
        let isMember = status?.type == "chatMemberStatusRestricted" ? status?.bool("is_member") == true : status?.type != "chatMemberStatusLeft" && status?.type != "chatMemberStatusBanned"
        removing.insert(peer)
        update()
        await admin.change(chat) { [self] in
            let id = try await admin.supergroup(self)
            let defaults = Restrictions.all & ~Restrictions.mask(permissions)
            if flags & ~defaults == 0 { try await account.unban(id, peer, isMember: isMember) } else {
                try await account.restrict(id, peer, Restrictions.names(Restrictions.all & ~flags), until: until >= Int(Int32.max) ? 0 : until, isMember: isMember)
            }
        }
        removing.remove(peer)
        await read()
    }
}

// MARK: - One member's restrictions (peer.restricted.loom)

public final class AdminRestrictPage: AdminPage {
    let member: TDObject
    private let now = Int(Date().timeIntervalSince1970)

    init(_ admin: Admin, _ chat: Int64, _ member: TDObject) {
        self.member = member
        super.init(admin, chat, "peer.restricted", ["restricted"])
    }

    /// The largest unit that fits, as the Mac's `timeIntervalString`.
    static func interval(_ seconds: Int) -> (unit: String, count: Int) {
        for (unit, size) in [("years", 31_536_000), ("months", 2_592_000), ("weeks", 604_800), ("days", 86400), ("hours", 3600), ("minutes", 60)] where seconds >= size { return (unit, seconds / size) }
        return ("seconds", max(seconds, 1))
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "restricted.state") { [unowned self] in
            guard let rights else { return .record(["available": .bool(false)]) }
            let peer = Admin.peer(member), status = Admin.status(member), presence = admin.presence(peer)
            let defaults = Restrictions.all & ~Restrictions.mask(rights.permissions), media = ChatRights.permissionNames.filter(\.media).map(\.name)
            let has = status?.type == "chatMemberStatusRestricted"
            func right(_ name: String) -> Value {
                let mask = name == "media" ? Restrictions.media : Restrictions.mask([name])
                return .record(["id": .string(name), "kind": .string(name), "mask": .double(Double(mask)), "enabled": .bool(defaults & mask != mask && !AdminPermissionsPage.isFixed(name, rights)), "media": .bool(name == "media")])
            }
            let shown = ["text", "media"] + AdminPermissionsPage.shown(forum: rights.isForum).filter { $0 != "text" && !media.contains($0) }
            let banned = Restrictions.all & ~Restrictions.mask(ChatRights.permissions(status?.object("permissions"))), until = Int(status?.int("restricted_until_date") ?? 0)
            let since = Int64(member.int("joined_chat_date") ?? 0), by = member.int("inviter_user_id") ?? 0
            return .record([
                "available": .bool(true), "isGroup": .bool(true),
                "member": .record(["title": .string(admin.name(peer)), "avatar": .string(admin.avatar(peer, 40)), "presence": .string(presence.text), "isBot": .bool(admin.isBot(peer)), "statusColor": .string(presence.online ? "accent" : "secondary")]),
                "rights": .list(shown.map(right)), "mediaRights": .list(media.map(right)), "defaults": .double(Double(defaults)), "initialFlags": .double(Double(has ? banned : defaults)),
                "initialUntil": .double(has && until > 0 ? Double(until) : Double(Int32.max)), "hasException": .bool(has), "submitUnedited": .bool(false), "reference": .double(Double(now)),
                "attribution": has && by != 0 && since != 0 ? .record(["author": .string(admin.name(by)), "date": .string(admin.date(since))]) : .null,
            ])
        }
        libraries.implement("restricted.isBanned") { args in
            let flags = Self.number(args, 0) ?? 0, mask = Self.number(args, 1) ?? 0
            return .bool(flags & mask == mask)
        }
        libraries.implement("restricted.toggle") { args in
            .double(Double(Restrictions.toggle(Self.number(args, 0) ?? 0, Self.number(args, 1) ?? 0, allowed: Self.flag(args, 2))))
        }
        libraries.implement("restricted.normalize") { args in
            let flags = Self.number(args, 0) ?? 0
            return .record(["completed": .double(Double(flags)), "effective": .double(Double(flags | (Self.number(args, 1) ?? 0)))])
        }
        libraries.implement("restricted.interval") { args in
            let interval = Self.interval(Self.number(args, 0) ?? 0)
            return .record(["unit": .string(interval.unit), "count": .double(Double(interval.count))])
        }
    }
}
