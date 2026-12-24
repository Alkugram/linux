import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// The Mac's settings of a community as modals: community.edit.loom (photo, name, who may add chats, its chats,
/// deleting), community.admins.loom with community.admins.rights.loom, and the removed users (peer.blocklist.loom).
/// Each control is checked against the user's own rights in the community; the documents ask before what cannot be undone.
extension CommunityLibrary {
    private func reply(_ call: LoomCall, _ event: String, _ values: [Value]) {
        call.send(event, values)
        LoomTransaction.flush()
    }
    /// "Only Admins", for what this administrator was not given.
    private func allowed(_ on: Bool) -> Bool {
        if !on { modals.info(text: strings("CommunityView.SomethingWentWrong")) }
        return on
    }

    // MARK: Settings

    public func openEdit(_ id: Int64) {
        guard store.isAdmin(id) else { return }
        let modal = modals.open("community.edit", button: strings("Navigation.Done", fallback: "Done"), meta: ["closeButton": .bool(true), "width": .int(380), "height": .int(620)], libraries: ["communityEdit", "navigate"],
                                implement: { [weak self] in self?.installEdit($0, id) }, done: { [weak self] _ in self?.uploads[id] = nil })
        modal?.onPrimary = { [weak modal] in modal?.view.handle("done"); return true }
        attempt { [store] in try await store.load(id) }
    }

    func editState(_ id: Int64) -> Value {
        guard let community = store.communities[id] else { return .record(["community": .null, "cached": .null, "limit": .int(limit), "stackScale": .double(1), "upload": .null]) }
        let photo = community.object("photo"), full = store.full[id]
        return .record([
            "community": .record(["title": .string(community.string("name") ?? ""), "avatar": .string(avatar(community.string("name") ?? "", photo?.object("small"), 90)), "photoCount": .int(photo == nil ? 0 : 1),
                                  "isCreator": .bool(store.isCreator(id)), "adminRights": store.isAdmin(id) ? .bool(true) : .null, "banManageLinkedPeers": .bool(community.object("permissions")?.bool("can_edit_chat_list") != true)]),
            "cached": full.map { full in
                .record(["adminsCount": .int(Int(full.int("administrator_count") ?? 0)), "pendingRequests": .int(Int(full.int("add_chat_request_count") ?? 0)), "kickedCount": .int(Int(full.int("banned_count") ?? 0)),
                         "links": .list(store.chats(id).map { link in
                             .record(["id": .string("\(link.chatId)"), "avatar": .string("peer:\(link.chatId)"), "title": .string(account.store.chats[link.chatId]?.title ?? ""),
                                      "memberCount": members(link.chatId).map(Value.int) ?? .null, "visible": .bool(!link.isHidden), "user": .null])
                         })])
            } ?? .null,
            "limit": .int(limit), "stackScale": .double(1), "upload": uploads[id].map { .record(["progress": .double(0.5), "image": .string("media:visual:f:" + $0)]) } ?? .null,
        ])
    }
    private var limit: Int { (account.store.options["community_chat_count_max"] as? NSNumber)?.intValue ?? 100 }

    func installEdit(_ libraries: LoomLibraries, _ id: Int64) {
        source(libraries, "communityEdit.state") { [weak self] _ in self?.editState(id) ?? .null }
        libraries.implementAction("navigate.chat") { [weak self] args, call in
            call.reply()
            if let chat = Self.id(args.first) { DispatchQueue.main.async { self?.modals.closeAll(); self?.openChat(chat) } }
        }
        func action(_ name: String, _ body: @escaping (CommunityLibrary, [Value], LoomCall) -> Void) {
            libraries.implementAction("communityEdit." + name) { [weak self] args, call in
                if let self { body(self, args, call) }
                call.reply()
            }
        }
        /// Sends, then tells the document how it went.
        func send(_ me: CommunityLibrary, _ call: LoomCall, _ event: String, _ first: [Value] = [], allowed: Bool, _ body: @escaping @MainActor () async throws -> Void) {
            guard allowed else { DispatchQueue.main.async { me.reply(call, event, first + [.bool(false)]) }; return }
            Task { @MainActor in
                do { try await body(); me.reply(call, event, first + [.bool(true)]) } catch { me.reply(call, event, first + [.bool(false)]) }
            }
        }
        action("save") { me, args, call in
            let name = args.first?.asString, only: Bool? = args.count > 1 && args[1] != .null ? args[1].isTruthy : nil
            send(me, call, "communityEditSaved", allowed: (name == nil || me.store.canRename(id)) && (only == nil || me.store.canBan(id))) {
                if let name { try await me.store.rename(id, name) }
                if let only { try await me.store.setAdminsOnly(id, only) }
            }
        }
        action("pickPhoto") { me, _, call in
            guard me.uploads[id] == nil, me.allowed(me.store.canRename(id)) else { return }
            me.pickPhoto { path in
                guard let path else { return }
                me.uploads[id] = path
                me.refresh()
                Task { @MainActor in
                    do { try await me.store.setPhoto(id, path) } catch { me.reply(call, "communityEditPhotoFailed", []) }
                    me.uploads[id] = nil
                    me.refresh()
                }
            }
        }
        // TDLib takes no message back here: the picture is already on its way.
        action("cancelPhotoUpload") { _, _, _ in }
        action("openAdmins") { me, _, _ in me.openAdmins(id) }
        action("openPendingRequests") { me, _, _ in if me.allowed(me.store.canEditChats(id)) { me.openRequests(id) } }
        action("openRemovedUsers") { me, _, _ in if me.allowed(me.store.canBan(id)) { me.openRemoved(id) } }
        action("pickChat") { me, args, call in
            Task { @MainActor in
                if let chat = await me.pickChat(args.first?.text ?? "", Set(me.store.chats(id).map(\.chatId))) { me.reply(call, "communityEditChatPicked", [.string("\(chat)")]) }
            }
        }
        action("openAddChat") { me, args, _ in if let chat = Self.id(args.first) { me.openAdd(chat, to: id) } }
        action("removeChat") { me, args, call in
            guard let chat = Self.id(args.first) else { return }
            send(me, call, "communityEditRemoved", [args[0]], allowed: me.store.canEditChats(id)) { try await me.store.remove(id, chat: chat) }
        }
        action("deleteCommunity") { me, _, call in
            send(me, call, "communityEditDeleted", allowed: me.store.isCreator(id)) { try await me.store.delete(id) }
        }
    }

    // MARK: Administrators

    public func openAdmins(_ id: Int64) {
        guard store.isAdmin(id) else { return }
        modals.open("community.admins", button: "", state: ["communityId": .string("\(id)")], meta: ["closeButton": .bool(true), "width": .int(380), "height": .int(480)], libraries: ["community", "peers"],
                    implement: { [weak self] in self?.installAdmins($0, id) }, done: { _ in })
        attempt { [store] in try await store.loadAdmins(id) }
    }

    func installAdmins(_ libraries: LoomLibraries, _ id: Int64) {
        installPeople(libraries)
        source(libraries, "community.admins") { [weak self] _ in
            guard let self else { return .null }
            let admins = self.store.admins[id]
            return .record(["canAdd": .bool(self.store.canPromote(id)), "loaded": .bool(admins != nil), "ids": .list((admins ?? []).map { .string("\($0.user)") }),
                            "roles": .record(Dictionary((admins ?? []).map { ("\($0.user)", Value.record(["creator": .bool($0.isCreator), "promoter": .string("")])) }, uniquingKeysWith: { a, _ in a }))])
        }
        libraries.implementAction("community.addAdmin") { [weak self] _, call in
            call.reply()
            guard let self, self.allowed(self.store.canPromote(id)) else { return }
            Task { @MainActor in
                guard let user = await self.pickUser(self.strings("CommunityAdmins.AddAdmin"), Set((self.store.admins[id] ?? []).map(\.user))) else { return }
                self.openRights(id, user)
            }
        }
        libraries.implementAction("community.openAdmin") { [weak self] args, call in
            call.reply()
            guard let self, args.count > 1, let user = Self.id(args[1]) else { return }
            self.openRights(id, user)
        }
    }

    /// The rights of an administrator, or of someone who is to become one. Whom the user may not edit, the document shows
    /// without its switches (as it shows the owner).
    public func openRights(_ id: Int64, _ user: Int64) {
        let admin = store.admins[id]?.first { $0.user == user }
        let canEdit = admin.map { !$0.isCreator && $0.canBeEdited && store.canPromote(id) } ?? store.canPromote(id)
        modals.open("community.admins.rights", button: strings(admin == nil ? "CommunityAdmin.AddAdmin" : canEdit ? "CommunityAdmin.Save" : "Navigation.Done", fallback: "Done"), libraries: ["community", "peers"], implement: { [weak self] libraries in
            guard let self else { return }
            self.installPeople(libraries)
            let rights = admin?.rights ?? CommunityStore.Rights.all
            libraries.implementSource("community.adminEditor") { _, _, emit in
                emit(.record(["id": .string("\(user)"), "role": .string(!canEdit ? "creator" : admin == nil ? "member" : "admin"),
                              "rights": .record(["changeInfo": .bool(rights.changeInfo), "manageLinkedPeers": .bool(rights.editChats), "banUsers": .bool(rights.ban)])]))
                return {}
            }
            libraries.implementAction("community.updateAdminRights") { args, call in
                call.reply()
                guard canEdit, let value = args.first else { return }
                var new: CommunityStore.Rights?
                if case let .record(edits) = value {
                    new = CommunityStore.Rights(changeInfo: edits["changeInfo"]?.isTruthy == true, editChats: edits["manageLinkedPeers"]?.isTruthy == true, promote: rights.promote && admin != nil, ban: edits["banUsers"]?.isTruthy == true)
                } else if admin == nil { return }
                Task { @MainActor in
                    do {
                        try await self.store.setRights(id, user, new)
                        self.reply(call, "adminRightsResult", [.null])
                    } catch { self.reply(call, "adminRightsResult", [.string("Channel.Admins.AddAdminError")]) }
                }
            }
        }, done: { _ in })
    }

    private func installPeople(_ libraries: LoomLibraries) {
        libraries.implementSource("peers.get") { [weak self] args, _, emit in
            let ids = (args.first?.asList ?? []).compactMap { Self.id($0) }
            guard let self else { return {} }
            Task { @MainActor in
                await self.account.loadUsers(ids.filter { self.account.store.users[$0] == nil })
                emit(.list(ids.map { .record(["id": .string("\($0)"), "title": .string(self.name($0)), "avatar": .string(self.userAvatar($0, 40))]) }))
                LoomTransaction.flush()
            }
            return {}
        }
    }
    func name(_ user: Int64) -> String { account.store.users[user]?.name ?? account.store.chats[user]?.title ?? strings("Peer.DeletedUser", fallback: "Deleted Account") }

    // MARK: Removed users

    public func openRemoved(_ id: Int64) {
        guard store.canBan(id) else { return }
        modals.open("peer.blocklist", title: strings("CommunityEdit.RemovedUsers"), button: "", meta: ["closeButton": .bool(true), "width": .int(380), "height": .int(480)], libraries: ["blocklist"], implement: { [weak self] libraries in
            guard let self else { return }
            var removing: Set<Int64> = []
            self.source(libraries, "blocklist.state") { [weak self] args in
                guard let self else { return .null }
                let query = (args.first?.asString ?? "").lowercased(), banned = self.store.banned[id]
                return .record(["ready": .bool(banned != nil), "channel": .bool(banned?.isEmpty == false || self.store.canBan(id)), "loading": .bool(banned == nil), "canBan": .bool(self.store.canBan(id)), "isGroup": .bool(false), "isChannel": .bool(false), "isCommunity": .bool(true),
                                "peers": .list((banned ?? []).filter { query.isEmpty || self.name($0.member).lowercased().contains(query) }.map { person in
                                    .record(["id": .string("\(person.member)"), "title": .string(self.name(person.member)), "avatar": .string(self.userAvatar(person.member, 36)), "editable": .bool(self.store.canBan(id)), "removing": .bool(removing.contains(person.member)),
                                             "status": .record(["restrictedBy": person.by != 0 ? .string(self.name(person.by)) : .null, "blocked": .bool(true), "botAccess": .null, "presence": .string("")])])
                                })])
            }
            func unban(_ args: [Value], _ call: LoomCall) {
                call.reply()
                guard let person = Self.id(args.first), self.store.canBan(id) else { return }
                removing.insert(person)
                self.refresh()
                self.attempt {
                    defer { removing.remove(person); self.refresh() }
                    try await self.store.setBanned(id, person, false)
                }
            }
            libraries.implementAction("blocklist.unban", unban)
            // There is no returning to a community, only to its chats.
            libraries.implementAction("blocklist.returnToGroup", unban)
            libraries.implementAction("blocklist.loadMore") { [weak self] _, call in call.reply(); self?.attempt { try await self?.store.loadBanned(id, more: true) } }
            libraries.implementAction("blocklist.openInfo") { [weak self] args, call in
                call.reply()
                if let person = Self.id(args.first) { DispatchQueue.main.async { self?.modals.closeAll(); self?.openProfile(person) } }
            }
            libraries.implementAction("blocklist.add") { [weak self] _, call in
                call.reply()
                guard let self, self.store.canBan(id) else { return }
                Task { @MainActor in await self.ban(id) }
            }
        }, done: { _ in })
        attempt { [store] in try await store.loadBanned(id) }
    }

    /// Picks someone and asks; a ban in a community is one in all of its chats.
    @MainActor private func ban(_ id: Int64) async {
        guard let person = await pickUser(strings("Channel.Blacklist.RemoveUser", fallback: "Remove User"), Set((store.banned[id] ?? []).map(\.member) + [account.store.myId ?? 0])) else { return }
        let text = String(format: strings("AlkuGram.Community.BanConfirm", fallback: "Remove %@ from this community and ban them in all of its chats?"), name(person))
        guard await modals.confirm(text: text, ok: strings("CommunityEdit.Remove"), destructive: true) else { return }
        attempt { [store] in try await store.setBanned(id, person, true) }
    }

    // MARK: From a chat's own Edit page

    /// Takes a chat out of its community, after asking.
    @MainActor public func askRemove(_ chat: Int64, from id: Int64) async -> Bool {
        guard await modals.confirm(title: strings("GroupInfo.RemoveGroupFromCommunity"), text: strings("GroupInfo.RemoveGroupFromCommunityConfirm"), ok: strings("CommunityEdit.Remove"), destructive: true) else { return false }
        do { try await store.remove(id, chat: chat); return true } catch { modals.toast(strings("CommunityView.SomethingWentWrong")); return false }
    }
}
