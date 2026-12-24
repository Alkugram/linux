@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// The emoji, sticker and GIF panel: where its popover stands and what its pages are given, against the demo's stand-in server.
final class PanelTests: XCTestCase {
    var server: FakeTDServer!
    var panel: Entertainment!

    func make(premium: Bool = true) {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("panel-\(UUID().uuidString)")
        let account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        DemoStickers.install(on: server, account: account, premium: premium)
        panel = Entertainment(account: account, strings: Strings(language: "en"), palette: Palette.builtIn("day")!, directory: directory)
        panel.sets.isReady = { true }
        account.store.apply(TDObject("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": "7"]]))
        account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": 7, "first_name": "Demo", "is_premium": premium] as [String: Any]]))
        XCTAssertEqual(panel.isPremium, premium)
    }
    override func tearDown() {
        for request in server?.requests ?? [] { XCTAssertEqual(TDSchema.shared?.problems(request) ?? ["no td_api.tl"], []) }
        server = nil
        panel = nil
    }
    func wait(_ what: String, _ done: @escaping () -> Bool) {
        let end = Date(timeIntervalSinceNow: 5)
        while !done(), Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        XCTAssertTrue(done(), what)
    }
    func record(_ value: Value?) -> LoomRecord? { if case let .record(r)? = value { return r }; return nil }
    func sections() -> [LoomRecord] { record(panel.emojiState())?["sections"]?.asList?.compactMap { record($0) } ?? [] }
    func set(_ id: Int64) -> TDObject { server.answer("getStickerSet")!(TDObject("getStickerSet", ["set_id": String(id)])) }

    /// The popover stands over the button, inside every window the app allows, and is as high as the window lets it.
    func testPopoverFrame() {
        for width in [380, 700, 900, 1112, 1280, 1600] as [CGFloat] {
            for height in [550, 600, 900] as [CGFloat] {
                let window = CGSize(width: width, height: height)
                let button = CGRect(x: width - 60, y: height - 50, width: 40, height: 40)
                let frame = Entertainment.popoverFrame(button: button, window: window)
                XCTAssertTrue(CGRect(origin: .zero, size: window).contains(frame), "\(window): \(frame)")
                XCTAssertEqual(frame.width, 350)
                XCTAssertEqual(frame.height, min(height - 250, 550))
                XCTAssertEqual(frame.maxY, button.minY - 17)
            }
        }
        XCTAssertEqual(Entertainment.popoverFrame(button: CGRect(x: 700, y: 850, width: 40, height: 40), window: CGSize(width: 1112, height: 900)).maxX, 745)
    }

    /// The column has the panel's glass from its host, the popover its own; for a message being edited the emoji stand alone.
    func testPlaces() {
        make()
        func shows(_ key: String) -> Bool { record(panel.emojiState())?[key]?.isTruthy == true }
        XCTAssertFalse(shows("showsGlassSurface"))
        panel.setPlace(.emojiAlone)
        XCTAssertTrue(shows("showsGlassSurface"))
        panel.setPlace(.popover)
        XCTAssertFalse(shows("showsGlassSurface"))
    }

    func testTabGoesRound() {
        make()
        panel.select("emoji")
        var seen: [String] = []
        for _ in 0..<3 { panel.selectNext(); seen.append(panel.tab) }
        XCTAssertEqual(Set(seen).count, 3)
        XCTAssertEqual(seen.last, "emoji")
    }

    /// The document asks for a category's stickers by its emoji: without them a category searched for nothing.
    func testStickerCategoriesCarryTheirEmoji() {
        make()
        var list: [Value] = []
        panel.loadStickerCategories { list = $0.asList ?? [] }
        wait("categories") { !list.isEmpty }
        for category in list.compactMap({ record($0) }) {
            XCTAssertFalse(category["identifiers"]?.asList?.isEmpty ?? true)
            XCTAssertNotNil(category["premium"])
        }
    }

    /// Emoji of packs are never locked one by one; without Premium the pack's header is, and the recent custom ones are left out.
    func testWithoutPremium() {
        make(premium: false)
        panel.recentCustom = [(id: DemoStickers.star, alt: "⭐️")]
        XCTAssertFalse(sections().contains { $0["id"]?.text == "recent_animated" })
        panel.sets.loadPacks()
        wait("packs") { !self.panel.sets.installed.isEmpty }
        let packs = sections().filter { $0["packId"]?.text.isEmpty == false }
        XCTAssertFalse(packs.isEmpty)
        for pack in packs {
            XCTAssertTrue(pack["lockedHeader"]?.isTruthy == true)
            XCTAssertTrue((pack["items"]?.asList ?? []).allSatisfy { self.record($0)?["locked"]?.isTruthy != true })
        }
    }

    /// Nothing of the panel is read before it is first shown.
    func testPacksWaitForThePanel() {
        make()
        panel.isWanted = false
        let libraries = Screens.declarations(Entertainment.libraryNames)
        panel.install(into: libraries)
        var loaded = 0
        panel.wanted { _ in loaded += 1 }
        panel.wanted { $0.sets.loadPacks() }
        panel.wanted { $0.loadStickers() }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(loaded, 0)
        XCTAssertFalse(server.requests.contains { $0.type == "getStickerSet" })
        panel.isWanted = true
        panel.isWanted = true
        XCTAssertEqual(loaded, 1)
        wait("packs") { !self.panel.sets.installed.isEmpty && !self.panel.stickerSets.isEmpty }
    }

    /// A chat's limits for its members are not its owner's or an administrator's; a channel's say nothing to who posts there.
    func testRestrictionsFollowTheUsersRights() {
        make()
        let store = panel.account.store
        func open(_ id: Int64, channel: Bool, _ status: [String: Any], _ allowed: [SendPermissions.Kind]) {
            var may: [String: Any] = ["@type": "chatPermissions"]
            for kind in SendPermissions.Kind.allCases { may[kind.rawValue] = allowed.contains(kind) }
            store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": id, "status": status] as [String: Any]]))
            store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": -id, "title": "T", "permissions": may,
                                                            "type": ["@type": "chatTypeSupergroup", "supergroup_id": id, "is_channel": channel] as [String: Any]] as [String: Any]]))
            panel.chatId = -id
        }
        let member: [String: Any] = ["@type": "chatMemberStatusMember"], owner: [String: Any] = ["@type": "chatMemberStatusCreator"]
        let admin: [String: Any] = ["@type": "chatMemberStatusAdministrator", "rights": ["@type": "chatAdministratorRights", "can_post_messages": true] as [String: Any]]
        for status in [owner, admin] {
            open(71, channel: true, status, [])
            XCTAssertTrue(panel.canSend)
            XCTAssertEqual(panel.restriction(), "")
            open(72, channel: false, status, [])
            XCTAssertTrue(panel.canSend)
            XCTAssertEqual(panel.restriction(), "")
        }
        open(71, channel: true, member, [.text])
        XCTAssertFalse(panel.canSend)
        open(72, channel: false, member, [])
        XCTAssertFalse(panel.canSend)
        open(72, channel: false, member, [.text])
        XCTAssertTrue(panel.canSend)
        XCTAssertFalse(panel.restriction().isEmpty)
        open(72, channel: false, member, [.text, .other])
        XCTAssertEqual(panel.restriction(), "")
    }

    /// The group's own pack comes first and open, once, under its own name.
    func testTheGroupsEmojiPack() {
        make(premium: false)
        panel.sets.loadPacks()
        wait("packs") { !self.panel.sets.installed.isEmpty }
        panel.groupEmoji = set(9011)
        let packs = sections().filter { $0["packId"]?.text.isEmpty == false }
        XCTAssertEqual(packs.first?["packId"]?.text, "9011")
        XCTAssertEqual(packs.first?["groupEmojiPack"]?.isTruthy, true)
        XCTAssertEqual(packs.first?["collapsible"]?.isTruthy, false)
        XCTAssertEqual(packs.filter { $0["packId"]?.text == "9011" }.count, 1)
        let tabs = record(panel.emojiState())?["installedTabs"]?.asList?.compactMap { record($0) } ?? []
        XCTAssertEqual(tabs.first?["id"]?.text, "9011")
        XCTAssertEqual(tabs.first?["badge"]?.text, "")
    }

    func testTheGroupsStickers() {
        make()
        panel.groupStickers = set(9003)
        let group = record(record(panel.packsRecord())?["group"])
        XCTAssertEqual(group?["packId"]?.text, "9003")
        XCTAssertEqual(record(group?["items"])?["regular"]?.asList?.count, 9)
    }

    /// A typed search finds packs by name too, those not added with Add.
    func testSearchFindsPacks() {
        make()
        panel.searchEmoji("paper", category: "")
        wait("the pack") { !self.panel.packSearch.isEmpty }
        let pack = sections().first { $0["packId"]?.text == "9014" }
        XCTAssertEqual(pack?["actionKind"]?.text, "add")
        XCTAssertEqual(pack?["title"]?.text, "Paper Stars")
        panel.searchEmoji("", category: "")
        XCTAssertTrue(panel.packSearch.isEmpty)
    }

    /// A set's own thumbnail is its tab's picture, tinted when its emoji are.
    func testThumbnails() {
        let plain = TDObject("stickerSet", ["id": "5"])
        XCTAssertNil(StickerSets.ownThumbnail(plain))
        let own = StickerSets.ownThumbnail(TDObject("stickerSet", ["id": "5", "needs_repainting": true, "thumbnail": [
            "@type": "thumbnail", "format": ["@type": "thumbnailFormatTgs"], "width": 100, "height": 100, "file": ["@type": "file", "id": 77],
        ] as [String: Any]]))
        XCTAssertEqual(own?.object("format")?.type, "stickerFormatTgs")
        XCTAssertEqual(own?.object("sticker")?.int("id"), 77)
        XCTAssertEqual(own?.object("full_type")?.bool("needs_repainting"), true)
    }
}
