@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Sticker sets, favourites, recents and GIFs against the demo's stand-in server; everything asked of TDLib is checked
/// against its schema.
final class StickersTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var panel: Entertainment!

    override func setUp() {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stickers-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        DemoStickers.install(on: server, account: account, premium: true)
        panel = Entertainment(account: account, strings: Strings(language: "en"), palette: Palette.builtIn("day")!, directory: directory)
        panel.sets.isReady = { true }
    }

    override func tearDown() {
        for request in server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? ["no td_api.tl"], []) }
    }

    /// Runs the main queue until `done` holds.
    func wait(_ what: String, _ done: @escaping () -> Bool) {
        let end = Date(timeIntervalSinceNow: 5)
        while !done(), Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        XCTAssertTrue(done(), what)
    }
    func record(_ value: Value) -> LoomRecord? { if case let .record(r) = value { return r }; return nil }
    func requests(_ type: String) -> [TDObject] { server.requests.filter { $0.type == type } }

    /// Sets are asked for together, but keep the order asked for; one that is missing leaves no gap.
    func testSetsLoadedTogetherKeepTheirOrder() async throws {
        let client = account.client
        var ids: [Int64] = []
        for kind in [StickerSets.Kind.regular, .emoji] {
            let list = try await client.request(TDObject("getInstalledStickerSets", ["sticker_type": kind.td]))
            ids += list.objects("sets").compactMap { $0.int("id") }
        }
        XCTAssertGreaterThan(ids.count, 1)
        let asked = [ids.last!, 987_654_321] + ids.dropLast()
        let loaded = await StickerSets.sets(asked, client)
        XCTAssertEqual(loaded.compactMap { $0.int("id") }, [ids.last!] + ids.dropLast())
    }

    func testMovingASet() {
        let list = [1, 2, 3, 4].map { TDObject("stickerSetInfo", ["id": String($0)]) }
        func ids(_ list: [TDObject]?) -> [Int64]? { list?.compactMap { $0.int("id") } }
        XCTAssertEqual(ids(StickerSets.moved(list, id: 1, beside: 3, after: true)), [2, 3, 1, 4])
        XCTAssertEqual(ids(StickerSets.moved(list, id: 4, beside: 1, after: false)), [4, 1, 2, 3])
        XCTAssertNil(StickerSets.moved(list, id: 1, beside: 1, after: true))
        XCTAssertNil(StickerSets.moved(list, id: 1, beside: 9, after: true))
    }

    func testChangesFitTDLib() throws {
        let sticker = TDObject("sticker", ["sticker": ["@type": "file", "id": 31_050]]), gif = TDObject("animation", ["animation": ["@type": "file", "id": 32_000]])
        var done = 0
        let count: StickerSets.Done = { _ in done += 1 }
        panel.sets.install(9003, count)
        panel.sets.archive(9003, count)
        panel.sets.remove(9003, count)
        panel.sets.reorder(.regular, [9002, 9001], count)
        panel.sets.addFavorite(sticker, count)
        panel.sets.removeFavorite(sticker, count)
        panel.sets.removeRecent(sticker, count)
        panel.sets.clearRecent(count)
        panel.sets.saveGif(gif, count)
        panel.sets.removeGif(gif, count)
        wait("ten answers") { done == 10 }
        let changes = requests("changeStickerSet").map { [$0.bool("is_installed"), $0.bool("is_archived")] }
        XCTAssertEqual(changes, [[true, false], [false, true], [false, false]])
    }

    func testAnErrorIsReported() {
        var message: String?
        panel.sets.onError = { message = $0 }
        panel.sets.install(1)
        wait("the error") { message != nil }
        XCTAssertEqual(message, "STICKERSET_INVALID")
    }

    /// @gif sees what is asked of it, so nothing goes to it but what was typed in the search field.
    func testOnlyATypedSearchAsksTheGifBot() {
        var answers = 0
        panel.searchGifs(key: "search", "", offset: "") { ids, _ in answers += 1; XCTAssertTrue(ids.isEmpty) }
        panel.searchGifs(key: "trending", "", offset: "") { ids, _ in answers += 1; XCTAssertTrue(ids.isEmpty) }
        panel.searchGifs(key: "emoji.😀", "😀", offset: "") { ids, _ in answers += 1; XCTAssertTrue(ids.isEmpty) }
        XCTAssertEqual(answers, 3)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        XCTAssertTrue(requests("getInlineQueryResults").isEmpty)
        XCTAssertTrue(requests("searchPublicChat").isEmpty)

        // Of two searches in a row only the last one is asked.
        var found = 0
        panel.searchGifs(key: "search", "ca", offset: "") { _, _ in XCTFail("the older search") }
        panel.searchGifs(key: "search", "cat", offset: "") { ids, _ in found = ids.count }
        wait("GIFs") { found == 5 }
        XCTAssertEqual(requests("getInlineQueryResults").compactMap { $0.string("query") }, ["cat"])
    }

    func testStickerSearch() {
        var last: LoomRecord?
        panel.searchStickers("shapes", category: "") { last = self.record($0) }
        wait("sets from the server") { last?["remoteReady"]?.isTruthy == true && last?["relatedFinal"]?.isTruthy == true }
        let titles = last?["found"]?.asList?.compactMap { self.record($0)?["title"]?.text } ?? []
        XCTAssertTrue(titles.contains("Warm Shapes"), "\(titles)")
        XCTAssertEqual(last?["entryCount"]?.asInt, titles.count)
    }

    func testASetsWindowNameOrId() {
        XCTAssertNotEqual(StickerSetWindow.Source.id(9001), .name("9001"))
        XCTAssertTrue(StickerSetWindow.isPremium(TDObject("sticker", ["full_type": ["@type": "stickerFullTypeRegular", "premium_animation": ["@type": "file", "id": 1]]])))
        XCTAssertFalse(StickerSetWindow.isPremium(TDObject("sticker", ["full_type": ["@type": "stickerFullTypeRegular"]])))
    }

    func testDynamicOrderOption() {
        var options = SendOptions()
        options.reordersSets = true
        let request = options.message(Account.stickerContent(TDObject("sticker", ["sticker": ["@type": "file", "id": 5], "emoji": "⭐️"])), to: 7)
        XCTAssertEqual(request.object("options")?.bool("update_order_of_installed_sticker_sets"), true)
        XCTAssertEqual(TDSchema.shared?.problems(request), [])
        XCTAssertNil(SendOptions().message(["@type": "inputMessageText"], to: 7).object("options"))
    }

    /// The Settings pages through the Mac's own documents: reordering, removing, the archive, emoji packs.
    @MainActor
    func testSettingsPages() throws {
        let page = StickerSettings(sets: panel.sets, settings: LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("s-\(UUID().uuidString).json")))
        let libraries = Screens.declarations(SettingsPages.libraries)
        page.install(into: libraries)
        let ui = SettingsUILibrary()
        ui.onConfirm = { _, _, _, _, yes in yes() }
        ui.install(into: libraries)
        let theme = AppTheme(palette: Palette.builtIn("day")!, scale: 1).loomTheme
        func open(_ name: String) throws -> LoomView {
            var context = LoomUIContext(theme: theme, localize: { Strings.shared($0) })
            context.libraries = libraries
            let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: theme, environment: AppEnvironment(strings: Strings.shared),
                                frame: CGRect(x: 0, y: 0, width: 600, height: 800), native: context, trust: .app)
            view.install(libraries: libraries)
            return view
        }
        func ids(_ request: TDObject?) -> [String] { (request?.fields["sticker_set_ids"] as? [Any] ?? []).map { "\($0)" } }

        let main = try open("stickers.installed")
        wait("the installed sets") { main.element(id: "pack-9002") != nil }
        XCTAssertTrue(main.handle("reorder", [.int(0), .int(1)]))
        wait("the new order") { !self.requests("reorderInstalledStickerSets").isEmpty }
        XCTAssertEqual(ids(requests("reorderInstalledStickerSets").last), ["9002", "9001"])
        XCTAssertTrue(main.handle("removePack", [.string("9002")]))
        wait("the set archived") { self.requests("changeStickerSet").last?.bool("is_archived") == true }
        wait("its row gone") { main.updateNow(); return main.element(id: "pack-9002") == nil }

        let archive = try open("stickers.archived")
        wait("the archive") { archive.updateNow(); return archive.runtime.value(of: "archive").map { !$0.isNull } == true }
        XCTAssertTrue(archive.handle("removePack", [.string("9004")]))
        wait("a set removed for good") { self.requests("changeStickerSet").last.map { $0.int("set_id") == 9004 && !$0.bool("is_archived") && !$0.bool("is_installed") } == true }

        page.setQuick("👍")
        page.setQuick("custom:7001001")
        XCTAssertEqual(requests("setDefaultReactionType").compactMap { $0.object("reaction_type")?.type }, ["reactionTypeEmoji", "reactionTypeCustomEmoji"])
        XCTAssertEqual(page.quick, "custom:7001001")
    }

    func testKeptSetsForgetWhereTheirFilesLie() {
        let file: [String: Any] = ["@type": "file", "id": 7, "size": 100, "local": ["path": "/a"], "remote": ["id": "long"]]
        let set = StickerSets.light(TDObject("stickerSet", ["id": "1", "title": "Pack", "stickers": [
            ["@type": "sticker", "emoji": "🙂", "sticker": file, "thumbnail": ["@type": "thumbnail", "width": 128, "file": file]] as [String: Any]]]))
        XCTAssertEqual(set.string("title"), "Pack")
        let sticker = set.objects("stickers")[0]
        XCTAssertEqual(sticker.string("emoji"), "🙂")
        for kept in [sticker.object("sticker"), sticker.object("thumbnail")?.object("file")] {
            XCTAssertEqual(kept?.int("id"), 7)
            XCTAssertEqual(kept?.object("local")?.string("path"), "/a")
            XCTAssertNil(kept?.object("remote"))
        }
        XCTAssertEqual(sticker.object("thumbnail")?.int("width"), 128)
    }
}
