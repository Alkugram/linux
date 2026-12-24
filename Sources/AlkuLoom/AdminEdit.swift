import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import TDClient

/// The Edit page (alkugram.admin.edit.loom): what the account's rights in the chat allow, in the Mac's order.
public final class AdminEditPage: AdminPage {
    private var links: Int?
    /// The title of the group's own stickers.
    private var stickers: String?
    /// The level a channel's automatic translation needs.
    private var translateLevel = 3

    init(_ admin: Admin, _ chat: Int64) {
        super.init(admin, chat, "alkugram.admin.edit", ["adminEdit"])
        title = strings("Navigation.Edit", fallback: "Edit")
    }

    override func start() {
        run { [self] in
            await admin.reload(chat)
            if rights?.canInviteByLink == true, let me = account.store.myId { links = try? await account.inviteLinks(chat, creator: me, revoked: false, limit: 1).total }
            if let set = full?.int("sticker_set_id"), set != 0 { stickers = try? await account.stickerSet(set).string("title") }
            if rights?.isChannel == true, let features = try? await account.boostFeatures(isChannel: true) { translateLevel = Int(features.int("min_automatic_translation_boost_level") ?? 3) }
            if let linked = full?.int("linked_chat_id"), linked != 0 { await admin.load([linked]) }
            update()
        }
    }

    struct Row: Equatable {
        var id: String, icon: String, title: String, value = "", badge = ""
        /// The boost level the row needs, when the chat is below it.
        var level = ""
        /// A switch: tapping the row turns it.
        var on: Bool?
    }
    /// "Level 3+", where the chat's boosts do not open what a row does.
    private func level(_ needed: Int) -> String {
        let level = Int(account.store.supergroups[rights?.groupId ?? 0]?.int("boost_level") ?? 0)
        return level < needed ? strings.filled("Boost.Badge.LevelPLus", "\(needed)") : ""
    }

    /// The page's rows, by section: what the Mac offers with these rights.
    func sections() -> [(rows: [Row], footer: String)] {
        guard let rights, let full else { return [] }
        let isChannel = rights.isChannel, isSuper = rights.kind != .basicGroup
        func row(_ id: String, _ icon: String, _ key: String, _ value: String = "", badge: String = "") -> Row {
            Row(id: id, icon: "icon.admin." + icon, title: strings(key), value: value, badge: badge)
        }
        func count(_ field: String) -> String { let n = Int(full.int(field) ?? 0); return n > 0 ? "\(n)" : "" }
        let linked = full.int("linked_chat_id") ?? 0
        var first: [Row] = [], second: [Row] = [], footer = ""
        func invites() -> [Row] {
            guard rights.canInviteByLink else { return [] }
            let requests = Int(account.store.joinRequests[chat]?.int("total_count") ?? 0)
            return [row("links", "links", "PeerInfo.InviteLinks", (links ?? 0) > 0 ? "\(links ?? 0)" : "")] + (requests > 0 ? [row("requests", "requests", "PeerInfo.MembersRequest", badge: "\(requests)")] : [])
        }
        let reactions = rights.isAdmin && rights.canChangeInfo ? [row("reactions", "reactions", "PeerInfo.Reactions", AdminReactionsPage.value(account.store.chats[chat]?.raw.object("available_reactions"), strings: strings, of: account.store.activeReactions.count))] : []
        var appearance = row("appearance", "appearance", "PeerInfo.ChannelAppearance")
        appearance.level = level(1)
        if rights.canSetType {
            first.append(row("type", isChannel ? "channelType" : "groupType", isChannel ? "PeerInfo.ChannelType" : "PeerInfo.GroupType",
                             strings(rights.isPublic ? "PeerInfo.GroupType.Public" : "PeerInfo.GroupType.Private")))
        }
        if isChannel {
            first += invites()
            if rights.canChangeInfo { first.append(appearance) }
            if rights.canChangeInfo {
                var translate = row("translate", "translate", "PeerInfo.AutoTranslateMessages")
                translate.level = translates ? "" : level(translateLevel)
                translate.on = translate.level.isEmpty ? translates : nil
                first.append(translate)
            }
            first += reactions
            if rights.canChangeInfo { first.append(row("discussion", "discussion", "PeerInfo.Discussion", linked == 0 ? strings("PeerInfo.Discussion.Add") : admin.title(linked))) }
        } else {
            if isSuper, rights.isAdmin, rights.canChangeInfo { first.append(appearance) }
            first += reactions
            // The Mac: a public group, or one with a linked channel, has no choice about its history.
            if linked != 0 {
                if rights.isAdmin { first.append(row("discussion", "discussion", "PeerInfo.LinkedChannel", admin.title(linked))) }
            } else if !rights.isPublic, isSuper ? rights.canRestrict && rights.kind == .supergroup : rights.isCreator {
                first.append(row("history", "discussion", "PeerInfo.PreHistory", strings(full.bool("is_all_history_available") ? "PeerInfo.PreHistory.Visible" : "PeerInfo.PreHistory.Hidden")))
            }
            if isSuper, rights.isAdmin, rights.canChangeInfo, full.bool("can_set_sticker_set") { first.append(Row(id: "stickers", icon: "icon.settings.settingsStickers", title: strings("PeerInfo.SetGroupStickersSet"), value: stickers ?? "")) }
            if rights.canSetForum, !rights.isForum || isSuper {
                first.append(row("topics", "topics", "PeerInfo.Forum", strings(rights.isForum ? "PeerInfo.DirectMessages.On" : "PeerInfo.DirectMessages.Off")))
                footer = strings("ForumSettings.TopicInfo")
            }
        }
        if rights.isAdmin, isSuper, rights.has("manageWelcomeMessages") {
            first.append(row("welcome", "welcome", "WelcomeMessage.Title", strings(account.store.chats[chat]?.raw.bool("has_welcome_messages") == true ? "PeerInfo.DirectMessages.On" : "PeerInfo.DirectMessages.Off")))
        }
        if rights.isAdmin {
            let members = account.store.memberCounts[(isSuper ? "s" : "b") + "\(rights.groupId)"] ?? 0
            let people = isSuper ? full.bool("can_get_members") || isChannel || rights.canRestrict : true
            let memberRow = people ? [row("members", "members", isChannel ? "PeerInfo.Subscribers" : "PeerInfo.Members", members > 0 ? "\(members)" : "")] : []
            let admins = row("admins", "admins", "PeerInfo.Administrators", count("administrator_count"))
            if isChannel { second = [admins] + memberRow } else {
                second = memberRow + invites()
                if rights.canRestrict, rights.kind != .gigagroup {
                    second.append(row("permissions", "permissions", "PeerInfo.Permissions", AdminPermissionsPage.count(ChatRights.permissions(account.store.chats[chat]?.raw.object("permissions")), forum: rights.isForum)))
                }
                second.append(admins)
            }
            if isSuper {
                if full.bool("can_get_statistics") { second.append(row("stats", "stats", "PeerInfo.Statistics")) }
                if AdminEarningsPage.isOffered(full) { second.append(Row(id: "earnings", icon: "icon.settings.settingsStars", title: strings("Stats.Monetization"))) }
                second.append(row("boosts", "boosts", "Stats.Boosts"))
                if rights.canRestrict { second.append(row("removed", "removed", "PeerInfo.RemovedUsers", count("banned_count"))) }
                second.append(row("log", "log", "PeerInfo.RecentActions"))
            }
        } else { second = invites() }
        // The owner's: the community, or a new one around this chat.
        var third: [Row] = []
        if rights.isCreator, let community = admin.community {
            func item(_ id: String, _ icon: String, _ key: String, _ value: String = "") -> Row { Row(id: id, icon: icon, title: strings(key), value: value) }
            if let known = community(chat) {
                third = [Row(id: "community", icon: "icon.communityPendingRequests", title: strings("AlkuGram.Community", fallback: "Community"), value: known.name), item("communityRemove", "icon.profile_removed", "CommunityEdit.RemoveFromCommunity")]
            } else { third = [item("communityAdd", "icon.peerInfoAddMember", "AlkuGram.Community.Add")] }
        }
        return [(first, footer), (second, ""), (third, "")].filter { !$0.0.isEmpty }
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "adminEdit.state") { [unowned self] in
            guard let rights, let full else { return .record(["ready": .bool(false), "name": .string(""), "about": .string(""), "photo": .string(""), "canEdit": .bool(false), "channel": .bool(false), "sections": .list([]), "delete": .string("")]) }
            return .record([
                "ready": .bool(true), "name": .string(admin.title(chat)), "about": .string(full.string("description") ?? ""), "photo": .string(admin.avatar(chat, 100)),
                "canEdit": .bool(rights.canChangeInfo), "channel": .bool(rights.isChannel),
                "sections": .list(sections().enumerated().map { i, section in
                    .record(["id": .string("\(i)"), "footer": .string(section.footer), "rows": .list(section.rows.map {
                        .record(["id": .string($0.id), "icon": .string($0.icon), "title": .string($0.title), "value": .string($0.value), "badge": .string($0.badge),
                                 "level": .string($0.level.isEmpty ? "" : BoostBadge.prefix + $0.level), "levelWidth": .int(BoostBadge.width($0.level)),
                                 "switch": .bool($0.on != nil), "on": .bool($0.on == true)])
                    })])
                }),
                "delete": .string(rights.canDelete ? strings(rights.isChannel ? "PeerInfo.DeleteChannel" : "PeerInfo.DeleteGroup") : ""),
            ])
        }
        action(libraries, "adminEdit.open") { [weak self] args in self?.open(Self.text(args, 0)) }
        action(libraries, "adminEdit.photo") { [weak self] _ in self?.photo() }
        action(libraries, "adminEdit.delete") { [weak self] _ in self?.run { await self?.delete() } }
        answering(libraries, "adminEdit.save") { [weak self] args in [.bool(await self?.save(Self.text(args, 1), Self.text(args, 2)) ?? false)] }
    }

    func open(_ id: String) {
        guard sections().contains(where: { $0.rows.contains { $0.id == id } }) else { return }
        switch id {
        case "type": admin.push(AdminTypePage(admin, chat))
        case "history": admin.push(AdminHistoryPage(admin, chat))
        case "topics": admin.push(AdminForumPage(admin, chat))
        case "links": admin.push(AdminLinksPage(admin, chat))
        case "requests": admin.push(AdminRequestsPage(admin, chat))
        case "members": admin.push(AdminMembersPage(admin, chat))
        case "permissions": admin.push(AdminPermissionsPage(admin, chat))
        case "admins": admin.push(AdminAdminsPage(admin, chat))
        case "reactions": admin.push(AdminReactionsPage(admin, chat))
        case "discussion": admin.push(AdminDiscussionPage(admin, chat))
        case "appearance": admin.push(AdminAppearancePage(admin, chat))
        case "welcome": admin.onWelcome?(chat)
        case "translate": run { await self.setTranslates(!self.translates) }
        case "stickers": admin.push(AdminStickersPage(admin, chat))
        case "stats": admin.push(rights?.isChannel == true ? AdminChannelStatsPage(admin, chat) : AdminGroupStatsPage(admin, chat))
        case "earnings": admin.push(AdminEarningsPage(admin, chat))
        case "boosts": admin.push(AdminBoostsPage(admin, chat))
        case "log": admin.openLog(chat)
        case "community", "communityAdd", "communityRemove": admin.onCommunity?(chat, id)
        case "removed": admin.push(AdminRemovedPage(admin, chat))
        default: break
        }
    }

    private var translates: Bool { account.store.supergroups[rights?.groupId ?? 0]?.bool("has_automatic_translation") == true }
    /// ChannelInfoArguments.toggleAutoTranslate: a channel below the level gets the boost window instead.
    @MainActor private func setTranslates(_ on: Bool) async {
        guard let rights, rights.isChannel, rights.canChangeInfo else { return }
        if on, let status = try? await account.boostStatus(chat), Int(status.int("level") ?? 0) < translateLevel {
            admin.openBoost(chat, status, target: ("autotranslation", translateLevel))
            return
        }
        await admin.change(chat) { [self] in try await account.setAutomaticTranslation(chat, on) }
    }

    @MainActor func save(_ name: String, _ about: String) async -> Bool {
        guard rights?.canChangeInfo == true, !name.isEmpty else { return false }
        let old = (admin.title(chat), full?.string("description") ?? "")
        return await admin.change(chat) { [self] in
            if name != old.0 { try await account.setChatTitle(chat, name) }
            if about != old.1 { try await account.setChatDescription(chat, about) }
        }
    }

    private func photo() {
        guard rights?.canChangeInfo == true else { return }
        var items = [MenuItem("choose", "Peer.CreatePeer.Context.UpdatePhoto", "Update Photo", icon: "menu_shared_media"),
                     MenuItem("customize", "EditAvatar.Customize", "Sticker or Emoji", icon: "menu_view_sticker_set")]
        if account.store.chats[chat]?.photo != nil { items += [.separator, MenuItem("remove", "Peer.CreatePeer.Context.RemovePhoto", "Remove Photo", destructive: true, icon: "menu_delete")] }
        admin.onMenu?(items) { [weak self] picked in
            guard let self else { return }
            if picked == "remove" { self.run { await self.removePhoto() }; return }
            self.admin.onPickPhoto?(picked == "customize" ? self.chat : nil) { photo in
                guard let photo else { return }
                self.run { await self.admin.change(self.chat) { try await self.account.setChatPhoto(self.chat, photo.input()) } }
            }
        }
    }
    @MainActor func removePhoto() async {
        let what = strings("Peer.CreatePeer.Context.RemovePhoto", fallback: "Remove Photo")
        guard await admin.confirm(what + "?", "", ok: strings("Modal.Delete", fallback: "Delete")) else { return }
        await admin.change(chat) { [self] in try await account.setChatPhoto(chat, nil) }
    }

    @MainActor func delete() async {
        guard let rights, rights.canDelete else { return }
        let title = strings(rights.isChannel ? "PeerInfo.DeleteChannel" : "PeerInfo.DeleteGroup")
        guard await admin.confirm(title, strings(rights.isChannel ? "Confirm.DeleteAdminedChannel" : "PeerInfo.Confirm.DeleteGroupConfirmation"), ok: strings("Modal.Delete", fallback: "Delete")) else { return }
        do {
            try await account.deleteChatForAll(chat)
            admin.onChatDeleted?(chat)
        } catch { admin.fail(error) }
    }
}
