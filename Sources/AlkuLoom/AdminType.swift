import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import TDClient

/// Public or private, the public link, who may write and join, saving content (channel.visibility.loom).
public final class AdminTypePage: AdminPage {
    /// The chats to take a public link from, once the account has as many as it may; nil while it is being asked.
    private var taken: [Int64]?
    private var limits: (free: Int, premium: Int)?
    private var joined: [Int64] = []
    private var checking: String?

    init(_ admin: Admin, _ chat: Int64) {
        super.init(admin, chat, "channel.visibility", ["channelVisibility"])
        if rights?.isChannel == false { title = strings("Telegram.ChannelVisibilityController.Group", fallback: strings("PeerInfo.GroupType")) }
    }

    override func start() {
        run { [self] in
            await admin.reload(chat)
            if let link = full?.object("invite_link"), (link.int("member_count") ?? 0) > 0, let url = link.string("invite_link"), let page = try? await account.inviteLinkMembers(chat, url, limit: 3) {
                joined = page.members.compactMap { $0.int("user_id") }
                await admin.load(joined)
            }
            await readTaken()
        }
    }
    @MainActor func readTaken() async {
        if names.active.isEmpty, await account.publicLinksFull() {
            limits = await account.publicLinksLimit()
            taken = ((try? await account.createdPublicChats()) ?? []).filter { $0 != chat }
        } else { taken = [] }
        update()
    }

    private var group: TDObject? { rights.flatMap { $0.kind == .basicGroup ? nil : account.store.supergroups[$0.groupId] } }
    private var names: (active: [String], disabled: [String], editable: String) {
        let names = group?.object("usernames")
        return (names?.strings("active_usernames") ?? [], names?.strings("disabled_usernames") ?? [], names?.string("editable_username") ?? "")
    }
    private var isPremium: Bool { (account.store.options["is_premium"] as? Bool) == true }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "channelVisibility.state") { [unowned self] in
            guard let rights, let full else { return .record(["ready": .bool(false), "kind": .string("none")]) }
            let isSuper = rights.kind != .basicGroup, names = self.names, all = names.active + names.disabled, link = full.object("invite_link"), url = link?.string("invite_link") ?? ""
            let (free, premium) = limits ?? (0, 0)
            return .record([
                "ready": .bool(true), "kind": .string(isSuper ? "channel" : "group"), "isGroup": .bool(!rights.isChannel), "broadcast": .bool(rights.isChannel), "supergroup": .bool(isSuper && !rights.isChannel),
                "addressName": names.editable.isEmpty ? (names.active.first.map { .string($0) } ?? .null) : .string(names.editable), "prefix": .string("t.me/"), "isNew": .bool(false),
                "link": url.isEmpty ? .null : .record(["url": .string(url), "label": .string(url.replacingOccurrences(of: "https://", with: "")), "joined": .double(Double(link?.int("member_count") ?? 0))]),
                "joined": .list(joined.map { .string(admin.avatar($0, 30)) }), "canOpenLink": .bool(rights.canInviteByLink),
                "revoke": taken.map { .list($0.map { id in .record(["id": .string("\(id)"), "avatar": .string(admin.avatar(id, 30)), "title": .string(admin.title(id)), "status": .string(publicLink(id))]) }) } ?? .null,
                "limit": .record(["show": .bool(!isPremium && premium > free && free > 0), "free": .string("\(free)"), "premium": .string("\(premium)"), "ratio": .double(0.5)]),
                "usernames": .list((all.count > 1 ? all : []).map { .record(["id": .string($0), "username": .string($0), "active": .bool(names.active.contains($0)), "editable": .bool($0 == names.editable)]) }),
                "discussion": .bool(!rights.isChannel && group?.bool("has_linked_chat") == true), "joinToSend": .bool(group?.bool("join_to_send_messages") == true),
                "requestToJoin": .bool(group?.bool("join_by_request") == true), "copyProtected": .bool(account.store.chats[chat]?.raw.bool("has_protected_content") == true),
            ])
        }
        libraries.implementSource("channelVisibility.check") { [weak self] args, _, emit in
            guard let self, let name = Self.optional(args, 0), !name.isEmpty, name != self.names.editable else { self?.checking = nil; emit(.null); return {} }
            func answer(_ status: String, _ format: String = "") {
                emit(.record(["name": .string(name), "status": .string(status), "format": .string(format), "color": .string(status == "available" ? "accent" : status == "checking" ? "secondary" : "red")]))
            }
            self.checking = name
            if let problem = Account.usernameProblem(name) { answer("invalid", problem); return {} }
            answer("checking")
            self.run {
                // A quick typist asks once.
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard self.checking == name, !self.isClosed else { return }
                let status = await self.account.checkUsername(name, chat: self.rights?.kind == .basicGroup ? 0 : self.chat)
                guard self.checking == name else { return }
                if status == "tooMany" { await self.readTaken() }
                ["available", "taken", "purchaseAvailable"].contains(status) ? answer(status) : answer("invalid", status)
            }
            return {}
        }
        action(libraries, "channelVisibility.step") { _ in }
        action(libraries, "channelVisibility.copy") { [weak self] args in self?.admin.onCopy?(Self.text(args, 0)) }
        action(libraries, "channelVisibility.share") { [weak self] args in self?.admin.onShare?(Self.text(args, 0)) }
        action(libraries, "channelVisibility.revokeLink") { [weak self] _ in
            guard let self, self.rights?.canInviteByLink == true else { return }
            self.run { await self.admin.change(self.chat) { _ = try await self.account.replacePrimaryLink(self.chat) } }
        }
        action(libraries, "channelVisibility.manageLinks") { [weak self] _ in if let self { self.admin.push(AdminLinksPage(self.admin, self.chat)) } }
        action(libraries, "channelVisibility.openLink") { [weak self] _ in
            guard let self, self.rights?.canInviteByLink == true, let link = self.full?.object("invite_link") else { return }
            self.openModal(AdminLinkPage(self.admin, self.chat, link) { [weak self] in self?.start() })
        }
        // The document asked: the other chat becomes private and its link is free again.
        answering(libraries, "channelVisibility.revokePeer") { [weak self] args in
            guard let self, let id = Int64(Self.text(args, 1)), self.taken?.contains(id) == true else { return [.bool(false)] }
            do { try await self.account.setUsername(id, "") } catch { self.admin.fail(error); return [.bool(false)] }
            await self.readTaken()
            return [.bool(true)]
        }
        action(libraries, "channelVisibility.setActive") { [weak self] args in
            guard let self, self.rights?.canSetType == true else { return }
            self.run { await self.admin.change(self.chat) { try await self.account.setUsernameActive(self.chat, Self.text(args, 0), Self.flag(args, 1)) } }
        }
        action(libraries, "channelVisibility.reorder") { [weak self] args in
            guard let self, self.rights?.canSetType == true else { return }
            let active = Self.strings(args, 0).filter(self.names.active.contains)
            self.run { await self.admin.change(self.chat) { try await self.account.reorderUsernames(self.chat, active) } }
        }
        action(libraries, "channelVisibility.fragment") { [weak self] args in self?.admin.onOpenLink?("https://fragment.com/username/" + Self.text(args, 0)) }
        action(libraries, "channelVisibility.premium") { [weak self] _ in self?.admin.onSettings?("premium") }
        libraries.implementAction("channelVisibility.save") { [weak self] args, call in
            self?.run {
                guard let self else { return }
                let saved = await self.save(selected: Self.optional(args, 1), username: Self.optional(args, 2), forwarding: args.count > 3 && !args[3].isNull ? Self.flag(args, 3) : nil,
                                            joinToSend: Self.optional(args, 4).map { $0 == "members" }, approve: args.count > 5 && !args[5].isNull ? Self.flag(args, 5) : nil)
                if saved { self.admin.pop(self) } else { call.send(Self.text(args, 0), []) }
            }
            call.reply()
        }
    }
    private func publicLink(_ chat: Int64) -> String {
        guard let id = account.store.chats[chat]?.raw.object("type")?.int("supergroup_id"), let name = account.store.supergroups[id]?.object("usernames")?.strings("active_usernames").first else { return "" }
        return "t.me/" + name
    }

    /// Saves what changed, in the Mac's order; making the chat private asks first (its link would be gone).
    @MainActor func save(selected: String?, username: String?, forwarding: Bool?, joinToSend: Bool?, approve: Bool?) async -> Bool {
        guard let rights, rights.canSetType else { return false }
        let old = names, group = self.group, makesPrivate = selected == "private" && !old.active.isEmpty
        if makesPrivate {
            let text = strings.filled(rights.isChannel ? "ChannelVisibility.Confirm.MakePrivate.Channel" : "ChannelVisibility.Confirm.MakePrivate.Group", old.active[0])
            guard await admin.confirm("", text, ok: strings("Modal.OK", fallback: "OK")) else { return false }
        }
        return await admin.change(chat) { [self] in
            if let forwarding, forwarding == (account.store.chats[chat]?.raw.bool("has_protected_content") == true) { try await account.setProtectedContent(chat, !forwarding) }
            if let joinToSend, joinToSend != (group?.bool("join_to_send_messages") == true) { try await account.setJoinToSend(chat, joinToSend) }
            if let approve, group != nil, approve != (group?.bool("join_by_request") == true) { try await account.setJoinByRequest(chat, approve, guardBot: approve ? full?.int("guard_bot_user_id") ?? 0 : 0) }
            if makesPrivate {
                if !old.editable.isEmpty { try await account.setUsername(chat, "") }
                for name in old.active where name != old.editable { try await account.setUsernameActive(chat, name, false) }
            } else if selected != "private", let username, username != old.editable {
                let id = try await admin.supergroup(self)
                try await account.setUsername(id, username)
            }
        }
    }
}

/// Whether new members see what was written before (peerinfo.prehistory.loom).
public final class AdminHistoryPage: AdminPage {
    private var visible: Bool

    init(_ admin: Admin, _ chat: Int64) {
        visible = admin.full[chat]?.bool("is_all_history_available") == true
        super.init(admin, chat, "peerinfo.prehistory", [])
        title = strings("Telegram.PreHistorySettingsController", fallback: strings("PeerInfo.PreHistory"))
        state = ["visible": .bool(visible), "group": .bool(rights?.kind == .basicGroup)]
        done = "Navigation.Done"
    }
    override public func event(_ name: String, _ args: [Value]) {
        if name == "open" {
            visible = Self.text(args, 0) == "visible"
            view?.runtime.set("visible", .bool(visible))
            LoomTransaction.flush()
        }
        if name == "done" { run { [self] in if await save(visible) { admin.pop(self) } } }
    }
    @MainActor func save(_ visible: Bool) async -> Bool {
        guard let rights, rights.canRestrict || rights.isCreator else { return false }
        guard visible != (full?.bool("is_all_history_available") == true) else { return true }
        return await admin.change(chat) { [self] in
            let id = try await admin.supergroup(self)
            try await account.setAllHistory(id, visible)
        }
    }
}

/// Topics on or off, and how they are shown (forum.settings.loom).
public final class AdminForumPage: AdminPage {
    init(_ admin: Admin, _ chat: Int64) { super.init(admin, chat, "forum.settings", ["forumSettings"]) }

    override func start() { run { [self] in await admin.reload(chat) } }
    override public func install(into libraries: LoomLibraries) {
        source(libraries, "forumSettings.state") { [unowned self] in
            guard let rights else { return .record(["ready": .bool(true), "channel": .null]) }
            let group = account.store.supergroups[rights.groupId]
            return .record(["ready": .bool(true), "channel": .record(["isForum": .bool(rights.isForum), "displayForumAsSidebar": .bool(group?.bool("has_forum_sidebar") == true), "displayForumAsTabs": .bool(group?.bool("has_forum_tabs") == true || !rights.isForum)])])
        }
        answering(libraries, "forumSettings.save") { [weak self] args in
            await self?.save(Self.flag(args, 1), Self.text(args, 2))
            return []
        }
    }
    @MainActor func save(_ on: Bool, _ mode: String) async {
        guard rights?.canSetForum == true else { return }
        if on, rights?.isForum != true, (full?.int("linked_chat_id") ?? 0) != 0 { admin.modals.info(text: strings("PeerInfo.TopicsLimitedDiscussionGroups")); return }
        await admin.change(chat) { [self] in
            let id = try await admin.supergroup(self)
            try await account.setForum(id, on, mode: mode)
        }
    }
}
