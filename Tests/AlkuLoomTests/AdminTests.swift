@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
@testable import TDClient
import XCTest

/// The ground of the administration's tests: the demo's answers for a group and a channel, pages and modals; what each kind of rights shows, what is sent (every
/// request is checked against TDLib's schema) and that nothing is sent before a question is answered.
@MainActor
class AdminTestCase: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var demo: DemoAdmin!
    var profiles: DemoProfiles!
    var admin: Admin!
    var modals: ModalHost!
    var ui: SettingsUILibrary!
    var views: [ObjectIdentifier: LoomView] = [:]
    let group: Int64 = 3001, channel: Int64 = 4001

    override func setUp() async throws {
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("admin-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        profiles = DemoProfiles(account: account, server: server)
        demo = DemoAdmin(account: account, server: server)
        let strings = Strings.shared, palette = try XCTUnwrap(Palette.builtIn("day")), theme = AppTheme(palette: palette, scale: 1).loomTheme
        let avatars = Avatars(account: account, palette: palette, scale: 1)
        let make: (String, LoomLibraries) throws -> LoomView = { name, libraries in
            var context = LoomUIContext(theme: theme, localize: { strings($0) })
            context.libraries = libraries
            let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: theme, environment: AppEnvironment(strings: strings), frame: CGRect(x: 0, y: 0, width: 380, height: 900), native: context, trust: .app)
            view.install(libraries: libraries)
            return view
        }
        modals = ModalHost(strings: strings, compile: make)
        modals.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let pickers = PeerPicker(account: account, avatars: avatars, pane: ChatPaneLibrary(account: account, avatars: avatars, strings: strings), strings: strings, modals: modals)
        admin = Admin(account: account, avatars: avatars, strings: strings, modals: modals, pickers: pickers)
        ui = SettingsUILibrary()
        modals.connect(ui)
        views = [:]
        admin.onPush = { [unowned self] page in
            let libraries = Screens.declarations(["ui"] + page.libraries)
            page.install(into: libraries)
            ui.install(into: libraries)
            do {
                let view = try make(page.document, libraries)
                for (key, value) in page.state { view.runtime.set(key, value) }
                page.view = view
                views[ObjectIdentifier(page)] = view
                view.handle("appear")
            } catch { XCTFail("\(page.document): \(error)") }
        }
        admin.onPop = { [unowned self] page in admin.closed(page) }
        let updates = account.client.onUpdate
        account.client.onUpdate = { [weak self] in updates?($0); self?.admin.apply($0) }
    }

    override func tearDown() async throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for sent in server.requests { XCTAssertEqual(schema.problems(sent), [], sent.type) }
    }

    // MARK: Helpers

    func settle(_ done: () -> Bool) async { for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) } }
    func wait(_ what: String, _ done: () -> Bool) async { await settle(done); XCTAssertTrue(done(), what) }
    func pause() async { try? await Task.sleep(nanoseconds: 60_000_000) }
    func last(_ type: String) throws -> TDObject { try XCTUnwrap(server.requests(type).last, type) }
    func field(_ page: AdminPage, _ state: String, _ key: String) -> Value? {
        guard case let .record(record)? = page.view?.runtime.value(of: state) else { return nil }
        return record[key]
    }
    /// Opens a page and waits until its document has what it shows.
    func open<Page: AdminPage>(_ page: Page, _ state: String = "data", ready: String = "ready") async -> Page {
        admin.push(page)
        await wait("\(page.document) is ready") { field(page, state, ready) == .bool(true) }
        return page
    }
    /// A question stands and nothing of `types` has been sent; then answers it.
    func answer(_ yes: Bool, nothingSent types: [String], file: StaticString = #filePath, line: UInt = #line) async {
        await settle { modals.isOpen }
        XCTAssertTrue(modals.isOpen, "asks first", file: file, line: line)
        await pause()
        for type in types { XCTAssertEqual(server.requests(type).count, 0, "\(type) before the answer", file: file, line: line) }
        let open = modals.stack.count
        _ = modals.key(yes ? 36 : 53)
        await settle { modals.stack.count < open }
        await pause()
        if !yes { for type in types { XCTAssertEqual(server.requests(type).count, 0, "\(type) after No", file: file, line: line) } }
    }
    func rows(_ page: AdminEditPage) -> [String] { page.sections().flatMap(\.rows).map(\.id) }
}

@MainActor
final class AdminTests: AdminTestCase {
    // MARK: Rights

    func testRightsOfAChat() throws {
        XCTAssertTrue(try XCTUnwrap(account.chatRights(group)).canDelete)
        demo.setRights(group, ["banUsers"])
        let some = try XCTUnwrap(account.chatRights(group))
        XCTAssertTrue(some.canRestrict && some.canEdit)
        XCTAssertFalse(some.canDelete || some.canPromote || some.canInviteByLink || some.canSetType || some.canSetForum)
        demo.setStatus(channel, ["@type": "chatMemberStatusMember"])
        XCTAssertFalse(try XCTUnwrap(account.chatRights(channel)).canEdit)
        for (name, field) in ChatRights.names { XCTAssertEqual(ChatRights.rights(TDObject(ChatRights.td(rights: [name]))), [name], field) }
        for permission in ChatRights.permissionNames { XCTAssertEqual(ChatRights.permissions(TDObject(ChatRights.td(permissions: [permission.name]))), [permission.name]) }
    }

    func testEditPageShowsWhatEachRightAllows() async throws {
        demo.set(group, group: ["usernames": NSNull()])
        let page = await open(AdminEditPage(admin, group))
        XCTAssertEqual(rows(page), ["type", "appearance", "reactions", "history", "stickers", "topics", "welcome", "members", "links", "requests", "permissions", "admins", "stats", "boosts", "removed", "log"].filter { $0 != "requests" || account.store.joinRequests[group] != nil })
        XCTAssertEqual(field(page, "data", "canEdit"), .bool(true))
        XCTAssertNotEqual(field(page, "data", "delete"), .string(""))
        func shown(_ rights: Set<String>) -> [String] { demo.setRights(group, rights); admin.update(); return rows(page) }
        XCTAssertEqual(shown(["changeInfo"]), ["appearance", "reactions", "stickers", "members", "admins", "stats", "boosts", "log"])
        XCTAssertEqual(field(page, "data", "canEdit"), .bool(true))
        XCTAssertEqual(field(page, "data", "delete"), .string(""), "only the owner deletes")
        account.store.apply(TDObject("updateChatPermissions", ["chat_id": group, "permissions": ChatRights.td(permissions: ["text"])]))
        XCTAssertEqual(shown(["banUsers"]), ["history", "members", "permissions", "admins", "stats", "boosts", "removed", "log"])
        XCTAssertEqual(field(page, "data", "canEdit"), .bool(false))
        XCTAssertTrue(shown(["inviteUsers"]).contains("links"))
        XCTAssertFalse(shown(["inviteUsers"]).contains("permissions"))
        // A row that is not there does nothing, whoever sends it.
        page.open("permissions")
        XCTAssertEqual(admin.pages.count, 1)

        demo.setRights(channel, ["postMessages"])
        let other = await open(AdminEditPage(admin, channel))
        XCTAssertEqual(rows(other), ["admins", "members", "stats", "earnings", "boosts", "log"])
        demo.setRights(channel, ["inviteUsers", "banUsers"])
        XCTAssertTrue(Set(rows(other)).isSuperset(of: ["links", "removed"]))
        XCTAssertFalse(rows(other).contains("permissions"), "a channel has no permissions")
    }

    func testNameDescriptionPhotoAndDeleting() async throws {
        let page = await open(AdminEditPage(admin, group))
        page.view?.runtime.set("name", .string("Porting"))
        page.view?.runtime.set("about", .string("About it"))
        page.view?.handle("input", [.string("title"), .string("")])
        XCTAssertEqual(field(page, "bar", "hidden"), .bool(false))
        page.view?.handle("done")
        await wait("saved") { server.requests("setChatDescription").count == 1 }
        XCTAssertEqual(try last("setChatTitle").string("title"), "Porting")
        XCTAssertEqual(try last("setChatDescription").string("description"), "About it")
        await wait("shown") { account.store.chats[group]?.title == "Porting" }

        // Only the photo asks: taking it away.
        Task { await page.removePhoto() }
        await answer(false, nothingSent: ["setChatPhoto"])
        Task { await page.removePhoto() }
        await answer(true, nothingSent: ["setChatPhoto"])
        await wait("photo") { server.requests("setChatPhoto").count == 1 }

        var deleted: Int64?
        admin.onChatDeleted = { deleted = $0 }
        page.view?.handle("open", [.string("delete")])
        await answer(false, nothingSent: ["deleteChat"])
        XCTAssertNil(deleted)
        page.view?.handle("open", [.string("delete")])
        await answer(true, nothingSent: ["deleteChat"])
        await wait("deleted") { deleted == group }
        XCTAssertEqual(server.requests("deleteChat").count, 1)

        demo.setRights(group, ["banUsers"])
        account.store.apply(TDObject("updateChatPermissions", ["chat_id": group, "permissions": ChatRights.td(permissions: [])]))
        server.reset()
        await page.delete()
        let saved = await page.save("Mine", "")
        XCTAssertFalse(saved)
        XCTAssertFalse(modals.isOpen)
        XCTAssertEqual(server.requests.filter { !$0.type.hasPrefix("get") }.count, 0)
    }

    // MARK: Members

    func testMembersRemoveAskAndFollowRights() async throws {
        let page = await open(AdminMembersPage(admin, group))
        func row(_ id: Int64) -> LoomRecord? {
            for list in ["contacts", "others"] { for case let .record(row) in field(page, "data", list)?.asList ?? [] where row["id"] == .string("\(id)") { return row } }
            return nil
        }
        XCTAssertEqual(row(1000)?["removable"] ?? .bool(false), .bool(false), "not the owner, not oneself")
        XCTAssertEqual(row(2003)?["removable"], .bool(true), "the owner removes any administrator")
        XCTAssertEqual(row(2002)?["rank"], .string("TDLib"))
        page.view?.handle("remove", [.string("7005")])
        await answer(false, nothingSent: ["banChatMember"])
        page.view?.handle("remove", [.string("7005")])
        await answer(true, nothingSent: ["banChatMember"])
        await wait("gone") { row(7005) == nil }
        XCTAssertEqual(try last("banChatMember").object("member_id")?.int("user_id"), 7005)

        demo.setRights(group, ["banUsers"])
        admin.update()
        XCTAssertEqual(row(2003)?["removable"], .bool(false), "an administrator someone else made")
        XCTAssertEqual(row(2002)?["removable"], .bool(true))
        demo.setRights(group, ["inviteUsers"])
        admin.update()
        XCTAssertEqual(row(7006)?["removable"], .bool(false))
        server.reset()
        await page.remove(7006)
        XCTAssertFalse(modals.isOpen)
        XCTAssertEqual(server.requests("banChatMember").count, 0)

        Task { await page.add([7106]) }
        await answer(false, nothingSent: ["addChatMembers"])
        Task { await page.add([7106]) }
        await answer(true, nothingSent: ["addChatMembers"])
        await wait("added") { row(7106) != nil }
        page.view?.handle("toggle", [.string("hideMembers")])
        await pause()
        XCTAssertEqual(server.requests("toggleSupergroupHasHiddenMembers").count, 0, "needs the ban right")
    }

    func testRemovedUsers() async throws {
        let page = await open(AdminRemovedPage(admin, group))
        await wait("two") { field(page, "data", "peers")?.asList?.count == 2 }
        page.view?.handle("remove", [.string("7061")])
        await wait("unbanned") { field(page, "data", "peers")?.asList?.count == 1 }
        XCTAssertEqual(try last("setChatMemberStatus").object("status")?.type, "chatMemberStatusLeft")
        Task { await page.ban(7010) }
        await answer(false, nothingSent: ["banChatMember"])
        Task { await page.ban(7010) }
        await answer(true, nothingSent: ["banChatMember"])
        await wait("banned") { field(page, "data", "peers")?.asList?.count == 2 }
        // The search finds restricted people too.
        page.view?.handle("barButton", [.string("search")])
        page.view?.handle("search", [.string("e")])
        await wait("searched") { server.requests("getSupergroupMembers").contains { $0.object("filter")?.type == "supergroupMembersFilterRestricted" && $0.object("filter")?.string("query") == "e" } }
    }

    // MARK: Permissions

    func testPermissionsAndSlowMode() async throws {
        demo.set(group, group: ["usernames": NSNull()])
        account.store.apply(TDObject("updateChatPermissions", ["chat_id": group, "permissions": ChatRights.td(permissions: Set(ChatRights.permissionNames.map(\.name)))]))
        let page = await open(AdminPermissionsPage(admin, group))
        page.view?.handle("toggle", [.string("perm.text")])
        await wait("sent") { server.requests("setChatPermissions").count == 1 }
        var sent = try XCTUnwrap(last("setChatPermissions").object("permissions"))
        XCTAssertFalse(sent.bool("can_send_basic_messages") || sent.bool("can_add_link_previews"), "a link needs text")
        XCTAssertTrue(sent.bool("can_send_photos"))
        page.view?.handle("toggle", [.string("perm.links")])
        await wait("links") { server.requests("setChatPermissions").count == 2 }
        XCTAssertTrue(try last("setChatPermissions").object("permissions")?.bool("can_send_basic_messages") == true)
        page.view?.handle("toggle", [.string("perm.media")])
        await wait("media") { server.requests("setChatPermissions").count == 3 }
        sent = try XCTUnwrap(last("setChatPermissions").object("permissions"))
        XCTAssertFalse(sent.bool("can_send_photos") || sent.bool("can_send_polls") || !sent.bool("can_send_basic_messages"))
        page.view?.handle("select", [.string("slowMode"), .int(3)])
        await wait("slow") { server.requests("setChatSlowModeDelay").count == 1 }
        XCTAssertEqual(try last("setChatSlowModeDelay").int("slow_mode_delay"), 60)
        XCTAssertEqual(field(page, "data", "exceptions")?.asList?.count, 2)

        // Public: nobody but administrators may pin or change the info; without the right nothing is sent.
        demo.set(group, group: ["usernames": ["@type": "usernames", "active_usernames": ["some_group"], "disabled_usernames": [String](), "editable_username": "some_group"] as [String: Any]])
        page.toggle("perm.pinMessages")
        demo.setRights(group, ["changeInfo"])
        page.toggle("perm.text")
        await page.setSlowMode(10)
        await page.convert()
        XCTAssertFalse(modals.isOpen)
        XCTAssertEqual(server.requests("setChatPermissions").count, 3)
        XCTAssertEqual(server.requests("setChatSlowModeDelay").count, 1)
    }

    func testRestrictingAMemberForADay() async throws {
        account.store.apply(TDObject("updateChatPermissions", ["chat_id": group, "permissions": ChatRights.td(permissions: Set(ChatRights.permissionNames.map(\.name)).subtracting(["topics"]))]))
        let page = await open(AdminPermissionsPage(admin, group))
        await page.edit(7008)
        let modal = try XCTUnwrap(modals.top)
        XCTAssertEqual(modal.document, "peer.restricted")
        modal.view.handle("toggleRight", [.int(Restrictions.mask(["text"])), .bool(false)])
        modal.view.handle("durationPicked", [.int(86400)])
        await pause()
        XCTAssertEqual(server.requests("setChatMemberStatus").count, 0, "nothing until Apply")
        modal.press()
        await wait("sent") { server.requests("setChatMemberStatus").count == 1 }
        let status = try XCTUnwrap(last("setChatMemberStatus").object("status"))
        XCTAssertEqual(status.type, "chatMemberStatusRestricted")
        XCTAssertEqual(Double(status.int("restricted_until_date") ?? 0), Date().timeIntervalSince1970 + 86400, accuracy: 60)
        XCTAssertFalse(status.object("permissions")?.bool("can_send_basic_messages") ?? true)
        XCTAssertTrue(status.object("permissions")?.bool("can_send_photos") ?? false)
        // Lifting it.
        await wait("listed") { field(page, "data", "exceptions")?.asList?.count == 3 }
        await page.edit(7008)
        try XCTUnwrap(modals.top).view.handle("open", [.string("delete")])
        await wait("lifted") { server.requests("setChatMemberStatus").count == 2 }
        XCTAssertEqual(try last("setChatMemberStatus").object("status")?.type, "chatMemberStatusMember")
        // Not the owner, not another's administrator.
        demo.setRights(group, ["banUsers"])
        await page.edit(2003)
        XCTAssertEqual(modals.top?.document, "alkugram.modal.alert")
        modals.closeAll()
    }

    // MARK: Administrators

    func testAdministratorsRightsTitleAndDismissing() async throws {
        let list = await open(AdminAdminsPage(admin, group))
        XCTAssertEqual(field(list, "data", "admins")?.asList?.count, 3)
        await list.edit(2002)
        var modal = try XCTUnwrap(modals.top)
        XCTAssertEqual(modal.document, "channel.admin")
        await wait("loaded") { modal.view.runtime.value(of: "loaded") == .bool(true) }
        modal.view.handle("right", [.string("banUsers")])
        modal.view.handle("input", [.string("rank"), .string("Builds")])
        await pause()
        XCTAssertEqual(server.requests("setChatMemberStatus").count, 0)
        modal.press()
        await wait("title") { server.requests("setChatMemberTag").count == 1 }
        let rights = try XCTUnwrap(last("setChatMemberStatus").object("status")?.object("rights"))
        XCTAssertFalse(rights.bool("can_restrict_members"))
        XCTAssertTrue(rights.bool("can_change_info") && rights.bool("can_manage_chat"))
        XCTAssertEqual(try last("setChatMemberTag").string("tag"), "Builds")
        await wait("closed") { !modals.isOpen }

        // Dismissing asks, from the list and from the page.
        server.reset()
        list.view?.handle("remove", [.string("2002")])
        await answer(false, nothingSent: ["setChatMemberStatus"])
        await list.edit(2002)
        modal = try XCTUnwrap(modals.top)
        await wait("loaded") { modal.view.runtime.value(of: "loaded") == .bool(true) }
        modal.view.handle("open", [.string("dismiss")])
        await settle { modals.stack.count == 2 }
        await answer(true, nothingSent: ["setChatMemberStatus"])
        await wait("dismissed") { server.requests("setChatMemberStatus").count == 1 }
        XCTAssertEqual(try last("setChatMemberStatus").object("status")?.type, "chatMemberStatusMember")
        await wait("closed") { !modals.isOpen }

        // An administrator who may not add others sees the rights and changes none.
        demo.setRights(group, ["changeInfo"])
        admin.update()
        XCTAssertEqual(field(list, "data", "canAdd"), .bool(false))
        XCTAssertEqual(field(list, "data", "hidden"), .bool(true))
        server.reset()
        await list.dismiss(2003)
        await list.edit(2003)
        modal = try XCTUnwrap(modals.top)
        await wait("loaded") { modal.view.runtime.value(of: "loaded") == .bool(true) }
        modal.press()
        await pause()
        XCTAssertEqual(server.requests("setChatMemberStatus").count, 0)
        modals.closeAll()
    }

    func testAntiSpamAndSignatures() async throws {
        let list = await open(AdminAdminsPage(admin, group))
        list.view?.handle("toggle", [.string("antispam")])
        await wait("antispam") { server.requests("toggleSupergroupHasAggressiveAntiSpamEnabled").count == 1 }
        XCTAssertEqual(field(list, "data", "canSign"), .bool(false))
        let other = await open(AdminAdminsPage(admin, channel))
        other.view?.handle("toggle", [.string("sign")])
        other.view?.handle("toggle", [.string("show")])
        await pause()
        XCTAssertEqual(server.requests("toggleSupergroupSignMessages").count, 0, "saved when the page closes")
        admin.closed(other)
        await wait("sign") { server.requests("toggleSupergroupSignMessages").count == 1 }
        XCTAssertTrue(try last("toggleSupergroupSignMessages").bool("sign_messages") && last("toggleSupergroupSignMessages").bool("show_message_sender"))
    }

    func testOwnershipNeedsAQuestionAndThePassword() async throws {
        let list = await open(AdminAdminsPage(admin, group))
        await list.edit(2001)
        let modal = try XCTUnwrap(modals.top)
        await wait("loaded") { modal.view.runtime.value(of: "loaded") == .bool(true) }
        modal.view.handle("right", [.string("addAdmins")])
        modal.view.handle("right", [.string("anonymous")])
        let sent = ["canTransferOwnership", "transferChatOwnership"]
        modal.view.handle("open", [.string("transfer")])
        await settle { modals.stack.count == 2 }
        await answer(false, nothingSent: sent)
        modal.view.handle("open", [.string("transfer")])
        await settle { modals.stack.count == 2 }
        await answer(true, nothingSent: sent)
        await wait("password") { modals.top?.document == "input.password" }
        XCTAssertEqual(server.requests("transferChatOwnership").count, 0)
        let ask = try XCTUnwrap(modals.top)
        // A wrong one says so, and stays.
        ask.view.secretField("input.password").set("nope")
        ask.press()
        await wait("wrong") { ask.view.runtime.value(of: "error")?.text.isEmpty == false }
        XCTAssertEqual(modals.top?.document, "input.password")
        ask.view.secretField("input.password").set(DemoAdmin.password)
        ask.press()
        await wait("given") { account.chatRights(group)?.isCreator == false }
        XCTAssertEqual(try last("transferChatOwnership").int("user_id"), 2001)
        await wait("closed") { !modals.isOpen }
        XCTAssertEqual(ask.view.secretField("input.password").text, "", "the password is not kept")
        XCTAssertFalse("\(server.requests)".contains(DemoAdmin.password), "nor printed")

        // Not for an administrator, whatever the page sends.
        server.reset()
        demo.setRights(group, Set(AdminRightsPage.groupMask))
        let page = AdminRightsPage(admin, group, TDObject(demo.members[1]!.first { Admin.peer(TDObject($0)) == 7003 }!))
        let opened = try XCTUnwrap(page.openModal(page))
        opened.view.handle("transferConfirmed")
        await pause()
        XCTAssertEqual(server.requests("canTransferOwnership").count, 0)
        modals.closeAll()
    }

    func testOwnershipWithoutATwoStepPassword() async throws {
        server.on("canTransferOwnership", TDObject("canTransferOwnershipResultPasswordNeeded"))
        let list = await open(AdminAdminsPage(admin, channel))
        await list.edit(2001)
        let modal = try XCTUnwrap(modals.top)
        await wait("loaded") { modal.view.runtime.value(of: "loaded") == .bool(true) }
        modal.view.handle("transferConfirmed")
        await wait("told") { modals.stack.count == 2 }
        XCTAssertEqual(server.requests("transferChatOwnership").count, 0)
        XCTAssertNotEqual(modals.top?.document, "input.password")
        modals.closeAll()
    }

    // MARK: Links and requests

    func testInviteLinks() async throws {
        let page = await open(AdminLinksPage(admin, group))
        await wait("read") { field(page, "data", "active")?.asList?.count == 2 }
        XCTAssertEqual(field(page, "data", "revoked")?.asList?.count, 1)
        XCTAssertEqual(field(page, "data", "creators")?.asList?.count, 1)
        // A new one: one day, ten people.
        page.view?.runtime.set("menuURL", .null)
        page.editLink(nil) { _ in }
        let modal = try XCTUnwrap(modals.top)
        XCTAssertEqual(modal.document, "invite.edit")
        modal.view.runtime.set("name", .string("Meetup"))
        modal.view.runtime.set("expires", .int(86400))
        modal.view.runtime.set("uses", .int(10))
        modal.press()
        await wait("made") { server.requests("createChatInviteLink").count == 1 }
        let made = try last("createChatInviteLink")
        XCTAssertEqual(made.string("name"), "Meetup")
        XCTAssertEqual(made.int("member_limit"), 10)
        XCTAssertEqual(Double(made.int("expiration_date") ?? 0), Date().timeIntervalSince1970 + 86400, accuracy: 60)
        await page.read()

        // Revoking and deleting ask.
        page.view?.runtime.set("menuURL", .string("https://t.me/+DemoConference"))
        page.view?.handle("linkAction", [.string("revoke")])
        await answer(false, nothingSent: ["revokeChatInviteLink"])
        page.view?.runtime.set("menuURL", .string("https://t.me/+DemoConference"))
        page.view?.handle("linkAction", [.string("revoke")])
        await answer(true, nothingSent: ["revokeChatInviteLink"])
        await wait("revoked") { field(page, "data", "revoked")?.asList?.count == 2 }
        page.view?.runtime.set("menuURL", .string("https://t.me/+DemoOld"))
        page.view?.handle("linkAction", [.string("delete")])
        await answer(false, nothingSent: ["deleteRevokedChatInviteLink"])
        page.view?.runtime.set("menuURL", .string("https://t.me/+DemoOld"))
        page.view?.handle("linkAction", [.string("delete")])
        await answer(true, nothingSent: ["deleteRevokedChatInviteLink"])
        await wait("deleted") { field(page, "data", "revoked")?.asList?.count == 1 }
        // The primary one is replaced.
        let primary = try XCTUnwrap(account.store.myId == nil ? nil : "https://t.me/+DemoPrimary1")
        page.view?.runtime.set("menuURL", .string(primary))
        page.view?.handle("linkAction", [.string("revoke")])
        await answer(true, nothingSent: ["replacePrimaryChatInviteLink"])
        await wait("replaced") { server.requests("replacePrimaryChatInviteLink").count == 1 }

        // Without the right nothing is read or sent.
        demo.setRights(group, ["banUsers"])
        server.reset()
        await page.read()
        page.editLink(nil) { _ in }
        XCTAssertFalse(modals.isOpen)
        XCTAssertEqual(server.requests("getChatInviteLinks").count, 0)
    }

    func testALinksPeople() async throws {
        let link = TDObject(demo.links[1]![1])
        let page = AdminLinkPage(admin, group, link) {}
        page.openModal(page)
        await wait("people") { field(page, "details", "joined")?.asList?.count == 12 }
        XCTAssertEqual(field(page, "details", "joinedCount"), .double(12))
        modals.closeAll()
    }

    func testJoinRequests() async throws {
        let page = await open(AdminRequestsPage(admin, group))
        await wait("four") { field(page, "data", "requests")?.asList?.count == 4 }
        page.view?.handle("review", [.string("7101"), .bool(true)])
        await wait("approved") { field(page, "data", "count") == .double(3) }
        XCTAssertTrue(try last("processChatJoinRequest").bool("approve"))
        page.view?.handle("review", [.string("7102"), .bool(false)])
        await wait("declined") { field(page, "data", "count") == .double(2) }
        XCTAssertFalse(try last("processChatJoinRequest").bool("approve"))
        page.view?.handle("pickAction", [.string("dismissAll")])
        await answer(false, nothingSent: ["processChatJoinRequests"])
        page.view?.handle("pickAction", [.string("dismissAll")])
        await answer(true, nothingSent: ["processChatJoinRequests"])
        await wait("all") { field(page, "data", "count") == .double(0) }
        demo.setRights(group, ["banUsers"])
        server.reset()
        await page.review(7103, true)
        XCTAssertEqual(server.requests("processChatJoinRequest").count, 0)
    }

    // MARK: Type, history, topics

    func testMakingPrivateAsksAndTakingALink() async throws {
        let page = await open(AdminTypePage(admin, group))
        page.view?.handle("open", [.string("private")])
        page.view?.handle("done")
        await answer(false, nothingSent: ["setSupergroupUsername"])
        page.view?.handle("toggle", [.string("forwarding")])
        page.view?.handle("done")
        await answer(true, nothingSent: ["setSupergroupUsername", "toggleChatHasProtectedContent"])
        await wait("private") { account.chatRights(group)?.isPublic == false }
        XCTAssertTrue(try last("toggleChatHasProtectedContent").bool("has_protected_content"))
        XCTAssertEqual(try last("setSupergroupUsername").string("username"), "")

        let again = await open(AdminTypePage(admin, group))
        server.on("checkChatUsername") { TDObject($0.string("username") == "taken_name" ? "checkChatUsernameResultUsernameOccupied" : "checkChatUsernameResultOk") }
        again.view?.handle("open", [.string("public")])
        again.view?.runtime.set("username", .string("taken_name"))
        again.view?.handle("typed", [.string("taken_name")])
        await wait("taken") { field(again, "validation", "status") == .string("taken") }
        again.view?.runtime.set("username", .string("porting_two"))
        await wait("free") { field(again, "validation", "status") == .string("available") }
        again.view?.handle("done")
        await wait("public") { account.chatRights(group)?.isPublic == true }
        XCTAssertEqual(try last("setSupergroupUsername").string("username"), "porting_two")
        demo.setRights(group, ["changeInfo"])
        server.reset()
        let saved = await again.save(selected: "public", username: "x_y_z_1", forwarding: false, joinToSend: true, approve: true)
        XCTAssertFalse(saved)
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testGivingUpAnOldPublicLink() async throws {
        demo.set(group, group: ["usernames": NSNull()])
        server.fail("checkCreatedPublicChatsLimit", "CHANNELS_ADMIN_PUBLIC_TOO_MUCH")
        let page = await open(AdminTypePage(admin, group))
        page.view?.handle("open", [.string("public")])
        await wait("the other chats") { field(page, "data", "revoke")?.asList?.count == 1 }
        page.view?.handle("remove", [.string("\(channel)")])
        await answer(false, nothingSent: ["setSupergroupUsername"])
        server.on("checkCreatedPublicChatsLimit", TDObject("ok"))
        page.view?.handle("remove", [.string("\(channel)")])
        await answer(true, nothingSent: ["setSupergroupUsername"])
        await wait("given up") { server.requests("setSupergroupUsername").count == 1 }
        XCTAssertEqual(try last("setSupergroupUsername").int("supergroup_id"), 2)
        XCTAssertEqual(try last("setSupergroupUsername").string("username"), "")
        await wait("room") { page.view?.runtime.value(of: "revoked") == .bool(true) }
    }

    func testHistoryAndTopics() async throws {
        demo.set(group, group: ["usernames": NSNull()])
        await admin.reload(group)
        let history = AdminHistoryPage(admin, group)
        admin.push(history)
        history.event("open", [.string("hidden")])
        await pause()
        XCTAssertEqual(server.requests("toggleSupergroupIsAllHistoryAvailable").count, 0)
        history.event("done", [])
        await wait("history") { server.requests("toggleSupergroupIsAllHistoryAvailable").count == 1 }
        XCTAssertFalse(try last("toggleSupergroupIsAllHistoryAvailable").bool("is_all_history_available"))

        let topics = await open(AdminForumPage(admin, group))
        topics.view?.handle("toggle", [.string("toggle")])
        await wait("on") { account.chatRights(group)?.isForum == true }
        topics.view?.handle("chooseMode", [.string("list")])
        await wait("list") { server.requests("toggleSupergroupIsForum").count == 2 }
        XCTAssertFalse(try last("toggleSupergroupIsForum").bool("has_forum_tabs"))
        demo.setRights(group, ["changeInfo"])
        await topics.save(false, "tabs")
        XCTAssertEqual(server.requests("toggleSupergroupIsForum").count, 2)
    }

    /// Slow mode in a basic group makes it a supergroup, and the page goes on in its new chat.
    func testABasicGroupIsUpgradedFirst() async throws {
        account.store.apply(TDObject("updateBasicGroup", ["basic_group": ["@type": "basicGroup", "id": 77, "member_count": 3, "is_active": true, "status": ["@type": "chatMemberStatusCreator", "is_member": true] as [String: Any]] as [String: Any]]))
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": -77, "title": "Small", "type": ["@type": "chatTypeBasicGroup", "basic_group_id": 77] as [String: Any], "permissions": ChatRights.td(permissions: ["text"])] as [String: Any]]))
        server.on("getBasicGroupFullInfo", TDObject("basicGroupFullInfo", ["members": [["@type": "chatMember", "member_id": Account.sender(1000), "status": ["@type": "chatMemberStatusCreator"]] as [String: Any]]]))
        server.on("upgradeBasicGroupChatToSupergroupChat") { [unowned self] _ in account.store.chats[group]!.raw }
        let page = await open(AdminPermissionsPage(admin, -77))
        var moved: Int64?
        admin.onChatReplaced = { moved = $1 }
        page.view?.handle("select", [.string("slowMode"), .int(1)])
        await wait("slow") { server.requests("setChatSlowModeDelay").count == 1 }
        XCTAssertEqual(moved, group)
        XCTAssertEqual(page.chat, group)
        XCTAssertEqual(try last("setChatSlowModeDelay").int("chat_id"), group)
    }
}
