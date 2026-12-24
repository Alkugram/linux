@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCompiler
import LoomCore
import LoomUI
@testable import TDClient
import XCTest

/// What chats, contacts, profiles and the calls list ask TDLib, against the demo's scripted answers; every request is
/// checked against TDLib's own schema.
@MainActor
final class PeersTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var avatars: Avatars!
    var demo: DemoProfiles!
    var palette: Palette!

    override func setUp() async throws {
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("peers-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        demo = DemoProfiles(account: account, server: server)
        palette = try XCTUnwrap(Palette.builtIn("day"))
        avatars = Avatars(account: account, palette: palette, scale: 1)
    }

    override func tearDown() async throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for sent in server.requests { XCTAssertEqual(schema.problems(sent), [], sent.type) }
    }

    func last(_ type: String) throws -> TDObject { try XCTUnwrap(server.requests(type).last, type) }

    func wait(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    func testCreatingGroupsAndChannels() async throws {
        server.on("createNewBasicGroupChat", TDObject("createdBasicGroupChat", ["chat_id": -5, "failed_to_add_members": [
            "@type": "failedToAddMembers", "failed_to_add_members": [["@type": "failedToAddMember", "user_id": 2002]],
        ] as [String: Any]]))
        let group = try await account.createGroup(title: "Trip", members: [2001, 2002], autoDelete: 86_400, photo: "/tmp/a.jpg")
        XCTAssertEqual(group.chat, -5)
        XCTAssertEqual(group.refused, [2002])
        XCTAssertEqual(try last("setChatPhoto").int("chat_id"), -5)
        // Nobody picked: a supergroup.
        server.on("createNewSupergroupChat", TDObject("chat", ["id": -7]))
        _ = try await account.createGroup(title: "Alone", members: [], autoDelete: 0)
        XCTAssertFalse(try last("createNewSupergroupChat").bool("is_channel"))
        _ = try await account.createChannel(title: "News", about: "All of it")
        XCTAssertTrue(try last("createNewSupergroupChat").bool("is_channel"))
        XCTAssertEqual(try last("createNewSupergroupChat").string("description"), "All of it")
        server.fail("createNewSupergroupChat", "CHANNELS_TOO_MUCH")
        do { _ = try await account.createChannel(title: "x", about: ""); XCTFail("no error") } catch {}
    }

    func testPublicLinkNames() async {
        XCTAssertEqual(Account.usernameProblem("_name"), "underscoreStart")
        XCTAssertEqual(Account.usernameProblem("name_"), "underscoreEnd")
        XCTAssertEqual(Account.usernameProblem("1name"), "digitStart")
        XCTAssertEqual(Account.usernameProblem("имяимя"), "invalid")
        XCTAssertEqual(Account.usernameProblem("name"), "tooShort")
        XCTAssertNil(Account.usernameProblem("name_5"))
        for (answer, state) in ["Ok": "available", "UsernameOccupied": "taken", "PublicChatsTooMany": "tooMany"] {
            server.on("checkChatUsername", TDObject("checkChatUsernameResult" + answer))
            let result = await account.checkUsername("some_name")
            XCTAssertEqual(result, state)
        }
    }

    func testJoiningBlockingAndContacts() async throws {
        for (answer, expected) in [("Success", Account.JoinResult.joined), ("RequestSent", .requested), ("Declined", .declined)] {
            server.on("joinChat", TDObject("chatJoinResult" + answer))
            let result = try await account.join(4101)
            XCTAssertEqual(result, expected)
        }
        server.on("joinChat", TDObject("chatJoinResultGuardBotApprovalRequired", ["bot_user_id": 2004, "query_id": "77"]))
        let guarded = try await account.join(4101)
        XCTAssertEqual(guarded, .guarded(bot: 2004, query: 77))
        try await account.setBlocked(2005, true)
        XCTAssertEqual(try last("setMessageSenderBlockList").object("block_list")?.type, "blockListMain")
        try await account.setBlocked(4001, false)
        XCTAssertNil(try last("setMessageSenderBlockList").object("block_list"))
        try await account.addContact(2005, firstName: "Igor", lastName: "", sharePhone: false)
        XCTAssertNil(try last("addContact").object("contact")?.object("note"), "an edit without a note must not clear it")
        let nobody = try await account.importContact(phone: "+15550100", firstName: "A", lastName: "")
        XCTAssertNil(nobody)
        try await account.setNote(2001, "")
        try await account.removeContacts([2001])
        try await account.sharePhone(2003)
        try await account.unarchive(2005)
        try await account.removeActionBar(2005)
        _ = try await account.report(2005)
        _ = try await account.addMembers([2001], to: 3001)
    }

    func testRemovingAChatLeavesItOrClearsItForMeOnly() async throws {
        try await account.removeChat(2005)
        XCTAssertFalse(try last("deleteChatHistory").bool("revoke"))
        XCTAssertEqual(server.requests("leaveChat").count, 0)
        server.reset()
        try await account.removeChat(4001)
        XCTAssertEqual(server.requests("leaveChat").count, 1)
        XCTAssertEqual(server.requests("deleteChatHistory").count, 0)
    }

    func testStrangersBar() {
        func ids(_ type: String, _ fields: [String: Any] = [:]) -> [String]? { ChatActionBar(TDObject(type, fields), peerName: "Igor", strings: .shared)?.buttons.map(\.id) }
        XCTAssertEqual(ids("chatActionBarReportAddBlock"), ["add", "block"])
        XCTAssertEqual(ids("chatActionBarReportAddBlock", ["can_unarchive": true]), ["block", "unarchive"])
        XCTAssertEqual(ids("chatActionBarReportSpam"), ["report"])
        XCTAssertEqual(ids("chatActionBarSharePhoneNumber"), ["share"])
        XCTAssertNil(ids("chatActionBarInviteMembers"))
        let asked = ChatActionBar(TDObject("chatActionBarJoinRequest", ["title": "Night Builds", "is_channel": false, "request_date": 1]), peerName: "Igor", strings: .shared)
        XCTAssertEqual(asked?.buttons.map(\.id), ["requested"])
        XCTAssertTrue(asked?.buttons.first?.title.contains("Night Builds") == true && asked?.buttons.first?.title.contains("*") == false)
        XCTAssertNil(ChatActionBar(nil, peerName: "", strings: .shared))
        account.store.apply(TDObject("updateChatActionBar", ["chat_id": 2005, "action_bar": ["@type": "chatActionBarReportSpam"]]))
        XCTAssertEqual(account.store.chats[2005]?.raw.object("action_bar")?.type, "chatActionBarReportSpam")
        account.store.apply(TDObject("updateChatActionBar", ["chat_id": 2005]))
        XCTAssertNil(account.store.chats[2005]?.raw.object("action_bar"))
    }

    func testCallsComeInPagesAndMissedOnesSeparately() async throws {
        let pages = TabPagesLibrary(account: account, avatars: avatars, strings: .shared)
        pages.loadsFromServer = false
        pages.loadCalls()
        await wait("first page") { pages.shownCalls.ready && !pages.shownCalls.loading }
        XCTAssertEqual(pages.shownCalls.messages.count, 50)
        pages.callsScrolled(bottom: 300)
        XCTAssertEqual(server.requests("searchCallMessages").count, 1)
        let end = pages.callsHeight
        pages.callsScrolled(bottom: end)
        pages.callsScrolled(bottom: end) // not twice while it loads
        await wait("second page") { pages.shownCalls.messages.count == 100 }
        XCTAssertEqual(server.requests("searchCallMessages").map { $0.string("offset") ?? "" }, ["", "50"])

        pages.missedCallsOnly = true
        await wait("missed") { pages.shownCalls.ready }
        XCTAssertTrue(pages.shownCalls.messages.allSatisfy(CallPages.isMissed))
        XCTAssertTrue(try last("searchCallMessages").bool("only_missed"))

        // A finished call joins both lists only when it was missed; a deleted one leaves both.
        func call(_ id: Int, _ reason: String) -> TDObject {
            TDObject("updateNewMessage", ["message": ["@type": "message", "id": id, "chat_id": 2001, "date": 5, "content": ["@type": "messageCall", "discard_reason": ["@type": reason]] as [String: Any]] as [String: Any]])
        }
        let missed = pages.shownCalls.messages.count
        pages.handleCallUpdate(call(1, "callDiscardReasonHungUp"))
        XCTAssertEqual(pages.shownCalls.messages.count, missed)
        pages.handleCallUpdate(call(2, "callDiscardReasonMissed"))
        XCTAssertEqual(pages.shownCalls.messages.first?.int("id"), 2)
        pages.handleCallUpdate(TDObject("updateDeleteMessages", ["chat_id": 2001, "message_ids": [2], "is_permanent": true]))
        XCTAssertEqual(pages.shownCalls.messages.count, missed)
        pages.missedCallsOnly = false
        XCTAssertEqual(pages.shownCalls.messages.first?.int("id"), 1)
    }

    func testAllCallsAreDeletedOnlyAfterAsking() async throws {
        let pages = TabPagesLibrary(account: account, avatars: avatars, strings: .shared)
        pages.loadsFromServer = false
        server.on("deleteAllCallMessages") { _ in TDObject("ok") }
        pages.loadCalls()
        await wait("first page") { pages.shownCalls.ready && !pages.shownCalls.loading }
        let libraries = Screens.declarations(["chatList", "contactsList", "navigate", "recentCalls", "settingsRoot", "settingsSearch", "tonFunding", "ui"])
        pages.install(into: libraries)
        var asked: ((Bool) -> Void)?
        pages.onDeleteAllCalls = { _, _, _, _, _, done in asked = done }
        let view = LoomView(document: try Screens.compile("calls.recent", libraries: libraries), frame: CGRect(x: 0, y: 0, width: 350, height: 700), trust: .app)
        view.install(libraries: libraries)
        _ = view.handle("deleteGroup", [.record(["all": .bool(true)])])
        await wait("the question") { asked != nil }
        XCTAssertEqual(server.requests("deleteAllCallMessages").count, 0)
        asked?(false)
        await wait("no calls") { pages.shownCalls.messages.isEmpty }
        XCTAssertFalse(try last("deleteAllCallMessages").bool("revoke"))
        XCTAssertNil(pages.shownCalls.next)
        server.fail("deleteAllCallMessages", "FLOOD_WAIT_3")
        var error = ""
        pages.onCallsError = { error = $0 }
        asked?(true)
        await wait("the error") { error == "FLOOD_WAIT_3" }
    }

    func testAFailedCallsPageCanBeAskedAgain() async {
        let pages = TabPagesLibrary(account: account, avatars: avatars, strings: .shared)
        pages.loadsFromServer = false
        server.fail("searchCallMessages", "FLOOD_WAIT_3")
        pages.loadCalls()
        await wait("answer") { !pages.shownCalls.loading }
        XCTAssertFalse(pages.shownCalls.ready)
        XCTAssertEqual(server.requests("searchCallMessages").count, 1, "no retries by itself")
        pages.loadCalls()
        await wait("again") { server.requests("searchCallMessages").count == 2 }
    }

    /// The photo, the bar's backdrop and the shared media are in no view until a profile opens; a theme change must reach them.
    func testTheProfilesEmbeddedViewsAreFoundBeforeItOpens() throws {
        let palette = self.palette!
        let profile = ProfileLibrary(account: account, avatars: avatars, strings: .shared,
                                     history: ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: .shared), palette: { palette })
        let document = try LoomCompiler.compile("Rectangle()", trust: .app)
        let column = ProfileColumnView(library: profile) { _ in LoomView(document: document, frame: .zero, trust: .app) }
        let inWindow = Set(LiveRestyle.loomViews(in: column).map(ObjectIdentifier.init))
        let embedded = Set(column.embeddedViews.map(ObjectIdentifier.init))
        XCTAssertTrue(embedded.contains(ObjectIdentifier(column.strip)))
        XCTAssertTrue(embedded.contains(ObjectIdentifier(column.photoView)))
        XCTAssertFalse(inWindow.contains(ObjectIdentifier(column.strip)))
    }

    func testProfileReadsSharedMediaPastTheFirstPage() async throws {
        let palette = self.palette!
        let profile = ProfileLibrary(account: account, avatars: avatars, strings: .shared,
                                     history: ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: .shared), palette: { palette })
        profile.show(3001, fromChat: false)
        await wait("opened") { !profile.isLoading && profile.fullInfo != nil }
        profile.select(tab: "media")
        profile.loadMore()
        await wait("page") { profile.items["media"]?.loaded == true && profile.items["media"]?.loading == false }
        let first = try XCTUnwrap(profile.items["media"])
        XCTAssertFalse(first.done)
        profile.loadMore()
        await wait("next page") { (profile.items["media"]?.list.count ?? 0) > first.list.count }
        XCTAssertEqual(try last("searchChatMessages").int("from_message_id"), first.next)
        let ids = profile.items["media"]!.list.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        profile.removeMessages([ids[0]])
        XCTAssertFalse(profile.items["media"]!.list.contains { $0.id == ids[0] })
    }

    /// Requests from task groups (sticker sets load eight at a time) are recorded one by one, on the main thread.
    func testRequestsFromOtherThreads() async {
        server.on("getStickerSet") { request in
            XCTAssertTrue(Thread.isMainThread)
            return TDObject("stickerSet", ["id": request.int("set_id") ?? 0])
        }
        let client = account.client
        for deliver in [client.deliver, { $0() }] {
            client.deliver = deliver
            server.reset()
            let sets = await StickerSets.sets(Array(1...200), client)
            XCTAssertEqual(sets.compactMap { $0.int("id") }, Array(1...200))
            XCTAssertEqual(server.requests.count, 200)
        }
    }

    func testConditionalScriptFallsBack() {
        let server = FakeTDServer()
        server.on("a") { _ in TDObject("first") }
        server.on("a", when: { $0.int("x") == 1 }) { _ in TDObject("second") }
        XCTAssertEqual(server.receive(TDObject("a", ["x": 1])).type, "second")
        XCTAssertEqual(server.receive(TDObject("a")).type, "first")
    }
}
