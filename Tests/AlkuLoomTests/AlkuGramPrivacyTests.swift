@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Which requests AlkuGram's privacy settings let through and which not, as a stand-in TDLib server gets them.
final class AlkuGramPrivacyTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var settings: LocalSettings!
    var before: LocalSettings!
    let me: Int64 = 1

    override func setUp() {
        server = FakeTDServer()
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("privacy-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        account.client.deliver = { $0() }
        account.setRunMode(shot: false, demo: false)
        settings = LocalSettings(url: folder.appendingPathComponent("settings.json"))
        before = LocalSettings.shared
        LocalSettings.shared = settings
        account.store.apply(TDObject("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": "1"]]))
        for id: Int64 in [1, 10, 20] { account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": "c", "type": ["@type": "chatTypePrivate", "user_id": id] as [String: Any]] as [String: Any]])) }
        account.client.holdsBack = { [unowned self] in PrivacyGate.holdsBack($0, rules: ChatRules(self.settings), myId: self.me) }
    }
    override func tearDown() { LocalSettings.shared = before }

    private func send(_ type: String, _ fields: [String: Any]) -> Bool {
        let count = server.requests.count
        account.client.send(TDObject(type, fields))
        return server.requests.count > count
    }
    private func view(_ chat: Int64, force: Bool = false) -> Bool { send("viewMessages", ["chat_id": chat, "message_ids": [5], "force_read": force]) }
    private func listen(_ chat: Int64) -> Bool { send("openMessageContent", ["chat_id": chat, "message_id": 5]) }
    private func type(_ chat: Int64) -> Bool { send("sendChatAction", ["chat_id": chat, "action": ["@type": "chatActionTyping"] as [String: Any]]) }
    private func story(_ chat: Int64) -> Bool { send("openStory", ["story_poster_chat_id": chat, "story_id": 3]) }

    func testWithoutAnySwitchEverythingIsSent() {
        XCTAssertTrue(view(10)); XCTAssertTrue(listen(10)); XCTAssertTrue(type(10)); XCTAssertTrue(story(10))
    }

    func testSpyMode() {
        settings.set("alkugram.spyMode", true)
        XCTAssertFalse(view(10), "no read receipt")
        XCTAssertFalse(listen(10), "no listened mark")
        XCTAssertFalse(story(10), "the story's author learns nothing")
        XCTAssertFalse(send("closeStory", ["story_poster_chat_id": 10, "story_id": 3]))
        XCTAssertTrue(view(10, force: true), "Mark as Read in a menu is the user's wish")
        XCTAssertTrue(story(1), "one's own story")
        XCTAssertTrue(type(10), "Spy Mode is about reading")
        XCTAssertTrue(send("getChatHistory", ["chat_id": 10]))
        settings.set("alkugram.spyMode", false)
        XCTAssertTrue(view(10))
    }

    func testNewsTellsNothingInSpyMode() {
        let position: [String: Any] = ["@type": "newsfeedPosition", "date": 1, "chat_id": 10, "message_id": 5]
        func read() -> Bool { send("readNewsfeed", ["chat_folder_id": 0, "position": position]) }
        func event() -> Bool { send("sendNewsfeedEvent", ["chat_id": 10, "message_id": 5, "action": ["@type": "newsfeedActionShareMessage"], "duration_ms": 0]) }
        XCTAssertTrue(read()); XCTAssertTrue(event())
        settings.set("alkugram.spyMode", true)
        XCTAssertFalse(read()); XCTAssertFalse(event())
        XCTAssertFalse(send("viewMessages", ["chat_id": 10, "message_ids": [5], "force_read": false, "source": ["@type": "messageSourceNewsfeed"]]))
        XCTAssertTrue(send("getNewsfeed", ["chat_folder_id": 0, "limit": 1]), "looking is not reporting")
        settings.set("alkugram.spyMode", false)
        account.client.tellsOthers = false
        XCTAssertFalse(read()); XCTAssertFalse(event())
    }

    func testARefusedRequestSaysSo() {
        settings.set("alkugram.spyMode", true)
        var answer: TDObject?
        account.client.send(TDObject("viewMessages", ["chat_id": 10, "message_ids": [5]])) { answer = $0 }
        XCTAssertEqual(answer?.type, "error")
    }

    func testChatRules() {
        let rules = ChatRules(settings)
        rules.toggle("rule.noRead", 10)
        XCTAssertFalse(view(10)); XCTAssertFalse(listen(10)); XCTAssertTrue(view(20), "another chat"); XCTAssertTrue(type(10))
        rules.toggle("rule.noTyping", 10)
        XCTAssertFalse(type(10)); XCTAssertTrue(type(20))
        rules.toggle("rule.noRead", 10)
        XCTAssertTrue(view(10)); XCTAssertFalse(type(10))
    }

    func testReadingWithSpyModeTurnedOffAgain() {
        account.history.insert((1...3).map { TDObject("message", ["id": $0, "chat_id": 10, "sender_id": ["@type": "messageSenderUser", "user_id": 10], "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "m"]]]) })
        let reading = ReadingController(account: account, rules: ChatRules(settings))
        reading.isWatching = { true }
        reading.viewport = { (10, nil, HistoryViewport(rows: (1...3).map { .init(key: $0, message: Int64($0), height: 100) }, offset: 0, height: 300, top: 0, bottom: 0)) }
        settings.set("alkugram.spyMode", true)
        reading.update()
        XCTAssertEqual(server.requests("viewMessages").count, 0)
        settings.set("alkugram.spyMode", false)
        reading.update()
        XCTAssertEqual(server.requests("viewMessages").first?["message_ids"] as? [Int], [1, 2, 3], "what is on screen is read then")
    }

    // MARK: Online

    private var online: [Bool] { server.requests("setOption").filter { $0.string("name") == "online" }.map { $0.object("value")?.bool("value") == true } }
    private func ready() { account.client.onUpdate?(TDObject("updateAuthorizationState", ["authorization_state": ["@type": "authorizationStateReady"] as [String: Any]])) }

    func testOnlineFollowsTheWindow() {
        let status = OnlineStatus(account: account, settings: settings)
        status.inForeground = true
        XCTAssertEqual(online, [], "not signed in yet")
        ready(); status.update()
        XCTAssertEqual(online, [true])
        for request in server.requests("setOption") { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], []) }
        status.update()
        XCTAssertEqual(online, [true], "only changes")
        status.inForeground = false
        XCTAssertEqual(online, [true, false])
    }

    func testGhostMode() {
        settings.set("alkugram.ghostMode", true)
        settings.set("alkugram.alwaysOnline", true)
        ready()
        let status = OnlineStatus(account: account, settings: settings)
        status.inForeground = true
        status.update()
        XCTAssertEqual(online, [], "never online, whatever Always Online says")
        XCTAssertFalse(send("setOption", ["name": "online", "value": ["@type": "optionValueBoolean", "value": true] as [String: Any]]), "nor from elsewhere")
        XCTAssertFalse(type(10)); XCTAssertTrue(view(10), "Ghost Mode is not Spy Mode")
        settings.set("alkugram.ghostMode", false); status.update()
        XCTAssertEqual(online, [true])
        settings.set("alkugram.ghostMode", true); status.update()
        XCTAssertEqual(online, [true, false], "offline at once")
    }

    func testAlwaysOnline() {
        ready()
        let status = OnlineStatus(account: account, settings: settings)
        settings.set("alkugram.alwaysOnline", true); status.update()
        XCTAssertEqual(online, [true], "in the background too")
        status.inForeground = true; status.inForeground = false
        XCTAssertEqual(online, [true])
        settings.set("alkugram.alwaysOnline", false); status.update()
        XCTAssertEqual(online, [true, false])
    }

    func testShotsAreNeverOnline() {
        account.setRunMode(shot: true, demo: false)
        settings.set("alkugram.alwaysOnline", true)
        ready()
        OnlineStatus(account: account, settings: settings).update()
        XCTAssertFalse(send("setOption", ["name": "online", "value": ["@type": "optionValueBoolean", "value": true] as [String: Any]]))
        XCTAssertTrue(send("setOption", ["name": "language_pack_id", "value": ["@type": "optionValueString", "value": "ru"] as [String: Any]]))
        XCTAssertEqual(online, [])
    }

    // MARK: Stories

    private func viewer() -> StoryViewer {
        account.stories.apply(TDObject("updateChatActiveStories", ["active_stories": [
            "@type": "chatActiveStories", "chat_id": 10, "list": ["@type": "storyListMain"], "order": "5", "max_read_story_id": 0,
            "stories": [["@type": "storyInfo", "story_id": 3, "date": 100] as [String: Any]]] as [String: Any]]))
        account.stories.insert(TDObject("story", ["id": 3, "poster_chat_id": 10, "date": 100, "content": ["@type": "storyContentUnsupported"] as [String: Any]]))
        let avatars = Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1)
        return StoryViewer(account: account, avatars: avatars, strings: Strings(language: "en"), texts: HostTexts())
    }

    func testStoriesInSpyMode() {
        settings.set("alkugram.spyMode", true)
        let stories = viewer()
        stories.open(10)
        XCTAssertTrue(stories.isOpen)
        XCTAssertEqual(server.requests("openStory").count, 0)
        XCTAssertEqual(account.stories.active[10]?.maxRead, 3, "seen on this device")
        stories.close()
        XCTAssertEqual(server.requests("closeStory").count, 0)
        settings.set("alkugram.spyMode", false)
        stories.open(10)
        XCTAssertEqual(server.requests("openStory").count, 1)
        stories.close()
    }

    func testNothingOpensBeforeTheAnswer() {
        let stories = viewer()
        var go: (() -> Void)?
        stories.ask = { chat, open in XCTAssertEqual(chat, 10); go = open }
        stories.open(10)
        XCTAssertFalse(stories.isOpen)
        XCTAssertEqual(server.requests("openStory").count, 0)
        go?()
        XCTAssertTrue(stories.isOpen)
        XCTAssertEqual(server.requests("openStory").count, 1)
        stories.close()
    }

    func testHiddenAdsAreNotAskedFor() {
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": 50, "title": "c", "type": ["@type": "chatTypeSupergroup", "supergroup_id": 5, "is_channel": true] as [String: Any]] as [String: Any]]))
        let ads = SponsoredMessages(account: account, strings: Strings(language: "en"))
        ads.isHidden = { AlkuGramSwitch.hideAds.isOn }
        func ask() {
            ads.open(50)
            let done = expectation(description: "asked")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { done.fulfill() }
            wait(for: [done], timeout: 5)
        }
        ask()
        XCTAssertEqual(server.requests("getChatSponsoredMessages").count, 0)
        settings.set("alkugram.hideAds", false)
        ask()
        XCTAssertEqual(server.requests("getChatSponsoredMessages").count, 1)
    }

    // MARK: Locks, protected chats

    func testLocks() {
        let locks = ChatLocks(settings)
        var now = 100.0
        locks.clock = { now }
        XCTAssertTrue(locks.isOpen(chat: 10))
        ChatRules(settings).toggle("rule.locked", 10)
        XCTAssertFalse(locks.isOpen(chat: 10)); XCTAssertTrue(locks.isOpen(chat: 20))
        locks.opened(chat: 10); now += 9999
        XCTAssertTrue(locks.isOpen(chat: 10), "until AlkuGram goes to the background")
        locks.lockAll()
        XCTAssertFalse(locks.isOpen(chat: 10))
        settings.set("alkugram.chatLockInterval", 0)
        locks.opened(chat: 10)
        XCTAssertTrue(locks.isOpen(chat: 10)); now += 3
        XCTAssertFalse(locks.isOpen(chat: 10), "every time")
        settings.set("alkugram.chatLockInterval", 60)
        locks.opened(chat: 10); locks.lockAll(); now += 59
        XCTAssertTrue(locks.isOpen(chat: 10)); now += 1
        XCTAssertFalse(locks.isOpen(chat: 10))
        locks.setLocked(folder: 7, true)
        XCTAssertTrue(ChatLocks(settings).isLocked(folder: 7)); XCTAssertFalse(ChatLocks(settings).isOpen(folder: 7), "after a restart")
        XCTAssertTrue(locks.isOpen(folder: 7), "it was open when it was locked")
        locks.setLocked(folder: 7, false)
        XCTAssertFalse(locks.isLocked(folder: 7))
    }

    func testProtectedChats() {
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": 30, "title": "c", "has_protected_content": true, "type": ["@type": "chatTypeSupergroup", "supergroup_id": 3, "is_channel": true] as [String: Any]] as [String: Any]]))
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": 40, "title": "c", "type": ["@type": "chatTypeSecret", "secret_chat_id": 4, "user_id": 10] as [String: Any]] as [String: Any]]))
        XCTAssertFalse(account.keepsContent(30, settings: settings), "on by default, as on the Mac")
        XCTAssertTrue(account.keepsContent(40, settings: settings), "secret chats stay protected")
        settings.set("alkugram.ignoreCopyProtection", false)
        XCTAssertTrue(account.keepsContent(30, settings: settings))
        XCTAssertFalse(account.keepsContent(10, settings: settings))
    }
}
