import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The bar over a stranger's chat (`chatActionBar`): add to contacts, block, report spam, unarchive, share the phone
/// number — the Mac's HeaderActions (chat.header.part.panels.loom), its buttons as headerActionButtons makes them.
public struct ChatActionBar: Equatable {
    public struct Button: Equatable {
        public var id: String
        public var title: String
        public var red: Bool
    }
    public var buttons: [Button]

    public init?(_ bar: TDObject?, peerName: String, strings: Strings) {
        let unarchive = bar?.bool("can_unarchive") == true
        let add = Button(id: "add", title: strings("PeerInfo.AddContact", fallback: "Add Contact"), red: false)
        let report = Button(id: "report", title: strings("Chat.Header.ReportSpam", fallback: "Report Spam"), red: true)
        switch bar?.type {
        case "chatActionBarReportSpam": buttons = [report]
        case "chatActionBarReportAddBlock":
            // The Mac offers "Add" until the chat was archived by itself.
            buttons = (unarchive ? [] : [add]) + [Button(id: "block", title: strings("PeerInfo.BlockUser", fallback: "Block User"), red: true)]
        case "chatActionBarAddContact":
            buttons = [Button(id: "add", title: strings("PeerInfo.AddUserToContact", fallback: "Add %@ to Contacts").replacingFirst("%@", with: peerName), red: false)]
        case "chatActionBarSharePhoneNumber": buttons = [Button(id: "share", title: strings("PeerInfo.ShareMyInfo", fallback: "Share My Contact Info"), red: false)]
        case "chatActionBarBotInvite": buttons = [report, Button(id: "blockBot", title: strings("Chat.HeaderController.BlockBot", fallback: "Block Bot"), red: true)]
        case "chatActionBarJoinRequest":
            // The Mac's HeaderRequestChat: one line that tells who writes and why; a click says when it was asked.
            let words = strings.filled(bar?.bool("is_channel") == true ? "Chat.InviteRequestAdminChannel" : "Chat.InviteRequestAdminGroup", peerName, bar?.string("title") ?? "")
            buttons = [Button(id: "requested", title: words.replacingOccurrences(of: "**", with: ""), red: false)]
        default: return nil // no bar, or chatActionBarInviteMembers, which the Mac does not show either
        }
        if unarchive { buttons.append(Button(id: "unarchive", title: strings("PeerInfo.Unarchive", fallback: "Unarchive"), red: false)) }
    }

    var record: Value {
        .record(["buttons": .list(buttons.map { .record(["id": .string($0.id), "title": .string($0.title), "color": .string($0.red ? "red" : "text")]) })])
    }
}

extension ChatPaneLibrary {
    /// The open chat's bar, unless a thread or the join requests take its place.
    public var actionBar: ChatActionBar? {
        guard let chatId, chatId != account.store.myId, let chat = account.store.chats[chatId] else { return nil }
        let name = chat.userId.flatMap { account.store.users[$0]?.firstName }.flatMap { $0.isEmpty ? nil : $0 } ?? chat.title
        return ChatActionBar(chat.raw.object("action_bar"), peerName: name, strings: strings)
    }
}
