import AlkuGramBase
import Foundation
import TelegramCore
import XCTest
@testable import ChatListUI

final class ChatListAlkuGramTests: XCTestCase {
    func testALockedFolderAsksUntilItIsOpened() {
        let suite = "ChatListAlkuGramTests-\(UUID().uuidString)", rules = AlkuGramChatRules(defaults: UserDefaults(suiteName: suite)!, interval: { -1 })
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let folder = ChatListFilter.filter(id: 4, title: ChatFolderTitle(text: "Work", entities: [], enableAnimations: false), emoticon: nil,
            data: ChatListFilterData(isShared: false, hasSharedLinks: false, categories: [], excludeMuted: false, excludeRead: false, excludeArchived: false, includePeers: ChatListFilterIncludePeers(), excludePeers: [], color: nil))
        XCTAssertFalse(chatListFolderAsksToUnlock(folder, rules: rules))
        rules.setFolderLocked(4, true)
        XCTAssertTrue(chatListFolderAsksToUnlock(folder, rules: rules))
        XCTAssertFalse(chatListFolderAsksToUnlock(.allChats, rules: rules))
        rules.markFolderUnlocked(4)
        XCTAssertFalse(chatListFolderAsksToUnlock(folder, rules: rules))
        rules.lockAll()
        XCTAssertTrue(chatListFolderAsksToUnlock(folder, rules: rules))
    }

    func testAUserFoundByIDIsFirstAndOnlyOnce() {
        func found(_ id: Int64) -> FoundPeer {
            FoundPeer(peer: .user(TelegramUser(id: EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(id)), accessHash: nil, firstName: "Sample", lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)), subscribers: nil)
        }
        let founds = ([found(1)], [found(2)])
        XCTAssertEqual(withUserById(found(3).peer, founds).0.map(\.peer.id), [found(3).peer.id, found(1).peer.id])
        XCTAssertEqual(withUserById(found(2).peer, founds).0.map(\.peer.id), [found(1).peer.id])
        XCTAssertEqual(withUserById(nil, founds).0.count, 1)
    }
}
