import AlkuGramBase
import ChatCore
import ChatModeTypes
import Foundation
import LoomCore
import SwiftSignalKit
import TelegramCore
import UITestSupport
import XCTest
@testable import ChatUI

final class ChatAlkuGramTests: XCTestCase {
    private let user = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(11))
    private let me = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(1))
    private let channelId = EnginePeer.Id(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(77))

    private func id(_ value: Int32, _ peer: EnginePeer.Id? = nil) -> EngineMessage.Id { EngineMessage.Id(peerId: peer ?? user, namespace: Namespaces.Message.Cloud, id: value) }

    private func message(_ value: Int32, _ peer: EnginePeer.Id? = nil, flags: EngineMessage.Flags = [.Incoming], isForward: Bool = false, text: String = "hello", attributes: [EngineMessage.Attribute] = [],
                         media: [EngineRawMedia] = [], peers: [EngineRawPeer] = []) -> EngineRawMessage {
        let forward = isForward ? EngineMessage.ForwardInfo(author: nil, source: nil, sourceMessageId: nil, date: 1, authorSignature: "Sample", psaType: nil, flags: []) : nil
        return makeChatTestMessage(stableId: UInt32(value), id: id(value, peer), timestamp: 1_800_000_000, flags: flags, forwardInfo: forward, text: text, attributes: attributes, media: media,
                                   peers: EngineSimpleDictionary(Dictionary(peers.map { ($0.id, $0) }, uniquingKeysWith: { $1 })))
    }

    private func settings(_ change: (inout AlkuGramSettings) -> Void) -> AlkuGramSettings {
        var settings = AlkuGramSettings()
        change(&settings)
        return settings
    }

    func testAnOwnForwardOpensItsSource() {
        let source = AlkuGramForwardSourceMessageAttribute(messageId: id(5, channelId))
        func found(_ message: EngineRawMessage) -> EngineMessage.Id? { ChatMessageAlkuGram.forwardSource(message, accountPeerId: me) }
        XCTAssertEqual(found(message(1, flags: [], isForward: true, attributes: [source])), id(5, channelId))
        XCTAssertNil(found(message(1, isForward: true, attributes: [source])), "somebody else's forward")
        XCTAssertNil(found(message(1, flags: [], attributes: [source])), "not a forward")
        XCTAssertEqual(found(message(1, me, isForward: true, attributes: [source])), id(5, channelId), "Saved Messages")
        XCTAssertNil(found(message(1, me, isForward: true, attributes: [source, SourceReferenceMessageAttribute(messageId: id(5, channelId))])), "upstream has its own button")
    }

    func testViewsGainedAreCountedInOwnChannelsOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-views-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tracker = AlkuGramViewsTracker()
        tracker.open(folder)
        func gain(_ views: Int, value: Int32, flags: TelegramChannelFlags, isGroup: Bool = false, settings: AlkuGramSettings) -> Int? {
            let channel = makeChatTestChannel(id: channelId, title: "Sample", info: isGroup ? .group(.init(flags: [])) : .broadcast(.init(flags: [])), flags: flags)
            return ChatMessageAlkuGram.viewsGain(message(value, channelId, peers: [channel]), views: views, settings: settings, tracker: tracker)
        }
        let on = settings { $0.showViewsGain = true }
        XCTAssertEqual(gain(100, value: 1, flags: .isCreator, settings: on), 100, "all views of a post of today are today's")
        XCTAssertEqual(gain(107, value: 1, flags: .isCreator, settings: on), 107)
        XCTAssertNil(gain(109, value: 1, flags: .isCreator, settings: settings { $0.showViewsGain = false }))
        XCTAssertNil(gain(100, value: 2, flags: [], settings: on))
        XCTAssertNil(gain(107, value: 2, flags: [], settings: on))
        XCTAssertNil(gain(100, value: 3, flags: .isCreator, isGroup: true, settings: on))
        XCTAssertNil(gain(107, value: 3, flags: .isCreator, isGroup: true, settings: on))
    }

    func testTheUnreadButtonShowsPastTheLine() {
        XCTAssertEqual(ChatUnreadButtonAlkuGram.firstUnread(3 ..< 9, isLine: { $0 == 6 }, message: { $0 * 10 }), 50)
        XCTAssertNil(ChatUnreadButtonAlkuGram.firstUnread(0 ..< 9, isLine: { $0 == 0 }, message: { $0 }))
        XCTAssertNil(ChatUnreadButtonAlkuGram.firstUnread(0 ..< 5, isLine: { $0 == 6 }, message: { $0 }))
        func index(_ value: Int32) -> EngineMessage.Index { .init(id: id(value), timestamp: value) }
        func shows(_ setting: Int = 0, mode: ChatMode = .history, peer: EnginePeer.Id? = nil, unread: Int32? = 10, oldest: Int32? = 11) -> Bool {
            ChatUnreadButtonAlkuGram.shows(settings { $0.unreadButtonMode = setting }, mode: mode, peer: peer ?? user, unread: unread.map(index), oldest: oldest.map(index))
        }
        XCTAssertTrue(shows())
        XCTAssertFalse(shows(oldest: 10))
        XCTAssertFalse(shows(oldest: nil))
        XCTAssertFalse(shows(unread: nil))
        XCTAssertFalse(shows(mode: .pinned))
        XCTAssertEqual([shows(1), shows(2), shows(3)], [true, false, false])
        XCTAssertEqual([shows(1, peer: channelId), shows(2, peer: channelId), shows(3, peer: channelId)], [false, true, false])
    }

    func testVoicesOpenAsTextOnce() {
        let voice = makeChatTestMediaFile(fileId: .init(namespace: Namespaces.Media.CloudFile, id: 1), resource: LocalFileReferenceMediaResource(localFilePath: "/unused/voice", randomId: 1),
                                          mimeType: "audio/ogg", size: 10, attributes: [.Audio(isVoice: true, duration: 5, title: nil, performer: nil, waveform: nil)])
        let text = AudioTranscriptionMessageAttribute(id: 1, text: "hello", isPending: false, didRate: false, error: nil)
        func step(_ message: EngineRawMessage, isSeen: Bool = false, isKnown: Bool = false, canTranscribe: Bool = true) -> ChatVoicesAlkuGram.Step {
            ChatVoicesAlkuGram.step(message, isSeen: isSeen, isKnown: isKnown, canTranscribe: canTranscribe)
        }
        XCTAssertEqual(step(message(1, text: "", media: [voice])), .transcribe)
        XCTAssertEqual(step(message(1, text: "", media: [voice]), canTranscribe: false), .stay)
        XCTAssertEqual(step(message(1, text: "", attributes: [text], media: [voice]), canTranscribe: false), .reveal)
        XCTAssertEqual(step(message(1, text: "", media: [voice]), isSeen: true), .stay)
        XCTAssertEqual(step(message(1, text: "", media: [voice]), isKnown: true), .stay)
        XCTAssertEqual(step(message(1, flags: [], text: "", media: [voice])), .stay)
        XCTAssertEqual(step(message(1)), .stay)
        XCTAssertEqual(step(message(1, media: [voice])), .stay, "a caption stands in for the text")
    }

    func testAButtonOffersWhatCanBeCopied() {
        let markup = ReplyMarkupMessageAttribute(rows: [ReplyMarkupRow(buttons: [
            ReplyMarkupButton(title: "Open", titleWhenForwarded: nil, action: .url("https://example.com"), style: nil),
            ReplyMarkupButton(title: "Vote", titleWhenForwarded: nil, action: .callback(requiresPassword: false, data: EngineMemoryBuffer(data: Data([0xff, 0x01]))), style: nil),
        ])], flags: [.inline], placeholder: nil)
        let messages = [message(1, attributes: [markup])]
        func values(_ anchor: String) -> [String] { ChatClicksAlkuGram.buttonCopies(anchor: anchor, messages: messages).map(\.value) }
        XCTAssertEqual(values("markup:0:0"), ["Open", "https://example.com"])
        XCTAssertEqual(values("markup:0:1"), ["Vote", "ff01"])
        XCTAssertEqual(values("markup:0:2"), [])
        XCTAssertEqual(values("markup:1:0"), [])
        XCTAssertEqual(values("time"), [])
        XCTAssertEqual(ChatClicksAlkuGram.buttonMenu(anchor: "markup:0:0", messages: messages, settings: settings { $0.buttonContextMenu = true }).count, 2)
        XCTAssertTrue(ChatClicksAlkuGram.buttonMenu(anchor: "markup:0:0", messages: messages, settings: settings { $0.buttonContextMenu = false }).isEmpty)
    }

    func testAvatarsCountPrivateChatsInGroupsOnly() {
        let on = settings { $0.unreadCountOnAvatars = true }, other = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(12))
        XCTAssertEqual(ChatAvatarUnreadAlkuGram.authors([user, user, me, channelId, other], chat: channelId, account: me, settings: on), [user, other])
        XCTAssertEqual(ChatAvatarUnreadAlkuGram.authors([user], chat: user, account: me, settings: on), [])
        XCTAssertEqual(ChatAvatarUnreadAlkuGram.authors([user], chat: channelId, account: me, settings: settings { $0.unreadCountOnAvatars = false }), [])
        XCTAssertEqual(ChatAvatarUnreadAlkuGram.record([user: 3, other: 9, me: 0], isVisible: { $0 != other }), [String(user.toInt64()): .int(3)])
    }

    func testBlockingRunsOverEveryPageOneByOne() {
        typealias Member = ChatMassBlockAlkuGram.Member
        var offsets: [Int32] = [], members: [Member] = []
        _ = ChatMassBlockAlkuGram.allPages { offset in
            offsets.append(offset)
            return .single((0 ..< (offset < 400 ? 200 : 3)).map { Member(id: Int64(offset) + Int64($0), isAdmin: false, isBot: false) })
        }.start(next: { members = $0 })
        XCTAssertEqual(offsets, [0, 200, 400])
        XCTAssertEqual(members.map(\.id), Array(0 ..< 403))

        var blocked: [EnginePeer.Id] = []
        let done = expectation(description: "blocked")
        _ = ChatMassBlockAlkuGram.oneByOne([user, me], pause: 0.01) { id in
            Signal { subscriber in
                blocked.append(id)
                subscriber.putCompletion()
                return EmptyDisposable
            }
        }.start(completed: { done.fulfill() })
        wait(for: [done], timeout: 5)
        XCTAssertEqual(blocked, [user, me])

        func canBlock(isGroup: Bool, flags: TelegramChannelFlags) -> Bool {
            ChatMassBlockAlkuGram.isAvailable(makeChatTestChannel(id: channelId, title: "Sample", info: isGroup ? .group(.init(flags: [])) : .broadcast(.init(flags: [])), flags: flags), cachedData: nil)
        }
        XCTAssertEqual([canBlock(isGroup: true, flags: .isCreator), canBlock(isGroup: false, flags: .isCreator), canBlock(isGroup: true, flags: []), canBlock(isGroup: false, flags: [])], [true, true, false, false])
        XCTAssertFalse(ChatMassBlockAlkuGram.isAvailable(makeChatTestUser(id: user, firstName: "Sample"), cachedData: nil))
    }

    func testAChatsRulesAreOfferedAndSwitched() {
        let suite = "alkugram.rules.\(UUID().uuidString)", rules = AlkuGramChatRules(defaults: UserDefaults(suiteName: suite)!)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        var record: [String: Value] = [:], actions: [String: () -> Void] = [:], reads: [Bool] = []
        ChatRulesAlkuGram.add(TestAccountContext(), peerId: user, rules: rules, to: &record, &actions)
        XCTAssertEqual(Set(actions.keys), ["rule.locked", "rule.noRead", "rule.noTyping"])
        let watching = ChatRulesAlkuGram.has(.noRead, user, rules: rules).start(next: { reads.append($0) })
        actions["rule.noRead"]?()
        actions["rule.noTyping"]?()
        watching.dispose()
        XCTAssertEqual(reads, [false, true])
        XCTAssertTrue(rules.has(.noRead, user.toInt64()) && rules.has(.noTyping, user.toInt64()) && !rules.has(.locked, user.toInt64()))
    }
}

extension ChatHistoryMediaModeTests {
    func testAHiddenChatOffersNoRepeatsThatWouldGoOutInTheClear() throws {
        UITestBootstrap.install()
        let user = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(11))
        let interaction = ChatInteraction(chatLocation: .peer(user), context: try sharedCardAccount())
        interaction.update { $0.updatedInterfaceState { $0.withUpdatedInputState(ChatTextInputState(inputText: "hello")) } }
        let earlier = AlkuGramChatHooks.hidden
        defer { AlkuGramChatHooks.hidden = earlier }
        AlkuGramChatHooks.hidden = nil
        XCTAssertTrue(ChatSendingAlkuGram.repeats(interaction))
        AlkuGramChatHooks.hidden = .init(wants: { $0.peerId == user }, run: { _, done in done(.keep) })
        XCTAssertFalse(ChatSendingAlkuGram.repeats(interaction))
        var sent = 0
        ChatSendingAlkuGram.send(interaction, times: 2, intervalMs: 0) { _, _, _ in sent += 1 }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(sent, 0)
        XCTAssertEqual(interaction.presentation.effectiveInput.inputText, "hello")
    }
}
