import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

extension Admin {
    /// The window for an administrator who deletes messages of others in a supergroup (the Mac's mustManageDeleteMessages);
    /// false: the ordinary question will do.
    public func moderate(_ messages: [HistoryMessage], delete: @escaping () -> Void) -> Bool {
        guard let chat = messages.first?.chatId, messages.allSatisfy({ $0.chatId == chat }), let rights = rights(chat), !rights.isChannel, rights.kind != .basicGroup, rights.has("deleteMessages") else { return false }
        var peers: [Int64] = []
        for message in messages {
            guard let peer = message.senderUserId ?? message.senderChatId, peer != account.store.myId, peer != chat, !message.isOutgoing else { continue }
            if !peers.contains(peer) { peers.append(peer) }
        }
        guard !peers.isEmpty else { return false }
        let page = AdminModerationPage(self, chat, messages, peers, delete: delete)
        return page.openModal(page) != nil
    }

    /// Takes someone's reactions off a message, after a question.
    public func confirmDeleteReactions(_ message: HistoryMessage, of peer: Int64) {
        Task { @MainActor in
            guard await confirm(strings("DeleteGroupMessages.DeleteAllReactions"), strings.filled("Chat.Reactions.DeleteAllFromPeerConfirm", name(peer)), ok: strings("Confirm.Delete", fallback: "Delete")) else { return }
            _ = await change(message.chatId) { try await account.deleteReactions(message.chatId, message: message.id, of: peer) }
        }
    }
}

/// Deleting messages of others (chat.delete_group_messages.loom): with them everything these people wrote, their
/// reactions, a report of spam, and a ban or restrictions.
final class AdminModerationPage: AdminPage {
    private let messages: [HistoryMessage], peers: [Int64], delete: () -> Void

    init(_ admin: Admin, _ chat: Int64, _ messages: [HistoryMessage], _ peers: [Int64], delete: @escaping () -> Void) {
        self.messages = messages
        self.peers = peers
        self.delete = delete
        super.init(admin, chat, "chat.delete_group_messages", ["groupMessageModeration"])
    }

    // The document counts with one bit for each right, and one for all media.
    private static let mediaBit = 1 << 20
    private static let titles = ["text": "Channel.BanUser.PermissionSendMessages", "media": "Channel.BanUser.PermissionSendMedia", "links": "Channel.BanUser.PermissionEmbedLinks", "polls": "Channel.BanUser.PermissionSendPolls",
                                 "changeInfo": "Channel.BanUser.PermissionChangeGroupInfo", "addMembers": "Channel.BanUser.PermissionAddMembers", "pinMessages": "Channel.EditAdmin.Permission.PinMessages", "editRank": "ChannelPermissions.EditOwnTags",
                                 "topics": "Channel.EditAdmin.Permission.CreateTopics", "photos": "Channel.EditAdmin.Permission.SendPhotos", "videos": "Channel.EditAdmin.Permission.SendVideos", "stickers": "Channel.BanUser.PermissionSendStickersAndGifs",
                                 "music": "Channel.EditAdmin.Permission.SendMusic", "files": "Channel.EditAdmin.Permission.SendFiles", "voice": "Channel.EditAdmin.Permission.SendVoice", "videoMessages": "Channel.EditAdmin.Permission.SendInstantVideo", "reactions": "ChannelPermissions.SendReactions"]
    private func right(_ name: String) -> Value {
        let depends = name == "media" ? Restrictions.media : name == "text" ? Restrictions.mask(["links"]) : 0
        return .record(["id": .int(name == "media" ? Self.mediaBit : Restrictions.mask([name])), "titleKey": .string(Self.titles[name] ?? ""), "dependencyMask": .int(depends)])
    }

    override func install(into libraries: LoomLibraries) {
        source(libraries, "groupMessageModeration.options") { [unowned self] in
            guard let rights else { return .record(["ready": .bool(false)]) }
            let media = ChatRights.permissionNames.filter(\.media).map(\.name), missing = Restrictions.all & ~Restrictions.mask(rights.permissions)
            return .record([
                "ready": .bool(true), "reactionAuthor": .null, "messageCount": .int(messages.count), "groupTitle": .string(admin.title(chat)), "peerIds": .list(peers.map { .string("\($0)") }),
                "peers": .list(peers.map { .record(["id": .string("\($0)"), "title": .string(admin.name($0)), "compactTitle": .string(account.store.users[$0].map { $0.firstName.isEmpty ? admin.name($0.id) : $0.firstName } ?? admin.name($0)), "avatar": .string(admin.avatar($0, 26))]) }),
                "canBan": .bool(rights.has("banUsers")), "canDeleteReactions": .bool(true), "textRight": .int(Restrictions.mask(["text"])), "mediaRight": .int(Self.mediaBit),
                "rights": .list((["text", "media"] + AdminPermissionsPage.shown(forum: rights.isForum).filter { $0 != "text" && !media.contains($0) }).map(right)), "mediaRights": .list(media.map(right)),
                "defaultBanMask": .int(missing | (missing & Restrictions.media == Restrictions.media ? Self.mediaBit : 0)),
            ])
        }
        // Communities have no ban here: the group's own stays.
        source(libraries, "groupMessageModeration.community") { .record(["canBan": .bool(false), "joinedIds": .list([]), "creatorIds": .list([]), "chats": .record([:])]) }
        answering(libraries, "groupMessageModeration.authorize") { _ in [.string("allowed")] }
        answering(libraries, "groupMessageModeration.apply") { [weak self] args in
            guard let self, args.count > 1, case let .record(chosen) = args[1] else { return [.string("cancelled")] }
            return [.string(await self.apply(chosen) ? "applied" : "cancelled")]
        }
    }

    /// The report goes first, while the messages are there; the ban last, so that a refusal leaves the rest done.
    @MainActor private func apply(_ chosen: LoomRecord) async -> Bool {
        func peers(_ key: String) -> [Int64] { let ids = Set((chosen[key]?.asList ?? []).map(\.text)); return self.peers.filter { ids.contains("\($0)") } }
        let history = peers("history"), reactions = peers("reactions"), banned = rights?.has("banUsers") == true ? peers("ban") : []
        let allowed = (chosen["rights"]?.asList ?? []).compactMap(\.asDouble).reduce(0) { $0 | Int($1) }
        let permissions = Restrictions.names(allowed & Restrictions.all).intersection(rights?.permissions ?? [])
        return await admin.change(chat) { [self] in
            if chosen["spam"]?.isTruthy == true { try await account.reportSpam(chat, messages.map(\.id)) }
            if chosen["delete"]?.isTruthy == true { delete() }
            for peer in history { try await account.deleteMessages(chat, of: peer) }
            for peer in reactions { try await account.deleteReactions(chat, of: peer) }
            for peer in banned {
                if chosen["banFully"]?.isTruthy == true { try await account.ban(chat, peer) } else {
                    let status = try? await account.member(chat, peer).object("status")
                    let isMember = status?.type == "chatMemberStatusRestricted" ? status?.bool("is_member") == true : !["chatMemberStatusLeft", "chatMemberStatusBanned"].contains(status?.type ?? "")
                    try await account.restrict(chat, peer, permissions, until: 0, isMember: isMember)
                }
            }
        }
    }
}

extension DemoAdmin {
    /// Demo mode: what a moderator takes away goes.
    func installModeration() {
        func gone(_ chat: Int64, _ ids: [Int64]) { server.push(TDObject("updateDeleteMessages", ["chat_id": chat, "message_ids": ids, "is_permanent": true, "from_cache": false])) }
        func sender(_ request: TDObject) -> Int64 { request.object("sender_id")?.int("user_id") ?? request.object("sender_id")?.int("chat_id") ?? 0 }
        server.on("deleteChatMessagesBySender") { [unowned self] request in
            let chat = request.int("chat_id") ?? 0
            gone(chat, account.history.messages(chat).filter { ($0.senderUserId ?? $0.senderChatId) == sender(request) }.map(\.id))
            return TDObject("ok")
        }
        for type in ["deleteAllRecentMessageReactionsFromSender", "deleteMessageReactionsFromSender", "reportSupergroupSpam"] { server.on(type, TDObject("ok")) }
    }
}
