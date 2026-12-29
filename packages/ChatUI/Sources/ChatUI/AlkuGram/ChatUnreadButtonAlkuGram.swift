import AlkuGramBase
import ChatHistoryModel
import ChatModeTypes
import Foundation
import HostedRows
import TelegramCore

/// The button back to the first unread message, shown once the reader has scrolled past the "Unread Messages" line.
enum ChatUnreadButtonAlkuGram {
    /// Row 0 is the newest, so the first unread message is the row before the line.
    static func firstUnread<Row>(_ rows: Range<Int>, isLine: (Int) -> Bool, message: (Int) -> Row?) -> Row? {
        rows.first(where: isLine).flatMap { $0 > 0 ? message($0 - 1) : nil }
    }

    static func shows(_ settings: AlkuGramSettings, mode: ChatMode, peer: EnginePeer.Id, unread: EngineMessage.Index?, oldest: EngineMessage.Index?) -> Bool {
        guard mode == .history, let unread, let oldest, oldest > unread else { return false }
        return settings.showsUnreadButton(isPrivate: peer.namespace == Namespaces.Peer.CloudUser || peer.namespace == Namespaces.Peer.SecretChat)
    }
}

extension ChatController {
    func showUnreadButton(_ rows: Range<Int>, oldest: EngineMessage.Index?) {
        let history = genericView.history
        alkuGram.unread = alkuGram.unread ?? ChatUnreadButtonAlkuGram.firstUnread(rows, isLine: { history.optionalItem(at: $0) is ChatLoomUnreadRowItem }, message: {
            (history.optionalItem(at: $0) as? ChatHistoryMessageRow)?.firstMessage.map { EngineMessage.Index($0) }
        })
        let shows = ChatUnreadButtonAlkuGram.shows(AlkuGramSettingsStore.shared.current, mode: mode, peer: chatInteraction.peerId, unread: alkuGram.unread, oldest: oldest)
        guard shows != alkuGram.showsUnread else { return }
        alkuGram.showsUnread = shows
        genericView.openUnreadAbove = { [weak self] in
            guard let self, let unread = alkuGram.unread else { return }
            chatInteraction.focusMessageId(nil, .init(messageId: unread.id, string: nil), .CenterEmpty)
        }
        genericView.show(unreadAbove: shows)
    }
}
