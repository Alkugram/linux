@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// Reactions, the discussion group, group stickers, statistics, boosts and recent actions, on AdminTests' ground (every
/// request is checked against TDLib's schema when a test ends).
@MainActor
final class AdminMoreTests: AdminTestCase {
    // MARK: Reactions

    func testReactionsAreSavedOnlyByDone() async throws {
        demo.setRights(channel, ["changeInfo"])
        account.store.apply(TDObject("updateActiveEmojiReactions", ["emojis": ["👍", "❤", "🔥"]]))
        let page = await open(AdminReactionsPage(admin, channel))
        XCTAssertEqual(field(page, "data", "changed"), .bool(false))
        page.toggle("👎")
        page.toggle("👍")
        await wait("changed") { field(page, "data", "changed") == .bool(true) }
        XCTAssertTrue(server.requests("setChatAvailableReactions").isEmpty)
        page.view?.handle("done")
        await wait("sent") { !server.requests("setChatAvailableReactions").isEmpty }
        let sent = try XCTUnwrap(try last("setChatAvailableReactions").object("available_reactions"))
        XCTAssertEqual(sent.type, "chatAvailableReactionsSome")
        XCTAssertFalse(sent.objects("reactions").contains { $0.string("emoji") == "👍" })
        XCTAssertTrue(sent.objects("reactions").contains { $0.string("emoji") == "👎" })
        XCTAssertTrue(server.requests("toggleSupergroupHasPaidReactions").isEmpty, "unchanged")
    }

    func testReactionsWithoutTheRight() async throws {
        demo.setRights(channel, ["banUsers"])
        let page = await open(AdminReactionsPage(admin, channel))
        page.toggle("👎")
        await wait("changed") { field(page, "data", "changed") == .bool(true) }
        page.view?.handle("done")
        await pause()
        XCTAssertTrue(server.requests("setChatAvailableReactions").isEmpty)
        let edit = await open(AdminEditPage(admin, channel))
        XCTAssertFalse(rows(edit).contains("reactions"))
        XCTAssertFalse(rows(edit).contains("discussion"))
    }

    // MARK: The discussion group

    func testLinkingAGroupAsks() async throws {
        await admin.reload(channel)
        let page = AdminDiscussionPage(admin, channel)
        admin.push(page)
        await wait("the group is offered") { if case let .list(list)? = page.view?.runtime.value(of: "groups") { return list.count == 1 }; return false }
        page.view?.handle("open", [.string("\(group)")])
        await answer(false, nothingSent: ["setChatDiscussionGroup"])
        page.view?.handle("open", [.string("\(group)")])
        await answer(true, nothingSent: ["setChatDiscussionGroup"])
        await wait("linked") { !server.requests("setChatDiscussionGroup").isEmpty }
        let sent = try last("setChatDiscussionGroup")
        XCTAssertEqual(sent.int("chat_id"), channel)
        XCTAssertEqual(sent.int("discussion_chat_id"), group)
        await wait("the page knows it") { admin.full[channel]?.int("linked_chat_id") == group }
    }

    // MARK: Boosts

    func testBoostingIsAClickNotTheOpening() async throws {
        account.store.apply(TDObject("updateOption", ["name": "is_premium", "value": ["@type": "optionValueBoolean", "value": true]]))
        let page = AdminBoostsPage(admin, group)
        admin.push(page)
        await wait("loaded") { field(page, "data", "status") != nil && field(page, "data", "status") != .null }
        page.view?.handle("groupAction", [.string("boost")])
        await wait("the window opens") { modals.isOpen }
        await pause()
        XCTAssertTrue(server.requests("boostChat").isEmpty)
        XCTAssertEqual(modals.top?.document, "boosts.overview")
        page.view?.handle("groupAction", [.string("giveaway")])
        await pause()
        XCTAssertFalse(server.requests.contains { $0.type.contains("iveaway") }, "nothing paid is started")
    }

    // MARK: Statistics

    func testStatisticsNeedTheRightAndDraw() async throws {
        for (chat, make) in [(channel, { AdminChannelStatsPage(self.admin, self.channel) as AdminStatsPage }), (group, { AdminGroupStatsPage(self.admin, self.group) })] {
            demo.set(chat, full: ["can_get_statistics": false])
            await admin.reload(chat)
            let refused = make()
            admin.push(refused)
            await pause()
            XCTAssertTrue(server.requests("getChatStatistics").allSatisfy { $0.int("chat_id") != chat })
            let without = await open(AdminEditPage(admin, chat))
            XCTAssertFalse(rows(without).contains("stats"))
            demo.set(chat, full: ["can_get_statistics": true])
            await admin.reload(chat)
            let page = make()
            admin.push(page)
            await wait("loaded") { page.stats != nil && page.all.allSatisfy { page.graphs[$0.id]?.type != "statisticalGraphAsync" } }
            for graph in page.all where !page.isEmpty(graph) {
                guard case let .record(record) = page.record(graph) else { XCTFail(graph.id); continue }
                XCTAssertEqual(record["state"], .string("chart"), graph.id)
            }
        }
    }

    func testAPostsStatistics() async throws {
        server.on("getMessage", TDObject("message", ["id": 5 << 20 as Int64, "chat_id": channel, "date": 1, "interaction_info": ["@type": "messageInteractionInfo", "view_count": 900, "forward_count": 12] as [String: Any]]))
        let page = await open(AdminPostStatsPage(admin, channel, 5 << 20))
        XCTAssertEqual(field(page, "data", "views"), .int(900))
        XCTAssertEqual(field(page, "data", "charts")?.asList?.count, 2)
    }

    func testAChartsJSON() {
        let json = DemoAdmin.graph([("Views", "BLUE#3497ED", 100, 20), ("Shares", "RED#ff3b30", 5, 2)], type: "bar", points: 90, stacked: true)
        guard let fields = StatsCharts.fields(json, .bars) else { return XCTFail("not read") }
        XCTAssertEqual(fields["x"]?.asList?.count, 90)
        guard case let .list(series)? = fields["series"], case let .record(first)? = series.first else { return XCTFail("no series") }
        XCTAssertEqual(first["color"], .string("#3497ED"))
        for broken in ["", "{}", "{\"columns\":[[\"x\",1],[\"y0\"]],\"types\":{\"x\":\"x\",\"y0\":\"line\"}}", "[1]"] { XCTAssertNil(StatsCharts.fields(broken, .lines), broken) }
    }

    // MARK: Recent actions

    private func log(_ chat: Int64) -> ChatEventLog { ChatEventLog(account: account, strings: Strings.shared, chat: chat) }

    func testRecentActionsAreForAdministratorsOnly() async throws {
        var opened: [Int64] = []
        admin.onLog = { opened.append($0) }
        demo.setStatus(group, ["@type": "chatMemberStatusMember"])
        admin.openLog(group)
        XCTAssertEqual(opened, [])
        demo.setRights(group, ["pinMessages"])
        admin.openLog(group)
        XCTAssertEqual(opened, [group])
    }

    func testRecentActionsRowsAndDeletedRun() async throws {
        let log = log(group)
        await log.show()
        XCTAssertFalse(log.messages.isEmpty)
        XCTAssertEqual(Set(log.messages.map(\.id)).count, log.messages.count, "every row has an id of its own")
        XCTAssertTrue(log.messages.allSatisfy { $0.id < 1 << 20 }, "never a real message's id")
        XCTAssertEqual(log.messages.map(\.date), log.messages.map(\.date).sorted())
        let texts = log.messages.map { message in (log.words[message.id] ?? []).map(\.text).joined() }
        XCTAssertFalse(texts.contains { $0.contains("EventLog") || $0.contains("%") }, "a missing string: \(texts)")
        // Three deletions in a row by one administrator are one row until they are shown.
        let run = try XCTUnwrap(log.words.values.flatMap { $0 }.compactMap(\.link).first { $0.hasPrefix("log:") })
        let count = log.messages.count
        log.toggle(try XCTUnwrap(Int64(run.dropFirst(4))))
        XCTAssertEqual(log.messages.count, count + 3)
        log.toggle(try XCTUnwrap(Int64(run.dropFirst(4))))
        XCTAssertEqual(log.messages.count, count)
        await log.loadOlder()
        await log.loadOlder()
        let asked = server.requests("getChatEventLog").count
        await log.loadOlder()
        XCTAssertEqual(server.requests("getChatEventLog").count, asked, "the end is the end")
    }

    func testRecentActionsFilters() async throws {
        let log = log(group)
        var filter = ChatEventLog.Filter()
        filter.events = ["pinnedMessages", "newMembers"]
        filter.admins = [1000, 2002, 2003]
        filter.excluded = [1000]
        await log.show(filter: filter)
        let sent = try last("getChatEventLog")
        XCTAssertEqual(sent.ids("user_ids"), [2002, 2003])
        XCTAssertEqual(Set((sent.object("filters")?.fields ?? [:]).filter { ($0.value as? Bool) == true }.keys), ["message_pins", "member_joins", "member_invites"])
        await log.show(filter: ChatEventLog.Filter(), query: "nothing like it")
        XCTAssertEqual(try last("getChatEventLog").string("query"), "nothing like it")
        XCTAssertEqual(log.messages.count, 1, "says that there is nothing")
        // Nobody and nothing chosen: no request at all.
        let asked = server.requests("getChatEventLog").count
        filter.events = []
        await log.show(filter: filter)
        filter.events = ChatEventLog.Filter.all
        filter.excluded = filter.admins
        await log.show(filter: filter)
        XCTAssertEqual(server.requests("getChatEventLog").count, asked)
    }

    /// Every kind of event TDLib has is told in words, or is one the Mac does not tell about.
    func testEveryKindOfEventIsKnown() throws {
        let log = log(group), event = TDObject("chatEvent", ["id": 1, "member_id": Account.sender(2002)])
        let silent: Set<String> = ["chatEventAutomaticTranslationToggled", "chatEventEmojiStatusChanged", "chatEventLocationChanged", "chatEventShowMessageSenderToggled", "chatEventForumTopicToggleIsClosed",
                                    "chatEventForumTopicToggleIsHidden", "chatEventForumTopicDeleted", "chatEventForumTopicPinned", "chatEventMemberSubscriptionExtended"]
        let types = try XCTUnwrap(TDSchema.shared).names(startingWith: "chatEvent").filter { $0 != "chatEvent" && $0 != "chatEvents" && $0 != "chatEventLogFilters" }
        XCTAssertGreaterThan(types.count, 40)
        for type in types { XCTAssertEqual(log.text(event, TDObject(type)) == nil, silent.contains(type), type) }
    }
}

/// The community's settings, administrators and removed users.
@MainActor
final class CommunityAdminTests: AdminTestCase {
    private var store: CommunityStore!, library: CommunityLibrary!
    private let id: Int64 = 9

    private func start(_ status: [String: Any]) async {
        store = CommunityStore(account: account)
        library = CommunityLibrary(account: account, strings: Strings.shared, modals: modals, store: store)
        store.apply(TDObject("updateCommunity", ["community": ["@type": "community", "id": id, "name": "Loom", "status": status, "permissions": ["@type": "communityPermissions", "can_edit_chat_list": true]] as [String: Any]]))
        server.on("getCommunityFullInfo", TDObject("communityFullInfo", ["administrator_count": 2, "banned_count": 1, "add_chat_request_count": 0, "chats": [["@type": "communityChat", "chat_id": group, "is_hidden": false] as [String: Any]]]))
        server.on("getCommunityAdministrators", TDObject("communityAdministrators", ["administrators": [
            ["@type": "communityAdministrator", "user_id": 1000, "status": ["@type": "communityMemberStatusCreator"]] as [String: Any],
            ["@type": "communityAdministrator", "user_id": 2003, "status": ["@type": "communityMemberStatusAdministrator", "can_be_edited": true, "rights": ["@type": "communityAdministratorRights", "can_change_info": true, "can_promote_members": true] as [String: Any]] as [String: Any]] as [String: Any],
        ]]))
        server.on("getCommunityBannedMembers", TDObject("communityBannedMembers", ["total_count": 1, "members": [["@type": "communityBannedMember", "member_id": Account.sender(7061), "banned_by_user_id": 1000] as [String: Any]]]))
        for type in ["deleteCommunity", "setCommunityName", "setCommunityPermissions", "setCommunityMemberAdministratorRights", "toggleCommunityMemberIsBanned", "removeCommunityChat", "setCommunityPhoto"] { server.on(type, TDObject("ok")) }
    }
    private let creator: [String: Any] = ["@type": "communityMemberStatusCreator"]
    private func with(_ rights: String...) -> [String: Any] {
        ["@type": "communityMemberStatusAdministrator", "can_be_edited": false, "rights": Dictionary(uniqueKeysWithValues: rights.map { ($0, true as Any) }).merging(["@type": "communityAdministratorRights"]) { a, _ in a }]
    }
    private func edit() async -> LoomViewProxy {
        library.openEdit(id)
        await wait("loaded") { store.full[id] != nil && modals.top?.document == "community.edit" }
        await pause()
        return LoomViewProxy(modals.top!)
    }
    struct LoomViewProxy {
        let modal: Modal
        init(_ modal: Modal) { self.modal = modal }
        func send(_ name: String, _ args: Value...) { modal.view.handle(name, args) }
    }

    func testDeletingAsksAndIsTheOwners() async throws {
        await start(creator)
        var page = await edit()
        page.send("open", .string("delete"))
        await answer(false, nothingSent: ["deleteCommunity"])
        page.send("open", .string("delete"))
        await answer(true, nothingSent: ["deleteCommunity"])
        await wait("deleted") { server.requests("deleteCommunity").count == 1 }
        modals.closeAll()

        server.reset()
        await start(with("can_change_info", "can_edit_chat_list", "can_ban_members", "can_promote_members"))
        page = await edit()
        page.send("open", .string("delete"))
        page.send("deleteConfirmed")
        await pause()
        XCTAssertTrue(server.requests("deleteCommunity").isEmpty)
        modals.closeAll()
    }

    func testNamePermissionsAndTheirRights() async throws {
        await start(creator)
        let page = await edit()
        page.modal.view.runtime.set("title", .string("Loom People"))
        page.send("open", .string("mode_admins"))
        await pause()
        XCTAssertTrue(server.requests("setCommunityPermissions").isEmpty, "Done saves")
        page.send("done")
        await wait("saved") { !modals.isOpen }
        XCTAssertEqual(try last("setCommunityName").string("name"), "Loom People")
        XCTAssertEqual(try last("setCommunityPermissions").object("permissions")?.bool("can_edit_chat_list"), false)

        server.reset()
        await start(with("can_change_info"))
        let other = await edit()
        other.send("open", .string("mode_admins"))
        other.send("done")
        await pause()
        XCTAssertTrue(server.requests("setCommunityPermissions").isEmpty, "needs the right to ban")
        library.openRemoved(id)
        XCTAssertNotEqual(modals.top?.document, "peer.blocklist")
        modals.closeAll()

        await start(["@type": "communityMemberStatusMember"])
        library.openEdit(id)
        library.openAdmins(id)
        XCTAssertFalse(modals.isOpen, "a member has no settings")
    }

    func testRemovingAChatAsks() async throws {
        await start(creator)
        let page = await edit()
        page.send("chatMenu", .string("\(group)"))
        await answer(false, nothingSent: ["removeCommunityChat"])
        page.send("chatMenu", .string("\(group)"))
        await answer(true, nothingSent: ["removeCommunityChat"])
        await wait("removed") { server.requests("removeCommunityChat").count == 1 }
        modals.closeAll()
    }

    func testAdministratorsRightsAndDismissing() async throws {
        await start(creator)
        try await store.loadAdmins(id)
        library.openRights(id, 2003)
        await pause()
        let view = try XCTUnwrap(modals.top?.view)
        view.handle("toggle", [.string("banUsers")])
        view.handle("primary")
        await wait("saved") { !modals.isOpen }
        let rights = try XCTUnwrap(try last("setCommunityMemberAdministratorRights").object("rights"))
        XCTAssertTrue(rights.bool("can_ban_members") && rights.bool("can_change_info") && rights.bool("can_promote_members"), "keeps the right the page does not show")
        XCTAssertFalse(rights.bool("can_edit_chat_list"))

        server.reset()
        library.openRights(id, 2003)
        await pause()
        modals.top?.view.handle("open", [.string("dismiss")])
        await answer(false, nothingSent: ["setCommunityMemberAdministratorRights"])
        modals.top?.view.handle("open", [.string("dismiss")])
        await answer(true, nothingSent: ["setCommunityMemberAdministratorRights"])
        await wait("dismissed") { !server.requests("setCommunityMemberAdministratorRights").isEmpty }
        XCTAssertEqual(try last("setCommunityMemberAdministratorRights").object("rights")?.bool("can_manage_community"), false)
        modals.closeAll()

        // The owner, and anyone for who may not choose administrators, is only shown.
        server.reset()
        await start(with("can_change_info"))
        try await store.loadAdmins(id)
        for user: Int64 in [1000, 2003] {
            library.openRights(id, user)
            await pause()
            let top = modals.top?.view
            top?.handle("toggle", [.string("banUsers")])
            top?.handle("open", [.string("dismiss")])
            top?.handle("primary")
            await pause()
            modals.closeAll()
        }
        XCTAssertTrue(server.requests("setCommunityMemberAdministratorRights").isEmpty)
    }

    func testBanningAsksAndUnbanning() async throws {
        await start(creator)
        library.pickUser = { _, _ in 2001 }
        library.openRemoved(id)
        await wait("loaded") { store.banned[id] != nil }
        let view = try XCTUnwrap(modals.top?.view)
        await wait("drawn") { view.element(id: "7061") != nil && view.element(id: "add") != nil }
        view.handle("open", [.string("add")])
        await answer(false, nothingSent: ["toggleCommunityMemberIsBanned"])
        view.handle("open", [.string("add")])
        await answer(true, nothingSent: ["toggleCommunityMemberIsBanned"])
        await wait("banned") { !server.requests("toggleCommunityMemberIsBanned").isEmpty }
        XCTAssertEqual(try last("toggleCommunityMemberIsBanned").bool("is_banned"), true)
        XCTAssertEqual(try last("toggleCommunityMemberIsBanned").object("member_id")?.int("user_id"), 2001)
        modals.closeAll()
    }
}
