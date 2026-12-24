import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import TDClient

/// The list of administrators (channel.admins.loom).
public final class AdminAdminsPage: AdminPage {
    private var admins = MemberList(filter: "Administrators")
    private var editing = false
    /// The signature switches as set here; saved when the page closes, as on the Mac.
    private var signatures: (sign: Bool, show: Bool)?

    init(_ admin: Admin, _ chat: Int64) { super.init(admin, chat, "channel.admins", ["channelAdmins"]) }

    override func start() { run { [self] in await admin.reload(chat); await read() } }
    override func closed() {
        guard let signatures else { return }
        self.signatures = nil
        run { [self] in await admin.change(chat) { [self] in try await account.setSignatures(chat, signatures.sign, profiles: signatures.show) } }
    }

    @MainActor func read() async {
        var list = MemberList(filter: "Administrators")
        list.add((try? await account.members(chat, "Administrators")) ?? (members: [], total: 0))
        await admin.load(list.members.flatMap { [Admin.peer($0), $0.int("inviter_user_id") ?? 0] }.filter { $0 != 0 })
        // The owner first, then as TDLib lists them.
        list.members = list.members.filter(Admin.isOwner) + list.members.filter { !Admin.isOwner($0) }
        admins = list
        update()
    }
    private var canAdd: Bool { rights.map { $0.kind == .basicGroup ? $0.isCreator : $0.canPromote } ?? false }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "channelAdmins.state") { [unowned self] in
            guard let rights, admins.isLoaded else { return .record(["ready": .bool(false), "admins": .list([]), "hidden": .bool(true), "title": .string("Navigation.Edit"), "enabled": .bool(true), "editing": .bool(false)]) }
            let group = account.store.supergroups[rights.groupId]
            return .record([
                "ready": .bool(true), "group": .bool(!rights.isChannel), "events": .bool(rights.kind != .basicGroup && rights.isAdmin),
                "antispam": .bool(full?.bool("can_toggle_aggressive_anti_spam") == true && rights.kind != .basicGroup), "antispamOn": .bool(full?.bool("has_aggressive_anti_spam_enabled") == true),
                "canAdd": .bool(canAdd), "canSign": .bool(rights.isChannel && rights.has("changeInfo")),
                "sign": .bool(signatures?.sign ?? (group?.bool("sign_messages") == true)), "show": .bool(signatures?.show ?? (group?.bool("show_message_sender") == true)),
                "editing": .bool(editing), "title": .string(editing ? "Navigation.Done" : "Navigation.Edit"), "enabled": .bool(true), "hidden": .bool(!rights.isCreator),
                "admins": .list(admins.members.map { member in
                    let peer = Admin.peer(member), by = member.int("inviter_user_id") ?? 0
                    return .record(["id": .string("\(peer)"), "avatar": .string(admin.avatar(peer, 30)), "title": .string(admin.name(peer)), "isOwner": .bool(Admin.isOwner(member)),
                                    "promotedBy": by != 0 && by != peer ? .string(admin.name(by)) : .null, "editable": .bool(admin.canTouch(member, rights))])
                }),
            ])
        }
        action(libraries, "channelAdmins.toggleEditing") { [weak self] _ in
            guard let self, self.rights?.isCreator == true else { return }
            self.editing.toggle()
            self.update()
        }
        action(libraries, "channelAdmins.setSignatures") { [weak self] args in
            guard let self, self.rights?.isChannel == true, self.rights?.has("changeInfo") == true else { return }
            self.signatures = (Self.flag(args, 0), Self.flag(args, 1))
            self.update()
        }
        action(libraries, "channelAdmins.toggleAntispam") { [weak self] args in
            guard let self, self.full?.bool("can_toggle_aggressive_anti_spam") == true else { return }
            let on = Self.flag(args, 0)
            self.run { await self.admin.change(self.chat) { try await self.account.setAntiSpam(self.chat, on) } }
        }
        action(libraries, "channelAdmins.eventLog") { [weak self] _ in if let self { self.admin.openLog(self.chat) } }
        action(libraries, "channelAdmins.add") { [weak self] _ in
            guard let self, self.canAdd else { return }
            self.run { if let peer = await self.admin.pickMember(self.chat, self.strings("Admins.AddAdmin")) { await self.edit(peer) } }
        }
        action(libraries, "channelAdmins.open") { [weak self] args in if let id = Int64(Self.text(args, 0)) { self?.run { await self?.edit(id) } } }
        action(libraries, "channelAdmins.remove") { [weak self] args in if let id = Int64(Self.text(args, 0)) { self?.run { await self?.dismiss(id) } } }
    }

    /// Opens the rights of an administrator, or of a member who is to become one.
    @MainActor func edit(_ peer: Int64) async {
        await admin.load([peer])
        guard let member = try? await account.member(chat, peer) else { return }
        openModal(AdminRightsPage(admin, chat, member)) { [weak self] _ in self?.run { await self?.read() } }
    }
    /// Asks, then takes the administrator's rights.
    @MainActor func dismiss(_ peer: Int64) async {
        guard let rights, let member = admins.members.first(where: { Admin.peer($0) == peer }), Admin.isAdmin(member), admin.canTouch(member, rights) else { return }
        guard await admin.confirm(strings("Channel.Admin.Dismiss"), admin.name(peer), ok: strings("Channel.Admin.Dismiss")) else { return }
        if await admin.change(chat, { [self] in try await account.demote(chat, peer) }) { await read() }
    }
}

/// One administrator's rights and title, dismissing them, and giving the chat to them (channel.admin.loom).
public final class AdminRightsPage: AdminPage {
    let member: TDObject
    let peer: Int64

    static let groupMask = ["changeInfo", "deleteMessages", "banUsers", "inviteUsers", "pinMessages", "addAdmins", "anonymous", "manageCalls", "postStories", "editStories", "deleteStories", "manageTags", "manageWelcomeMessages"]
    static let channelMask = ["changeInfo", "postMessages", "editMessages", "deleteMessages", "inviteUsers", "addAdmins", "manageCalls", "postStories", "editStories", "deleteStories", "manageDirect", "manageWelcomeMessages"]

    init(_ admin: Admin, _ chat: Int64, _ member: TDObject) {
        self.member = member
        peer = Admin.peer(member)
        super.init(admin, chat, "channel.admin", ["channelAdmin", "peers"])
        let status = Admin.status(member), type = status?.type ?? "", tag = member.string("tag") ?? ""
        let kind = type == "chatMemberStatusCreator" ? "creator" : ["chatMemberStatusLeft", "chatMemberStatusBanned"].contains(type) ? "none" : "member"
        let isAdmin = Admin.isAdmin(member)
        state = [
            "participant": .record(["kind": .string(kind), "admin": .bool(isAdmin), "editable": .bool(type == "chatMemberStatusAdministrator" ? status?.bool("can_be_edited") == true : !isAdmin),
                                    "rights": type == "chatMemberStatusAdministrator" ? Self.list(ChatRights.rights(status?.object("rights"))) : .null]),
            "rank": tag.isEmpty ? .null : .string(tag), "initialRank": tag.isEmpty ? .null : .string(tag), "rankText": .string(tag),
        ]
    }
    private static func list(_ rights: Set<String>) -> Value { .list(ChatRights.names.map(\.name).filter(rights.contains).map { .string($0) }) }
    private static func list(_ rights: [String]) -> Value { .list(rights.map { .string($0) }) }

    /// The names of what the server refused, as channel.admin.errors.loom has them.
    static func code(_ error: Error) -> String {
        let message = (error as? TDError)?.message ?? ""
        let codes = [("USER_NOT_PARTICIPANT", "notMemberCannotInvite"), ("USER_PRIVACY_RESTRICTED", "restricted"), ("USER_BLOCKED", "userBlocked"), ("USER_NOT_MUTUAL_CONTACT", "notMutualContact"),
                     ("BOT_GROUPS_BLOCKED", "botDoesntSupportGroups"), ("BOTS_TOO_MUCH", "tooMuchBots"), ("USER_CHANNELS_TOO_MUCH", "tooMuchJoined"), ("USER_KICKED", "kicked"),
                     ("ADMINS_TOO_MUCH", "limitExceeded"), ("FLOOD", "limitExceeded"), ("Too Many Requests", "limitExceeded")]
        return codes.first { message.hasPrefix($0.0) }?.1 ?? "generic"
    }
    static func transferCode(_ error: Error) -> String {
        let message = (error as? TDError)?.message ?? ""
        let codes = [("CHANNELS_ADMIN_PUBLIC_TOO_MUCH", "userPublicChannelsTooMuch"), ("CHANNELS_ADMIN_LOCATED_TOO_MUCH", "userLocatedGroupsTooMuch"), ("ADMINS_TOO_MUCH", "adminsTooMuch"), ("USER_PRIVACY_RESTRICTED", "restricted"),
                     ("USER_BLOCKED", "userBlocked"), ("CHANNELS_TOO_MUCH", "tooMuchJoined"), ("USER_CHANNELS_TOO_MUCH", "tooMuchJoined"), ("PASSWORD_MISSING", "twoStepAuthMissing"), ("PASSWORD_TOO_FRESH", "twoStepAuthTooFresh"),
                     ("SESSION_TOO_FRESH", "authSessionTooFresh"), ("PASSWORD_HASH_INVALID", "invalidPassword"), ("FLOOD", "limitExceeded"), ("Too Many Requests", "limitExceeded")]
        return codes.first { message.hasPrefix($0.0) }?.1 ?? "generic"
    }

    /// The account may change this person's rights here.
    var canEdit: Bool {
        guard let rights else { return false }
        if rights.isCreator { return true }
        return rights.kind != .basicGroup && rights.canPromote && admin.canTouch(member, rights)
    }

    override public func install(into libraries: LoomLibraries) {
        installPeers(libraries)
        source(libraries, "channelAdmin.info") { [unowned self] in
            guard let rights else { return .record(["ready": .bool(true), "kind": .string(""), "creator": .bool(false), "canAddAdmins": .bool(false), "mine": .null, "mask": .list([]), "baseMask": .list([]), "groupMask": .list([]), "inviteRestricted": .bool(false), "title": .string(""), "guardBot": .bool(false), "admin": .record(["id": .string(""), "title": .string(""), "bot": .bool(false), "guardBot": .bool(false), "deleted": .bool(false), "me": .bool(false)])]) }
            let kind = rights.kind == .channel ? "broadcast" : rights.kind == .basicGroup ? "group" : rights.isForum ? "forum" : "supergroup"
            let base = rights.isChannel ? Self.channelMask : Self.groupMask, user = account.store.users[peer], guardId = full?.int("guard_bot_user_id") ?? 0
            return .record([
                "ready": .bool(true), "kind": .string(kind), "creator": .bool(rights.isCreator), "canAddAdmins": .bool(rights.canPromote),
                "mine": rights.isAdmin && !rights.isCreator ? Self.list(rights.rights) : .null, "mask": Self.list(base + (kind == "forum" ? ["manageTopics"] : [])), "baseMask": Self.list(base), "groupMask": Self.list(Self.groupMask),
                "inviteRestricted": .bool(!rights.permissions.contains("addMembers")), "title": .string(admin.title(chat)), "guardBot": .bool(guardId != 0 && guardId == peer),
                "admin": .record(["id": .string("\(peer)"), "title": .string(admin.name(peer)), "bot": .bool(admin.isBot(peer)), "guardBot": .bool(user?.raw.object("type")?.bool("can_manage_join_requests") == true), "deleted": .bool(user?.type == "userTypeDeleted"), "me": .bool(peer == account.store.myId)]),
            ])
        }
        answering(libraries, "channelAdmin.update") { [weak self] args in
            guard let self, self.canEdit || self.peer == self.account.store.myId else { return [.string("generic")] }
            guard args.count > 1, !args[1].isNull else { return [.string(await self.dismiss())] }
            return [.string(await self.save(Set(Self.strings(args, 1)), Self.optional(args, 2), Self.flag(args, 3)))]
        }
        answering(libraries, "channelAdmin.addMember") { [weak self] _ in
            guard let self else { return nil }
            do {
                if try await self.account.addMembers([self.peer], to: self.chat).isEmpty { return [.string("")] }
                self.admin.modals.info(text: self.strings("Privacy.GroupsAndChannels.InviteToChannel.MultipleError"))
            } catch { self.admin.fail(error) }
            return [.string("failed")]
        }
        answering(libraries, "channelAdmin.joinRequests") { [weak self] args in
            guard let self, self.rights?.has("inviteUsers") == true else { return [.string("failed")] }
            let on = Self.flag(args, 1)
            return [.string(await self.admin.change(self.chat) { try await self.setGuard(on) } ? "" : "failed")]
        }
        answering(libraries, "channelAdmin.addGroupAdmin") { [weak self] _ in
            guard let self, self.rights?.isCreator == true else { return [.string("failed")] }
            return [.string(await self.admin.change(self.chat) { try await self.account.promote(self.chat, self.peer, Set(Self.groupMask).subtracting(["addAdmins", "anonymous"])) } ? "" : "failed")]
        }
        answering(libraries, "channelAdmin.removeGroupAdmin") { [weak self] _ in [.string(await self?.dismiss() ?? "failed")] }
        answering(libraries, "channelAdmin.upgrade") { [weak self] args in
            guard let self, self.rights?.isCreator == true else { return [.string("generic")] }
            do { _ = try await self.admin.supergroup(self) } catch { return [.string(Self.transferCode(error) == "tooMuchJoined" ? "convert.tooManyChannels" : "convert.generic")] }
            return [.string(await self.save(Set(Self.strings(args, 1)), Self.optional(args, 2), Self.flag(args, 3)))]
        }
        answering(libraries, "channelAdmin.checkTransfer") { [weak self] _ in
            guard let self, self.canTransfer else { return [.string("generic")] }
            do {
                switch try await self.account.canTransferOwnership() {
                case .ok: return [.string("requestPassword")]
                case .noPassword: return [.string("twoStepAuthMissing")]
                case .passwordTooFresh: return [.string("twoStepAuthTooFresh")]
                case .sessionTooFresh: return [.string("authSessionTooFresh")]
                }
            } catch { return [.string(Self.transferCode(error))] }
        }
        answering(libraries, "channelAdmin.upgradeForTransfer") { [weak self] _ in
            guard let self, self.canTransfer else { return [.string("convert.generic")] }
            do { _ = try await self.admin.supergroup(self); return [.string("")] } catch { return [.string(Self.transferCode(error) == "tooMuchJoined" ? "convert.tooManyChannels" : "convert.generic")] }
        }
        libraries.implementAction("channelAdmin.transfer") { [weak self] args, call in
            if let self, self.canTransfer {
                var errors: [String: String] = [:]
                if args.count > 1, case let .record(texts) = args[1] { for (key, text) in texts { errors[key] = text.text } }
                self.askPassword(errors) { call.send(Self.text(args, 0), []); LoomTransaction.flush() }
            }
            call.reply()
        }
        action(libraries, "channelAdmin.twoStep") { [weak self] _ in self?.admin.onSettings?("twoStep") }
        action(libraries, "channelAdmin.inactiveChannels") { [weak self] _ in if let self { self.admin.modals.info(text: self.strings("Join.ChannelsTooMuch")) } }
    }

    private var canTransfer: Bool { rights?.isCreator == true && peer != account.store.myId && !admin.isBot(peer) && account.store.users[peer]?.type != "userTypeDeleted" }

    @MainActor private func setGuard(_ on: Bool) async throws {
        let byRequest = rights.flatMap { account.store.supergroups[$0.groupId]?.bool("join_by_request") } ?? false
        try await account.setJoinByRequest(chat, on || byRequest, guardBot: on ? peer : 0)
    }

    /// Saves the rights and the title; a code of channel.admin.errors.loom, or "" when it went well.
    @MainActor func save(_ rights: Set<String>, _ rank: String?, _ guardBot: Bool) async -> String {
        let old = member.string("tag") ?? ""
        do {
            if !Admin.isOwner(member) { try await account.promote(chat, peer, rights) }
            if let rank, rank != old, self.rights?.isChannel == false { try await account.setTag(chat, peer, rank) }
            if guardBot, full?.int("guard_bot_user_id") != peer { try await setGuard(true) }
        } catch { return Self.code(error) }
        await admin.reload(chat)
        admin.onChanged?(chat)
        return ""
    }
    /// Asks, then takes the rights; "failed" leaves the page as it was.
    @MainActor func dismiss() async -> String {
        guard let rights, rights.kind == .basicGroup ? rights.isCreator : admin.canTouch(member, rights) && (rights.isCreator || rights.canPromote) else { return "generic" }
        guard await admin.confirm(strings("Channel.Admin.Dismiss"), admin.name(peer), ok: strings("Channel.Admin.Dismiss")) else { return "failed" }
        do { try await account.demote(chat, peer) } catch { return Self.code(error) }
        await admin.reload(chat)
        admin.onChanged?(chat)
        return ""
    }

    private func askPassword(_ errors: [String: String], done: @escaping () -> Void) {
        let page = AdminPasswordPage(admin, chat, strings("Channel.Admin.TransferOwnership.Password.Desc")) { [weak self] password in
            guard let self, self.canTransfer else { return ("cancelled", "") }
            do {
                try await self.account.transferOwnership(self.chat, to: self.peer, password: password)
                await self.admin.reload(self.chat)
                self.admin.onChanged?(self.chat)
                return ("success", "")
            } catch {
                let code = Self.transferCode(error)
                return code == "invalidPassword" ? ("wrong", "") : ("custom", errors[code] ?? self.strings("UnknownError"))
            }
        }
        openModal(page, title: strings("Channel.Admin.TransferOwnership.Password.Title")) { [page] _ in if page.isRight { done() } }
    }
}

/// The two-step password (input.password.loom). The text stays in the view's secret field; the document only learns its
/// length, and the check gets it once.
public final class AdminPasswordPage: AdminPage {
    private let check: @MainActor (String) async -> (result: String, message: String)
    private(set) var isRight = false

    init(_ admin: Admin, _ chat: Int64, _ description: String, check: @escaping @MainActor (String) async -> (result: String, message: String)) {
        self.check = check
        super.init(admin, chat, "input.password", ["password"])
        state = ["description": .string(description)]
    }
    override func closed() { modal?.view.secretField("input.password").clear() }

    override public func install(into libraries: LoomLibraries) {
        libraries.implementSource("password.check") { [weak self] args, call, _ in
            guard let self, let attempt = Self.number(args, 1), let field = self.modal?.view.secretField("input.password") else { return {} }
            let event = Self.text(args, 0)
            var cancelled = false
            self.run {
                let answer = field.text.isEmpty ? ("wrong", "") : await self.check(field.text)
                if answer.0 == "success" { self.isRight = true; field.clear() }
                if !cancelled { call.send(event, [.double(Double(attempt)), .string(answer.0), .string(answer.1)]) }
            }
            return { cancelled = true }
        }
    }
}

extension Admin {
    /// The page a row or a button of the chat's profile leads to.
    public func page(_ what: String, of chat: Int64) -> AdminPage {
        switch what {
        case "admins": return AdminAdminsPage(self, chat)
        case "members", "addMembers": return AdminMembersPage(self, chat)
        case "removed": return AdminRemovedPage(self, chat)
        case "boosts": return AdminBoostsPage(self, chat)
        default: return account.chatRights(chat)?.isChannel == true ? AdminChannelStatsPage(self, chat) : AdminGroupStatsPage(self, chat)
        }
    }
}
