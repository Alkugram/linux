@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient
import XCTest

/// What a gift's place shows from the moment it appears: its outline, then the gift; never an emoji of the font.
final class GiftPictureTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var emoji: CustomEmoji!

    override func setUp() {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("gifts-\(UUID().uuidString)"), testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        StickerFrames.forgetFirsts()
        emoji = CustomEmoji(account: account, palette: Palette.builtIn("day")!)
        emoji.animates = { true }
    }

    override func tearDown() {
        DemoStickers.slow = nil
        for request in server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? ["no td_api.tl"], []) }
    }

    private func wait(_ what: String, _ done: @escaping () -> Bool) {
        let end = Date(timeIntervalSinceNow: 5)
        while !done(), Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        XCTAssertTrue(done(), what)
    }

    /// Every state the layer goes through until `last`.
    private func states(_ layer: StickerLayer, until last: String) -> [String] {
        var seen = [layer.shows]
        wait(last) {
            if seen.last != layer.shows { seen.append(layer.shows) }
            return layer.shows == last
        }
        return seen
    }

    private func gift(slow: Double?, _ index: Int = 6) throws -> TDObject {
        DemoStickers.slow = slow
        DemoStickers.install(on: server, account: account, premium: true)
        return TDObject(try XCTUnwrap(DemoStickers.sample(index)))
    }

    private func layer(_ name: String, side: CGFloat = 80) -> StickerLayer {
        let layer = emoji.makeLayer()
        layer.setPlayable(true)
        layer.show(name, size: CGSize(width: side, height: side), scale: 2, tint: nil)
        return layer
    }

    func testAGiftsPlaceShowsItsOutlineAndThenTheGift() throws {
        for (name, play) in [("giftSticker:p1", StickerPlay.first), ("starGiftNft:model", .loop), ("giftPreview:sticker", .once)] {
            emoji.register(name, try gift(slow: 0.15), play: play, isGift: true)
            StickerFrames.forgetFirsts()
            let layer = layer(name)
            XCTAssertEqual(states(layer, until: "picture"), ["outline", "picture"], name)
            XCTAssertNil(layer.layer.sublayers?.first, "a gift's outline goes at once")
            emoji = CustomEmoji(account: account, palette: Palette.builtIn("day")!)
            emoji.animates = { true }
        }
    }

    func testAMessagesGiftAndACustomEmojiToo() throws {
        emoji.register("giftSticker:m1:2", try gift(slow: 0.15), play: .chat)
        XCTAssertEqual(states(layer("giftSticker:m1:2", side: 120), until: "picture"), ["outline", "picture"])
        // Found by its id first: its place is empty until TDLib has told of it.
        let status = layer("peerStatus:\(DemoStickers.star)", side: 16)
        XCTAssertEqual(states(status, until: "picture").filter { !$0.isEmpty }, ["outline", "picture"])
    }

    func testTheOutlineIsTheStickersOwn() throws {
        let outline = try XCTUnwrap(StickerOutline(DemoStickers.outline(3)))
        let picture = try XCTUnwrap(StickerOutline.picture(outline, size: CGSize(width: 64, height: 64), box: CGSize(width: 512, height: 512), scale: 1, radius: 10, color: .black))
        XCTAssertEqual(picture.width, 64)
        XCTAssertNil(StickerOutline(TDObject("error", ["code": 404])))
        XCTAssertNil(StickerOutline(TDObject("outline", ["paths": [Any]()])))
    }

    // The emoji panel's column opened: the chat's emoji became known, or got another size, and were gone until their first frame.
    func testAnEmojiStaysUntilItsNextPicture() throws {
        let id = DemoStickers.star
        let shown = layer(CustomEmoji.media(id, alt: "⭐"), side: 40)
        wait("nobody knows the sticker: the font's") { shown.shows == "glyph" }
        _ = try gift(slow: 0.15)
        var isEmpty = false
        func follow(_ what: String, _ done: @escaping () -> Bool) { wait(what) { if shown.layer.contents == nil { isEmpty = true }; return done() } }
        emoji.adopt(try XCTUnwrap(server.answer(TDObject("getCustomEmojiStickers", ["custom_emoji_ids": [String(id)]]))).objects("stickers"))
        XCTAssertNotNil(shown.layer.contents)
        follow("its own") { shown.shows == "picture" }
        XCTAssertNil(shown.layer.sublayers?.first, "no outline over a picture")
        let before = shown.layer.contents as AnyObject?
        shown.show(shown.name, size: CGSize(width: 60, height: 60), scale: 2, tint: nil)
        XCTAssertTrue(shown.layer.contents as AnyObject? === before)
        follow("the larger one") { shown.layer.contents as AnyObject? !== before }
        XCTAssertFalse(isEmpty)
        // Another emoji in the same place does not start with this one.
        shown.show("customEmoji:1", size: CGSize(width: 60, height: 60), scale: 2, tint: nil)
        XCTAssertFalse(shown.layer.contents as AnyObject? === before)
    }

    func testAPageOpenedAgainStartsWithTheGift() throws {
        emoji.register("giftSticker:p1", try gift(slow: nil), play: .first, isGift: true)
        _ = states(layer("giftSticker:p1"), until: "picture")
        XCTAssertEqual(layer("giftSticker:p1").shows, "picture")
    }

    func testAnEmojiWithoutAStickerIsDrawnByTheFont() throws {
        _ = try gift(slow: nil)
        let layer = emoji.makeLayer()
        layer.show("customEmoji:" + CustomEmoji.name(99, alt: "👍"), size: CGSize(width: 20, height: 20), scale: 2, tint: nil)
        XCTAssertEqual(states(layer, until: "glyph"), ["", "glyph"])
    }

    /// A card's gift stands still, a preview's plays once, a collectible's window goes on.
    func testHowGiftsPlay() throws {
        let sticker = try gift(slow: nil)
        let path = try XCTUnwrap(sticker.object("sticker")?.object("local")?.string("path"))
        func frames(_ play: StickerPlay) -> StickerFrames { StickerFrames.shared(.init(path: path, width: 60, height: 60, tint: nil, play: play)) }
        for (play, stops) in [(StickerPlay.first, 0.5), (.last, 0.5), (.once, 3), (.loop, nil as Double?)] {
            let frames = frames(play)
            var pictures = 0
            frames.add(self) { _ in pictures += 1 }
            frames.play(self, true)
            wait("a picture") { frames.image != nil }
            if stops != nil {
                wait("\(play) stops") { frames.still }
                if play != .once { XCTAssertEqual(pictures, 1, "\(play)") } else { XCTAssertGreaterThan(pictures, 10) }
                XCTAssertFalse(MediaClock.shared.moves(frames))
            } else {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.5))
                XCTAssertFalse(frames.still)
                XCTAssertTrue(MediaClock.shared.moves(frames))
            }
            frames.remove(self)
            XCTAssertFalse(MediaClock.shared.moves(frames))
        }
    }

    /// Numbers printed by the Mac's UniqueGiftBackgroundGeometry.
    func testABackdropsSymbolsStandWhereTheMacsDo() {
        func check(_ backdrop: GiftBackdrop, _ marks: [(Int, Double, Double, Double)], ellipse: [Double], half: (Double, Double, Double), line: UInt = #line) {
            for (glyphs, marks, alpha) in [(backdrop.glyphs(), marks, 1), (backdrop.glyphs(0.5), [(29, half.0, half.1, marks[2].3)], half.2)] {
                XCTAssertEqual(glyphs.count, 30)
                for (i, x, y, side) in marks {
                    XCTAssertEqual(glyphs[i].x, x, accuracy: 0.001, line: line); XCTAssertEqual(glyphs[i].y, y, accuracy: 0.001, line: line)
                    XCTAssertEqual(glyphs[i].side, side, line: line); XCTAssertEqual(glyphs[i].alpha, alpha, accuracy: 0.0001, line: line)
                }
            }
            let e = backdrop.ellipse
            for (a, b) in zip([e.x, e.y, e.rx, e.ry], ellipse) { XCTAssertEqual(a, b, accuracy: 0.001, line: line) }
        }
        check(GiftBackdrop(.item, width: 114, height: 132, centerY: 65, radius: 16), [(0, 47, 11.8, 20), (7, 109, 57, 16), (29, -47.6092, 0.8, 18)], ellipse: [57, 65, 66, 67], half: (1.06347, 28.90118, 0.3782925))
        check(GiftBackdrop(.message, width: 212, height: 260, centerY: 98, radius: 20), [(0, 94, 14, 24), (7, 196, 88, 20), (29, -64.34867, -5, 22)], ellipse: [106, 98, 130, 162], half: (23.9513, 45.98002, 0.3782925))
        check(GiftBackdrop(.header, width: 340, height: 255, centerY: 96), [(0, 158, 12, 24), (7, 260, 86, 20), (29, -0.34867, -7, 22)], ellipse: [170, 96, 150, 204], half: (87.9513, 43.98002, 0.3782925))
    }

    /// The light in the middle, the edge's colour outside, symbols only once theirs is here, no square corners.
    func testABackdropIsDrawnBeforeItsSymbol() throws {
        func pixels(_ glyph: [UInt8]?) throws -> [UInt8] {
            let canvas = try XCTUnwrap(Canvas(width: 114, height: 132))
            GiftBackdrop(.item, width: 114, height: 132, centerY: 65, radius: 16).draw(canvas, scale: 1, center: RGBA(hex: 0xff0000), edge: RGBA(hex: 0x0000ff), pattern: RGBA(hex: 0x00ff00), glyph: glyph)
            return canvas.pixels()
        }
        func at(_ pixels: [UInt8], _ x: Int, _ y: Int) -> [UInt8] { Array(pixels[((y * 114 + x) * 4)..<((y * 114 + x) * 4 + 4)]) }
        let bare = try pixels(nil), side = GiftBackdrop.glyphSide, full = try pixels([UInt8](repeating: 255, count: side * side * 4))
        XCTAssertEqual(at(bare, 0, 0)[3], 0)
        XCTAssertGreaterThan(at(bare, 57, 65)[2], 245)
        XCTAssertGreaterThan(at(bare, 1, 100)[0], 220)
        XCTAssertEqual(at(bare, 57, 21)[1], 0)
        XCTAssertGreaterThan(at(full, 57, 21)[1], 35)
        XCTAssertEqual(at(full, 57, 65), at(bare, 57, 65), "nothing under the gift")
    }

    /// A price's stars: thirty of them live at a time (twenty a second, a second and a half each), clear at both ends.
    func testThePricesStarsComeAndGo() throws {
        let film = GiftPriceSparkles.Film(CGSize(width: 60, height: 40), 1)
        XCTAssertEqual(film.sparks.count, 80)
        XCTAssertEqual([-0.1, 0, 0.5, 1, 1.1].map(GiftPriceSparkles.Film.alpha), [0, 0, 1, 0, 0])
        for time in [0.0, 1.7, 3.9] {
            let living = film.sparks.filter { (time - $0.born + 4).truncatingRemainder(dividingBy: 4) <= 1.5 }.count
            XCTAssertEqual(Double(living), 30, accuracy: 1)
        }
        XCTAssertNotNil(film.picture(0))
    }

    /// An upgrade's window goes from one backdrop to the next through pictures between them.
    func testOneBackdropTurnsIntoTheNext() throws {
        let art = GiftArt(emoji: emoji, icons: IconStore(palette: Palette.builtIn("day")!, scale: 1), scale: 1)
        func name(_ i: Int) -> String {
            art.backdrop(TDObject(["@type": "upgradedGift", "id": "fade\(i)", "backdrop": ["@type": "upgradedGiftBackdrop", "id": i, "colors": ["@type": "upgradedGiftBackdropColors", "center_color": i * 0xc80000, "edge_color": i * 0xc80000, "symbol_color": 0, "text_color": 0] as [String: Any]] as [String: Any]]), .header, width: 40, height: 30, centerY: 10)
        }
        func red(_ image: LoomCGImage?) -> Int {
            guard let data = image?.dataProvider?.data, data.count > 2 else { return -1 }
            return Int([UInt8](data)[2])
        }
        let source = FadingBackdrops(art, nil) { true }
        var seen: [Int] = [], request: LoomImageRequest?
        func show(_ i: Int) { request = source.loadImage(name(i), size: CGSize(width: 40, height: 30), scale: 1) { image, _ in seen.append(red(image)) } }
        show(0)
        XCTAssertEqual(seen, [0])
        show(1)
        wait("the next") { seen.last == 200 }
        XCTAssertEqual(seen, seen.sorted())
        XCTAssertTrue(seen.contains { $0 > 20 && $0 < 180 }, "\(seen)")
        XCTAssertNotNil(request)
    }

    /// A window that takes long to draw leaves the main queue its turn: a pass of the loop serves a timer that is due or the
    /// queue, and after such a drawing the clock is always due.
    func testSlowDrawingDoesNotHoldUpTheRest() {
        let clock = MediaClock(), owner = NSObject()
        var ticks = 0, passes = 0
        clock.add(owner) { _ in ticks += 1 }
        defer { clock.remove(owner) }
        for _ in 0..<8 {
            var ran = false
            DispatchQueue.main.async { ran = true }
            let first = passes
            while !ran, passes < first + 40 { usleep(30_000); RunLoop.main.run(mode: .default, before: Date()); passes += 1 }
            XCTAssertLessThanOrEqual(passes - first, 4)
        }
        for _ in 0..<20 { usleep(30_000); RunLoop.main.run(mode: .default, before: Date()) }
        XCTAssertGreaterThan(ticks, 8)
    }
}
