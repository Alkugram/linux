@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Making stickers against the demo's own sets: every request is checked against TDLib's schema (SecurityTestCase).
@MainActor
final class StickerMakerTests: SecurityTestCase {
    var maker: StickerMaker!
    var window: StickerSetWindow!

    override func setUp() async throws {
        try await super.setUp()
        DemoStickers.install(on: server, account: account, premium: true)
        let sets = StickerSets(account: account, customEmoji: CustomEmoji(account: account, palette: Palette.builtIn("day")!))
        sets.isReady = { true }
        maker = StickerMaker(sets: sets, modals: modals, strings: Strings(language: "en"))
        window = StickerSetWindow(sets: sets, modals: modals, strings: Strings(language: "en"), isPremium: { true })
        window.maker = maker
    }

    /// Left half red, right half clear.
    private func picture(_ w: Int, _ h: Int) -> PhotoPicture {
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w / 2 { let at = (y * w + x) * 4; pixels[at + 2] = 255; pixels[at + 3] = 255 } }
        return PhotoPicture(pixels: pixels, width: w, height: h)!
    }

    func testAStickerIsAWebPThatFitsTelegram() throws {
        XCTAssertTrue(StickerMaker.size(1000, 500) == (512, 256))
        XCTAssertTrue(StickerMaker.size(10, 20) == (256, 512))
        XCTAssertTrue(StickerMaker.size(5000, 1) == (512, 1))
        for (w, h) in [(1000, 500), (100, 50)] {
            let made = try StickerMaker.write(picture(w, h), PhotoEdit())
            defer { StickerMaker.discard(made.path) }
            XCTAssertEqual([made.width, made.height], [512, 256])
            let data = try Data(contentsOf: URL(fileURLWithPath: made.path))
            XCTAssertEqual(data.prefix(4), Data("RIFF".utf8))
            XCTAssertEqual(data[8..<12], Data("WEBP".utf8))
            let back = try XCTUnwrap(OutgoingFile.editable(made.path))
            func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(back.pixels[(y * back.width + x) * 4..<(y * back.width + x) * 4 + 4]) }
            XCTAssertGreaterThan(pixel(100, 100)[2], 230)
            XCTAssertEqual(pixel(100, 100)[3], 255)
            XCTAssertEqual(pixel(400, 100)[3], 0)
        }
    }

    private func created(_ title: String = "Mine", _ name: String = "mine_set") async throws -> Int64 {
        let made = try StickerMaker.write(picture(200, 200), PhotoEdit())
        var opened: Int64?
        maker.openSet = { opened = $0 }
        async let done = maker.newSet(made)
        await settle("the form") { self.modals.top != nil }
        modals.top?.view.runtime.set("t0", .string(title))
        modals.top?.view.runtime.set("t1", .string(name))
        modals.primary(modals.top!)
        await settle("the set") { opened != nil }
        let ok = await done
        XCTAssertTrue(ok)
        return try XCTUnwrap(opened)
    }

    func testANewSetTakesANameAndALink() async throws {
        _ = try await created()
        let request = try XCTUnwrap(server.requests("createNewStickerSet").first)
        XCTAssertEqual(request.string("name"), "mine_set")
        XCTAssertEqual(request.objects("stickers").first?.string("emojis"), StickerMaker.defaultEmoji)
        let own = await maker.owned()
        XCTAssertEqual(own.map { $0.string("title") }, ["Mine"])

        // The same link again is refused in the form.
        let made = try StickerMaker.write(picture(20, 20), PhotoEdit())
        async let again = maker.newSet(made)
        await settle("the form") { self.modals.top != nil }
        modals.top?.view.runtime.set("t0", .string("Other"))
        modals.top?.view.runtime.set("t1", .string("mine_set"))
        modals.primary(modals.top!)
        await settle("the refusal") { self.modals.top.map { self.text($0.view).contains("taken") } == true }
        XCTAssertEqual(server.requests("createNewStickerSet").count, 1)
        modals.cancel(modals.top!)
        let ok = await again
        XCTAssertFalse(ok)
    }

    func testTheWindowOfAnOwnSetAddsReplacesMovesAndDeletes() async throws {
        let id = try await created()
        let shapes = try await account.client.request(TDObject("getStickerSet", ["set_id": "9001"])).objects("stickers")
        func own() async throws -> TDObject { try await account.client.request(TDObject("getStickerSet", ["set_id": String(id)])) }
        window.pickSticker = { $0(shapes[1]) }
        window.open([.id(id)])
        await settle("the window") { self.modals.top != nil }
        let view = try XCTUnwrap(modals.top).view
        view.handle("addSticker", [.string("existing")])
        await settle("the sticker") { !self.server.requests("addStickerToSet").isEmpty }
        var set = try await own()
        XCTAssertEqual(set.objects("stickers").count, 2)

        func file(_ sticker: TDObject) -> Value { .string(String(sticker.object("sticker")?.int("id") ?? 0)) }
        let pack = Value.record(["id": .string(String(id))])
        view.runtime.set("editing", .bool(true))
        await settle("both stickers") { if case let .list(l)? = view.runtime.value(of: "packs"), case let .record(p)? = l.first { return p["files"]?.asList?.count == 2 }; return false }
        view.handle("dragSticker", [pack, .record(["id": file(set.objects("stickers")[1])]), .double(-70), .double(0), .bool(true)])
        await settle("the move") { !self.server.requests("setStickerPositionInSet").isEmpty }
        XCTAssertEqual(server.requests("setStickerPositionInSet").first?.int("position"), 0)
        set = try await own()
        XCTAssertEqual(set.objects("stickers").first?.string("emoji"), shapes[1].string("emoji"))

        view.runtime.set("selectedPack", pack)
        view.runtime.set("selectedFile", .record(["id": file(set.objects("stickers")[1])]))
        view.handle("stickerAction", [.string("delete")])
        await settle("the deletion") { !self.server.requests("removeStickerFromSet").isEmpty }
        set = try await own()
        XCTAssertEqual(set.objects("stickers").count, 1)

        // The whole set goes only after a yes.
        view.handle("packAction", [.string("delete")])
        await settle("the question") { self.modals.top?.view !== view }
        XCTAssertTrue(server.requests("deleteStickerSet").isEmpty)
        modals.top?.view.handle("pick", [.string("ok")])
        await settle("no set") { !self.server.requests("deleteStickerSet").isEmpty }
        let left = await maker.owned()
        XCTAssertTrue(left.isEmpty)
    }

    func testReplacingKeepsThePlace() async throws {
        let id = try await created()
        let set = try await account.client.request(TDObject("getStickerSet", ["set_id": String(id)]))
        let made = try StickerMaker.write(picture(64, 32), PhotoEdit())
        var done: Bool?
        maker.add(made.newSticker, to: "mine_set", replacing: set.objects("stickers")[0]) { done = $0 }
        await settle("the answer") { done != nil }
        XCTAssertEqual(done, true)
        XCTAssertEqual(server.requests("replaceStickerInSet").count, 1)
    }

    func testDoneOffersWhereTheStickerGoes() async throws {
        var sent: [[String: Any]] = []
        maker.canSend = { true }
        maker.send = { sent.append($0) }
        maker.openEmoji = { _, _, insert in insert("🎉"); insert("🎉"); insert("⭐️") }
        maker.show(try StickerMaker.write(picture(64, 32), PhotoEdit()), emojis: [], chooses: true) { _ in }
        let view = try XCTUnwrap(modals.top).view
        view.handle("emoji")
        view.onEmit?("emoji", [])
        view.onEmit?("removeEmoji", [.string("🎉")])
        view.handle("destination", [.string("send")])
        XCTAssertNil(modals.top)
        let content = TDObject(try XCTUnwrap(sent.first))
        XCTAssertEqual(content.string("emoji"), "⭐️")
        XCTAssertEqual(TDSchema.shared?.problems(TDObject("sendMessage", ["chat_id": 1, "input_message_content": content.fields])), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: content.object("sticker")?.object("sticker")?.string("path") ?? ""))
    }
}
