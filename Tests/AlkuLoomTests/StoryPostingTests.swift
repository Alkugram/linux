@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Posting and managing stories over the demo's server; `tearDown` checks every request against TDLib's schema.
@MainActor
final class StoryPostingTests: SecurityTestCase {
    private var stories: DemoStoryServer!
    private var poster: StoryPoster!
    private var tiles: StoryTiles!
    private var avatars: Avatars!
    private var local: LocalSettings!

    override func setUp() async throws {
        try await super.setUp()
        for update in DemoStories.updates() { account.stories.apply(update) }
        stories = DemoStoryServer(account: account, server: server)
        poster = StoryPoster(account: account)
        tiles = StoryTiles(account: account)
        avatars = Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1)
        local = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        account.onRawUpdate = { [unowned self] in poster.apply($0); list?.apply($0) }
    }
    private var list: StoryListPage?

    private func draft(_ caption: String = "Sea", period: Int = 24) -> StoryDraft {
        var draft = StoryDraft(media: .init(photo: "/tmp/a.jpg"), caption: caption, period: period)
        draft.chatId = 1000
        return draft
    }

    private func stripView() throws -> LoomView {
        try makeView("chatlist.stories-strip", libraries)
    }

    private func update(_ type: String, _ story: Int, chat: Int64 = 1000, _ more: [String: Any] = [:], posting: Bool = false) -> TDObject {
        TDObject(type, ["story": ["@type": "story", "id": story, "poster_chat_id": chat, "is_being_posted": posting] as [String: Any]].merging(more) { $1 })
    }

    // MARK: The request

    func testPhotoRequest() {
        var draft = draft(period: 12)
        draft.audience = StoryAudience(.contacts, [2001])
        draft.allowsScreenshots = false
        draft.toProfile = false
        draft.albums = [2]
        let request = draft.request
        XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [])
        XCTAssertEqual(request.object("content")?.type, "inputStoryContentPhoto")
        XCTAssertEqual(request.object("caption")?.string("text"), "Sea")
        XCTAssertEqual(request.int("active_period"), 12 * 3600)
        XCTAssertEqual(request.object("privacy_settings")?.type, "storyPrivacySettingsContacts")
        XCTAssertEqual(request.object("privacy_settings")?.ints("except_user_ids"), [2001])
        XCTAssertTrue(request.bool("protect_content"))
        XCTAssertFalse(request.bool("is_posted_to_chat_page"))
        XCTAssertEqual(request.ints("album_ids"), [2])
    }

    func testVideoRequest() {
        let request = StoryDraft(media: .init(video: "/tmp/v.mp4", duration: 4.5, isAnimation: true), caption: "", period: 24).request
        XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [])
        XCTAssertEqual(request.object("content")?.double("duration"), 4.5)
        XCTAssertEqual(request.object("content")?.bool("is_animation"), true)
    }

    func testAudienceBothWays() {
        for audience in [StoryAudience(.everyone, [1]), .init(.contacts, [2, 3]), .init(.friends), .init(.selected, [4])] { XCTAssertEqual(StoryAudience(TDObject(audience.td)), audience) }
        XCTAssertNil(StoryAudience(nil))
    }

    // MARK: On its way

    func testPostedStoryLeavesTheUploads() async {
        var posted: [Int] = [], shares: [Double] = []
        poster.onPosted = { posted.append($1) }
        poster.onChange = { [unowned self] in if let p = poster.uploads.first?.progress { shares.append(p) } }
        poster.post(draft())
        XCTAssertEqual(poster.uploads(of: 1000).count, 1)
        XCTAssertEqual(poster.uploads(of: 4001).count, 0)
        await settle("the story") { !posted.isEmpty }
        XCTAssertTrue(poster.uploads.isEmpty)
        XCTAssertEqual(server.requests("postStory").count, 1)
        XCTAssertTrue(shares.contains { $0 > 0.2 && $0 < 0.9 }, "\(shares)")
        XCTAssertEqual(shares, shares.sorted())
        XCTAssertNotNil(account.stories.story(1000, posted[0]))
        XCTAssertNil(account.stories.story(1000, 2_000_000_001), "the temporary one is gone")
    }

    func testFailedStoryIsKeptAndSentAgain() async {
        server.on("postStory", TDObject("error", ["code": 400, "message": "MEDIA_INVALID"]))
        var failed = 0
        poster.onFailed = { _ in failed += 1 }
        poster.post(draft())
        await settle("the failure") { failed == 1 }
        XCTAssertEqual(poster.uploads.first?.state, .failed("MEDIA_INVALID"))
        server.on("postStory", update("updateStory", 77, posting: true).object("story")!)
        poster.retry(poster.uploads[0])
        await settle("the second request") { poster.uploads.first?.story == 77 }
        poster.apply(update("updateStoryPostFailed", 77, ["error": ["@type": "error", "code": 420, "message": "x"], "error_type": ["@type": "canPostStoryResultWeeklyLimitExceeded", "retry_after": 5]]))
        XCTAssertEqual(poster.uploads.first?.state, .failed("weekly"))
        XCTAssertEqual(failed, 2)
        poster.remove(poster.uploads[0])
        XCTAssertTrue(poster.uploads.isEmpty)
        XCTAssertTrue(server.requests("deleteStory").isEmpty, "a failed one is not on the server")
    }

    func testStoppingAnUploadDeletesIt() async {
        poster.post(draft())
        await settle("its id") { poster.uploads.first?.story != nil }
        poster.remove(poster.uploads[0])
        await settle("the request") { !server.requests("deleteStory").isEmpty }
        XCTAssertEqual(server.requests("deleteStory").first?.int("story_id"), 2_000_000_001)
    }

    func testUnwrittenVideoIsNotSent() async {
        var story = draft()
        story.media = .init(video: "/tmp/v.mp4", duration: 1, isAnimation: false, wait: { false }, progress: { 0.6 })
        poster.post(story)
        XCTAssertEqual(poster.uploads[0].progress, 0.2, accuracy: 0.001, "writing is the first third")
        await settle("the failure") { poster.uploads.first?.isFailed == true }
        XCTAssertTrue(server.requests("postStory").isEmpty)
    }

    func testUploadsOfAnEarlierStart() {
        poster.apply(update("updateStory", 5, posting: true))
        XCTAssertEqual(poster.uploads.map(\.story), [5])
        XCTAssertNil(poster.uploads[0].draft)
        poster.apply(update("updateStory", 6))
        XCTAssertEqual(poster.uploads.count, 1, "a posted one is not on its way")
        poster.apply(update("updateStoryPostSucceeded", 9, ["old_story_id": 5]))
        XCTAssertTrue(poster.uploads.isEmpty)
    }

    func testNothingIsSentWhenItMayNot() async {
        poster.mayPost = false
        poster.post(draft())
        let changed = await poster.change(TDObject("deleteStory", ["story_poster_chat_id": 1000, "story_id": 5]))
        await settle()
        XCTAssertFalse(changed)
        XCTAssertTrue(server.requests.filter { ["postStory", "deleteStory"].contains($0.type) }.isEmpty)
    }

    func testStripShowsYourOwn() throws {
        account.stories.apply(TDObject("updateChatActiveStories", ["active_stories": ["@type": "chatActiveStories", "chat_id": 1000, "order": "0", "max_read_story_id": 0, "stories": [Any]()] as [String: Any]]))
        let strip = StoryStrip(account: account, avatars: avatars, strings: .shared, view: try stripView())
        strip.uploads = { [unowned self] in poster.uploads(of: 1000) }
        strip.update()
        XCTAssertEqual(strip.items.first?.chatId, 1000)
        XCTAssertEqual(strip.items.first?.composes, true)
        poster.apply(update("updateStory", 5, posting: true))
        strip.update()
        XCTAssertEqual(strip.items.first?.upload, 0)
        XCTAssertEqual(strip.items.first?.composes, false)
        poster.apply(update("updateStoryPostFailed", 5, ["error": ["@type": "error", "code": 400, "message": "x"]]))
        strip.update()
        XCTAssertEqual(strip.items.first?.failed, true)
        XCTAssertNil(strip.items.first?.upload)
    }

    // MARK: Who can see it

    private func privacy() -> StoryPrivacyPage {
        StoryPrivacyPage(account: account, avatars: avatars, strings: .shared, modals: modals, pickers: pickers, poster: poster, settings: local)
    }

    private func choice(_ selected: String, _ people: [String: [Int64]] = [:], sender: Int64 = 1000, screenshots: Bool = true, pin: Bool = true) -> Value {
        .record(["selected": .string(selected), "sendAs": .string(String(sender)), "screenshots": .bool(screenshots), "pin": .bool(pin),
                 "audiences": .record(LoomRecord(people.mapValues { .list($0.map { .string(String($0)) }) }))])
    }

    /// The page's own "submit" call, as its button makes it.
    private func submit(_ page: StoryPrivacyPage, _ choice: Value, albums: [Int] = []) {
        page.perform("submit", [.string("submitted"), choice, .null, .null, .null, .list(albums.map { .string(String($0)) })])
    }

    func testPostingToChosenPeople() async {
        let page = privacy()
        page.open(draft()) { _ in }
        await settle("the friends") { !server.requests("getBlockedMessageSenders").isEmpty }
        submit(page, choice("selected", ["selected": [2001, 2002], "everyone": [2003]], screenshots: false, pin: false), albums: [1])
        await settle("the story") { !server.requests("postStory").isEmpty }
        let request = server.requests("postStory")[0]
        XCTAssertEqual(request.object("privacy_settings")?.type, "storyPrivacySettingsSelectedUsers")
        XCTAssertEqual(request.object("privacy_settings")?.ints("user_ids"), [2001, 2002])
        XCTAssertTrue(request.bool("protect_content"))
        XCTAssertFalse(request.bool("is_posted_to_chat_page"))
        XCTAssertEqual(request.ints("album_ids"), [1])
    }

    func testPostingAsAChannelIsForEveryone() async {
        let page = privacy()
        page.open(draft()) { _ in }
        submit(page, choice("friends", sender: 4001))
        await settle("the story") { !server.requests("postStory").isEmpty }
        XCTAssertEqual(server.requests("canPostStory").first?.int("chat_id"), 4001)
        XCTAssertEqual(server.requests("postStory")[0].int("chat_id"), 4001)
        XCTAssertEqual(server.requests("postStory")[0].object("privacy_settings")?.type, "storyPrivacySettingsEveryone")
    }

    func testAChannelWithoutBoostsDoesNotPost() async {
        let page = privacy()
        page.open(draft()) { _ in }
        submit(page, choice("everyone", sender: 4002))
        await settle("the check") { !server.requests("canPostStory").isEmpty }
        await settle()
        XCTAssertTrue(server.requests("postStory").isEmpty)
    }

    func testOtherPeriodsAreForPremium() async {
        var me = account.store.users[1000]!.raw
        me["is_premium"] = false
        account.store.apply(TDObject("updateUser", ["user": me.fields]))
        let page = privacy()
        page.open(draft(period: 6)) { _ in }
        submit(page, choice("everyone"))
        await settle()
        XCTAssertTrue(server.requests("postStory").isEmpty)
        XCTAssertTrue(server.requests("canPostStory").isEmpty)
    }

    func testChangingWhoSeesAPostedStory() async {
        let page = privacy()
        page.open(story: 5, audience: .init(.everyone))
        submit(page, choice("contacts", ["contacts": [2004]]))
        await settle("the change") { !server.requests("setStoryPrivacySettings").isEmpty }
        let request = server.requests("setStoryPrivacySettings")[0]
        XCTAssertEqual(request.int("story_id"), 5)
        XCTAssertEqual(request.object("privacy_settings")?.ints("except_user_ids"), [2004])
    }

    // MARK: My Stories and the archive

    private func openList(archive: Bool) async -> StoryListPage {
        let page = StoryListPage(account: account, strings: .shared, modals: modals, poster: poster, tiles: tiles, archive: archive)
        list = page
        page.open()
        await settle("the stories") { !page.stories.isEmpty }
        return page
    }

    private func call(_ page: StoryListPage, _ name: String, _ args: [Value]) { page.perform(name, args) }

    func testListsAndTakingOffTheProfile() async {
        let page = await openList(archive: false), before = page.stories.count
        XCTAssertFalse(page.stories.contains { $0.int("id") == 2 }, "2 is only in the archive")
        call(page, "toggleStory", [.string("4")])
        call(page, "toggleStory", [.string("3")])
        XCTAssertTrue(page.modal?.button?.contains("(2)") == true)
        XCTAssertEqual(page.modal?.onPrimary?(), true)
        await settle("both") { page.stories.count == before - 2 }
        XCTAssertEqual(server.requests("toggleStoryIsPostedToChatPage").map { $0.int("story_id") }, [4, 3])
        XCTAssertFalse(server.requests("toggleStoryIsPostedToChatPage").contains { $0.bool("is_posted_to_chat_page") })
        await settle("no selection") { page.modal?.button == "" }
    }

    func testPinningFromTheArchivePostsFirst() async {
        let page = await openList(archive: true)
        call(page, "storyAction", [.string("pin"), .string("2")])
        await settle("the pin") { page.pinned == [2] }
        XCTAssertEqual(server.requests("toggleStoryIsPostedToChatPage").first?.bool("is_posted_to_chat_page"), true)
        XCTAssertEqual(server.requests("setChatPinnedStories").first?.ints("story_ids"), [2])
        call(page, "storyAction", [.string("pin"), .string("2")])
        await settle("no pin") { page.pinned.isEmpty }
        XCTAssertEqual(server.requests("toggleStoryIsPostedToChatPage").count, 1)
    }

    func testDeletingAsksFirst() async {
        let page = await openList(archive: true)
        call(page, "storyAction", [.string("delete"), .string("2")])
        await answer("cancel")
        XCTAssertTrue(server.requests("deleteStory").isEmpty)
        call(page, "storyAction", [.string("delete"), .string("2")])
        await answer("ok")
        await settle("the end of it") { !page.stories.contains { $0.int("id") == 2 } }
        XCTAssertEqual(server.requests("deleteStory").map { $0.int("story_id") }, [2])
    }

    func testAlbum() async {
        let page = await openList(archive: false)
        await settle("the albums") { !server.requests("getChatStoryAlbums").isEmpty }
        await settle()
        for name in ["addStoryAlbumStories", "removeStoryAlbumStories"] {
            call(page, "storyAction", [.string("album"), .string("4"), .string("2")])
            await settle(name) { !server.requests(name).isEmpty }
            await settle()
            XCTAssertEqual(server.requests(name).map { $0.ints("story_ids") }, [[4]])
        }
    }

    // MARK: Albums

    private func field(_ value: Value?, _ name: String) -> Value? { if case let .record(record)? = value { return record[name] }; return nil }
    private func albumNames(_ page: StoryListPage) -> [String] { page.albums.map(\.title) }

    /// Types into the name prompt and presses its button.
    private func name(_ text: String) async {
        await settle("the prompt") { modals.top?.document == "stories.media.albumname" }
        modals.top?.view.runtime.set("name", .string(text))
        modals.top?.view.handle("primary")
        await settle("no prompt") { modals.top?.document != "stories.media.albumname" }
    }

    func testAlbumChipsAndTheirMenu() async throws {
        let page = await openList(archive: false)
        await settle("the albums") { page.albums.count == 2 }
        let kinds = field(page.albumsRecord(), "collections")?.asList?.compactMap { field($0, "kind")?.asString }
        XCTAssertEqual(kinds, ["all", "album", "album", "add"])
        let view = try XCTUnwrap(page.makeAlbumsView())
        view.frame = CGRect(x: 0, y: 0, width: 600, height: 40)
        view.updateNow()
        XCTAssertNotNil(view.element(id: "chip.1"))
        var asked: [String] = []
        modals.onMenu = { items, _ in asked = items.map(\.id) }
        view.handle("menu", [.int(1), .string("album")])
        XCTAssertEqual(asked.count, 4, "no link without a username, and a separator")
    }

    func testCreatingRenamingAndDeletingAnAlbum() async {
        let page = await openList(archive: false)
        await settle("the albums") { page.albums.count == 2 }
        call(page, "storyAction", [.string("new"), .string("4")])
        await name("  Sea  ")
        await settle("the new one") { page.album == 10 && page.stories.map { $0.int("id") } == [4] }
        XCTAssertEqual(server.requests("createStoryAlbum").first?.string("name"), "Sea")
        XCTAssertEqual(server.requests("createStoryAlbum").first?.ints("story_ids"), [4])
        call(page, "renameAlbum", [.int(10)])
        await name("Ocean")
        await settle("the name") { albumNames(page) == ["Trips", "Work", "Ocean"] }
        call(page, "deleteAlbum", [.int(10), .string("delete")])
        await settle("all stories") { page.album == -1 && page.stories.count > 1 }
        XCTAssertEqual(albumNames(page), ["Trips", "Work"])
        XCTAssertEqual(server.requests("deleteStoryAlbum").map { $0.int("story_album_id") }, [10])
    }

    func testDeletingAnAlbumAsksFirst() async throws {
        let page = await openList(archive: false)
        await settle("the albums") { page.albums.count == 2 }
        let view = try XCTUnwrap(page.makeAlbumsView())
        for button in ["cancel", "ok"] {
            view.handle("albumMenu", [.list([.string("delete"), .int(1)])])
            XCTAssertTrue(server.requests("deleteStoryAlbum").isEmpty)
            await answer(button)
        }
        await settle("it is gone") { albumNames(page) == ["Work"] }
        XCTAssertEqual(server.requests("deleteStoryAlbum").count, 1)
    }

    func testReorderingAlbums() async {
        let page = await openList(archive: false)
        await settle("the albums") { page.albums.count == 2 }
        call(page, "reorderAlbums", [.int(1), .int(2)])
        await settle("the order") { !server.requests("reorderStoryAlbums").isEmpty }
        XCTAssertEqual(server.requests("reorderStoryAlbums").first?.ints("story_album_ids"), [2, 1])
        XCTAssertEqual(albumNames(page), ["Work", "Trips"])
    }

    func testChoosingAnAlbumsStories() async {
        let page = await openList(archive: false)
        await settle("the albums") { page.albums.count == 2 }
        call(page, "selectAlbum", [.int(1)])
        await settle("its stories") { page.stories.map { $0.int("id") } == [4, 1] }
        XCTAssertEqual(page.modal?.onPrimary?(), true)
        await settle("the picker") { page.picker.map { field($0.record(), "items")?.asList?.isEmpty == false } == true }
        let items = field(modals.top?.view.runtime.value(of: "data"), "items")?.asList ?? []
        XCTAssertEqual(items.filter { field($0, "albumMember") == .bool(true) }.count, 2)
        XCTAssertTrue(items.allSatisfy { field($0, "id")?.asString?.hasPrefix("1000:") == true })
        for story in [3, 4, 5, 5] { XCTAssertEqual(page.picker?.toggle(story), true) }
        modals.top?.view.handle("primary")
        await settle("both changes") { page.stories.map { $0.int("id") } == [3, 1] }
        XCTAssertEqual(server.requests("addStoryAlbumStories").map { $0.ints("story_ids") }, [[3]])
        XCTAssertEqual(server.requests("removeStoryAlbumStories").map { $0.ints("story_ids") }, [[4]])
    }

    func testAChannelsStories() async {
        for owner in [false, true] {
            let group = account.store.chats[4001]?.raw.object("type")?.int("supergroup_id") ?? 0
            var channel = account.store.supergroups[group]?.fields ?? ["@type": "supergroup", "id": group]
            channel["status"] = owner ? ["@type": "chatMemberStatusCreator", "is_member": true] : ["@type": "chatMemberStatusMember"]
            account.store.apply(TDObject("updateSupergroup", ["supergroup": channel]))
            let page = StoryListPage(account: account, strings: .shared, modals: modals, poster: poster, tiles: tiles, chat: 4001, archive: false)
            page.open()
            await settle("the stories") { !page.stories.isEmpty && page.albums.count == 1 }
            XCTAssertEqual(page.canManage, owner)
            XCTAssertEqual(field(page.albumsRecord(), "collections")?.asList?.count, owner ? 3 : 2)
            call(page, "reorderAlbums", [.int(3), .int(3)])
            call(page, "deleteAlbum", [.int(3), .string("delete")])
            await settle()
            XCTAssertEqual(server.requests("deleteStoryAlbum").count, owner ? 1 : 0)
            page.modal?.finish(nil)
        }
        XCTAssertEqual(server.requests("getChatPostedToChatPageStories").first?.int("chat_id"), 4001)
    }

    // MARK: Viewers

    private func viewers(_ chat: Int64) async throws -> StoryViewersPage {
        let id = try XCTUnwrap(account.stories.active[chat]?.stories.last?.id)
        let item = try XCTUnwrap(account.stories.story(chat, id).flatMap(StoryItem.init))
        let page = StoryViewersPage(account: account, avatars: avatars, strings: .shared, modals: modals, poster: poster, tiles: tiles, story: item)
        page.open()
        await settle("the viewers") { page.pageRecord() != .null }
        return page
    }

    func testViewersOfYourStoryAndHidingOne() async throws {
        let page = try await viewers(1000)
        XCTAssertEqual(server.requests("getStoryInteractions").first?.bool("prefer_with_reaction"), true)
        XCTAssertTrue(server.requests("openStory").isEmpty)
        guard case let .record(record) = page.pageRecord(), case let .record(row)? = record["rows"]?.asList?.first else { return XCTFail("no rows") }
        let peer = row["peerId"]?.text ?? ""
        page.perform("updateViewer", [.string(peer), .string("hide"), .string("viewerUpdated")])
        await settle("the block") { !server.requests("setMessageSenderBlockList").isEmpty }
        XCTAssertEqual(server.requests("setMessageSenderBlockList")[0].object("block_list")?.type, "blockListStories")
    }

    func testViewersOfAChannelsStory() async throws {
        _ = try await viewers(4001)
        XCTAssertEqual(server.requests("getChatStoryInteractions").first?.int("story_poster_chat_id"), 4001)
        XCTAssertTrue(server.requests("getStoryInteractions").isEmpty)
    }

    // MARK: Editing

    func testCaptionKeepsItsFormattingWhereItIsAllowed() throws {
        func entity(_ at: Int, _ length: Int) -> [String: Any] { ["@type": "textEntity", "offset": at, "length": length, "type": ["@type": "textEntityTypeBold"]] }
        let story = try XCTUnwrap(StoryItem(TDObject("story", ["id": 7, "poster_chat_id": 1000, "caption": ["@type": "formattedText", "text": "one two", "entities": [entity(4, 3)]] as [String: Any]])))
        XCTAssertEqual(story.formattedCaption.runs, [TextRun(.bold, 4..<7)])
        let request = story.edited(caption: poster.allowed(story.formattedCaption))
        XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [])
        XCTAssertEqual(request.object("caption")?.objects("entities").count, 1)
        account.store.apply(TDObject("updateOption", ["name": "can_use_text_entities_in_story_caption", "value": ["@type": "optionValueBoolean", "value": false]]))
        XCTAssertEqual(poster.allowed(story.formattedCaption), FormattedText("one two"))
    }

    // MARK: The canvas

    func testAPictureNeverLeavesTheCanvas() throws {
        let tall = try XCTUnwrap(PhotoPicture(pixels: .init(repeating: 200, count: 90 * 320 * 4), width: 90, height: 320))
        var place = StoryPlace(tall)
        XCTAssertEqual(place.kept(tall.size), CGRect(x: 0, y: 80, width: 90, height: 160))
        place.move(0.5, 5, tall.size)
        XCTAssertEqual(place.kept(tall.size), CGRect(x: 0, y: 0, width: 90, height: 160))
        place.zoom(by: 2, at: CGPoint(x: 1, y: 0), tall.size)
        XCTAssertEqual(place.kept(tall.size), CGRect(x: 45, y: 0, width: 45, height: 80))
        place.zoom(by: 0.1, at: .zero, tall.size)
        XCTAssertEqual(place.zoom, 1)
        // A wide one is whole.
        let wide = try XCTUnwrap(PhotoPicture(pixels: .init(repeating: 200, count: 160 * 90 * 4), width: 160, height: 90))
        XCTAssertEqual(StoryPlace(wide).kept(wide.size).width, 160)
    }
}
