@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// What would tell other people something: read receipts, listened marks, typing, drafts, being in a chat. Every test
/// records the requests of a fake TDLib client (`TDClient.recorder`); nothing reaches a server.
final class PresenceTests: XCTestCase {
    final class Fake {
        let account: Account
        let pane: ChatPaneLibrary
        let strings = Strings(language: "en")
        var sent: [TDObject] = []
        var types: [String] { sent.map(\.type) }

        /// `shot` and `demo` as the command line sets them.
        init(shot: Bool = false, demo: Bool = false) {
            let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("presence-\(UUID().uuidString)")
            account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC))
            pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), strings: strings)
            account.setRunMode(shot: shot, demo: demo)
            pane.marksChatsOpen = account.client.tellsOthers
            account.client.recorder = { [weak self] in self?.sent.append($0); return TDObject("ok") }
            account.store.apply(TDObject("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": "1"]]))
            chat(1, ["@type": "chatTypePrivate", "user_id": 1])
            chat(10, ["@type": "chatTypePrivate", "user_id": 10])
            chat(20, ["@type": "chatTypePrivate", "user_id": 20])
            chat(-100, ["@type": "chatTypeSupergroup", "supergroup_id": 100, "is_channel": false])
            chat(-200, ["@type": "chatTypeSupergroup", "supergroup_id": 200, "is_channel": true])
        }

        func chat(_ id: Int64, _ type: [String: Any], _ more: [String: Any] = [:]) {
            account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": "c\(id)", "type": type].merging(more) { $1 }]))
        }

        func take(_ type: String) -> [TDObject] {
            defer { sent.removeAll() }
            return sent.filter { $0.type == type }
        }
    }

    // MARK: - The switch

    func testEverySwitchedRequestIsRefusedInShotsAndDemo() {
        for (shot, demo) in [(true, false), (false, true), (true, true)] {
            let fake = Fake(shot: shot, demo: demo)
            var refused = 0
            let done = expectation(description: "refused")
            done.expectedFulfillmentCount = TDClient.telling.count
            for type in TDClient.telling {
                fake.account.client.send(TDObject(type, ["chat_id": 10]))
                fake.account.client.send(TDObject(type, ["chat_id": 10])) { if $0.type == "error" { refused += 1 }; done.fulfill() }
            }
            wait(for: [done], timeout: 5)
            XCTAssertEqual(refused, TDClient.telling.count)
            XCTAssertEqual(fake.types, [], "nothing that tells others leaves a shot or demo run")
            fake.account.client.send(TDObject("getChat", ["chat_id": 10]))
            XCTAssertEqual(fake.types, ["getChat"], "reads still go")
        }
        for type in ["viewMessages", "openMessageContent", "sendChatAction", "setChatDraftMessage", "openChat"] {
            XCTAssertTrue(TDClient.telling.contains(type), type)
        }
    }

    /// The app's own controllers together, wired as main.swift does: open a chat, read it, play a voice message, type
    /// and leave a draft. The same steps tell everything in a normal run and nothing in a shot or the demo.
    func testTheWholeAppTellsNothingInShotsAndDemo() {
        let told: Set<String> = ["viewMessages", "openMessageContent", "sendChatAction", "setChatDraftMessage", "openChat"]
        for (shot, demo) in [(false, false), (true, false), (false, true)] {
            let fake = Fake(shot: shot, demo: demo), account = fake.account, pane = fake.pane
            account.history.insert([TDObject("message", [
                "id": 5, "chat_id": 10, "is_outgoing": false, "sender_id": ["@type": "messageSenderUser", "user_id": 10],
                "content": ["@type": "messageVoiceNote", "is_listened": false, "voice_note": ["@type": "voiceNote", "duration": 1]],
            ])])
            var text = ""
            let drafts = ChatDrafts(account: account, pane: pane), typing = ActivitySender(account: account)
            drafts.readText = { text }
            drafts.writeText = { text = $0 }
            pane.onWillSwitch = { typing.stop(); drafts.willLeave() }
            pane.onSwitch = { drafts.didOpen($0) }
            let settings = LocalSettings(url: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("whole-\(UUID().uuidString).json"))
            let reading = ReadingController(account: account, rules: ChatRules(settings))
            reading.isWatching = { true }
            reading.viewport = { (10, nil, HistoryViewport(rows: [.init(key: 1, message: 5, height: 100)], offset: 0, height: 500, top: 0, bottom: 0)) }
            pane.show(10)
            reading.update()
            reading.played(chatId: 10, messageId: 5)
            text = "hello"
            typing.typed(text, in: 10)
            drafts.textChanged()
            pane.show(20)
            XCTAssertEqual(told.intersection(fake.types), shot || demo ? [] : told, "shot \(shot) demo \(demo)")
            XCTAssertTrue(!(shot || demo) || TDClient.telling.isDisjoint(with: fake.types))
        }
    }

    func testAClientTellsNothingUntilTheAppAllowsIt() {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("presence-\(UUID().uuidString)")
        let account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC))
        XCTAssertFalse(account.client.tellsOthers)
        account.setRunMode(shot: false, demo: false)
        XCTAssertTrue(account.client.tellsOthers)
    }

    func testOpeningAChat() {
        let live = Fake()
        live.pane.show(10)
        XCTAssertEqual(live.take("openChat").map { $0.int("chat_id") }, [10])
        live.pane.show(20)
        XCTAssertEqual(live.types.prefix(2), ["closeChat", "openChat"])
        let shot = Fake(shot: true)
        shot.pane.show(10)
        shot.pane.show(20)
        XCTAssertTrue(Set(shot.types).isDisjoint(with: TDClient.telling))
    }
}
