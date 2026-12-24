@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import TDClient
import XCTest

/// The QR studio: every look still reads, with the repository's own reader, and the chosen one is kept.
@MainActor
final class QRStudioTests: SecurityTestCase {
    static let backdrops: [QRPalette] = [
        .fallback, .init(backdrop: 1, center: 0x60b195, edge: 0x46abb4, pattern: 0x1f7b7b, text: 0xd7f5f0), .init(backdrop: 2, center: 0xe7a75a, edge: 0xc5714b, pattern: 0x93441f, text: 0xffe5cf),
        .init(backdrop: 3, center: 0xb789e4, edge: 0x8a5abc, pattern: 0x54307e, text: 0xeeddff), .init(backdrop: 4, center: 0xaeb85a, edge: 0x519341, pattern: 0x2a6120, text: 0xecf5c6),
        // The lightest there can be.
        .init(backdrop: 5, center: 0xffffff, edge: 0xfff9d0, pattern: 0xffffff, text: 0xffffff),
    ]
    private func dot(_ color: UInt32) throws -> Bitmap {
        let c = RGBA(hex: color), side = 60
        return try XCTUnwrap(Bitmap(bgra: [UInt8]((0..<side * side).flatMap { _ in [UInt8(c.b * 255), UInt8(c.g * 255), UInt8(c.r * 255), 255] }), width: side, height: side, stride: side * 4))
    }
    private func looks() throws -> [(String, QRStudioArt.Backdrop)] {
        var out: [(String, QRStudioArt.Backdrop)] = Self.backdrops.map { ("backdrop \($0.id)", .color($0)) }
        out += [[0xffffff], [0xfff6bf, 0xf7dd6d], [0xeaa36e, 0xf0e486, 0xf29ebf, 0xe8c06e], [0x8dc0eb, 0xb9d1ea, 0xc6b1ef, 0xebd7ef]].enumerated().map { i, colors in
            ("theme \(i)", .theme(id: "\(i)", ChatBackground(id: 0, kind: .fill, colors: colors), path: nil))
        }
        let black = try dot(0x000000), red = try dot(0xff2020)
        for count in 1...6 { out.append(("emoji \(count)", .emoji((0..<count).map { $0 % 2 == 0 ? black : red }, Self.backdrops[count - 1]))) }
        out.append(("gift", .gift(inner: RGBA(hex: 0x5EC4B0), outer: RGBA(hex: 0x24897A), pattern: RGBA(hex: 0x0E5A50), symbol: black, model: red)))
        out.append(("light gift", .gift(inner: .white, outer: .white, pattern: .white, symbol: black, model: black)))
        return out
    }

    func testEveryLookReads() throws {
        let screen = CGSize(width: 400, height: 740)
        for (name, backdrop) in try looks() {
            let art = QRStudioArt(backdrop: backdrop, link: "https://t.me/alku_linux", username: "alku_linux")
            let poster = try XCTUnwrap(art.poster(screen: screen))
            XCTAssertEqual(QRCodeReader.read(bgra: poster.pixels, width: poster.width, height: poster.height), art.link, name)
            XCTAssertGreaterThan(1.05 / (art.ink.luminance + 0.05), 3.5, name)
        }
    }

    func testEveryKindOfLinkReads() throws {
        for (link, name) in [("https://t.me/a", "a"), ("https://t.me/+99966123456", ""), ("https://t.me/c/1234567890", ""), ("https://t.me/+AbCdEfGhIjKlMnOp", ""), ("https://t.me/addlist/AbCdEfGhIjKlMnOp", ""),
                             ("https://t.me/contact/1766000000:" + String(repeating: "aB3", count: 14), ""), ("https://t.me/abcdefghijklmnopqrstuvwxyz_12345", "abcdefghijklmnopqrstuvwxyz_12345")] {
            let art = QRStudioArt(backdrop: .color(Self.backdrops[2]), link: link, username: name)
            let poster = try XCTUnwrap(art.poster(screen: CGSize(width: 400, height: 740)))
            XCTAssertEqual(QRCodeReader.read(bgra: poster.pixels, width: poster.width, height: poster.height), link)
        }
        XCTAssertLessThanOrEqual(QRStudioArt.nameFont("abcdefghijklmnopqrstuvwxyz_12345").width, 290, "no smaller than 12 points, inside the card")
    }

    /// The code as the window shows it: on the card's white, at one and at two pixels a point.
    func testTheWindowsCodeReads() throws {
        for scale in [1, 2] {
            let side = 200 * scale, art = QRStudioArt(backdrop: .color(Self.backdrops[1]), link: "https://t.me/alku_linux", username: "alku_linux")
            let code = try XCTUnwrap(art.code(pixels: side)), whole = 300 * scale
            var card = [UInt8](repeating: 255, count: whole * whole * 4)
            for y in 0..<side { for x in 0..<side { for c in 0..<3 {
                let from = (y * side + x) * 4, to = ((y + 50 * scale) * whole + x + 50 * scale) * 4
                card[to + c] = UInt8(min(255, Int(code[from + c]) + 255 - Int(code[from + 3])))
            } } }
            XCTAssertEqual(QRCodeReader.read(bgra: card, width: whole, height: whole), art.link, "\(scale)")
        }
    }

    func testPatterns() {
        let size = CGSize(width: 400, height: 740)
        XCTAssertEqual(Set(QRStudioArt.emojiItems(size, count: 3).map(\.index)), [0, 1, 2])
        XCTAssertTrue(QRStudioArt.emojiItems(size, count: 0).isEmpty)
        let gift = QRStudioArt.giftItems(size), models = gift.filter { !$0.symbol }
        XCTAssertFalse(models.isEmpty)
        for symbol in gift where symbol.symbol { XCTAssertFalse(models.contains { hypot($0.x - symbol.x, $0.y - symbol.y) < $0.side * 0.66 }) }
        XCTAssertEqual(QRStudioArt.squeezed(200, 300, size).scale, 1)
        XCTAssertLessThan(QRStudioArt.squeezed(200, -80, size).alpha, 0.5)
    }

    func testLookRules() {
        var look = QRStudio.Look()
        XCTAssertTrue(look.input(premium: true, receivedGift: nil) is NSNull)
        for i in 0..<7 { look.toggle("u:\(i)") }
        XCTAssertEqual(look.emoji, (1..<7).map { "u:\($0)" })
        for i in 1..<7 { look.toggle("u:\(i)") }
        XCTAssertEqual(look.emoji, ["u:6"], "one stays")
        look.toggle("c:12")
        look.backdrop = 3
        let free = look.input(premium: false, receivedGift: nil) as? [String: Any], paid = look.input(premium: true, receivedGift: nil) as? [String: Any]
        XCTAssertEqual((free?["emojis"] as? [Any])?.count, 1)
        XCTAssertEqual((paid?["emojis"] as? [Any])?.count, 2)
        XCTAssertEqual(paid?["background_backdrop_id"] as? Int, 3)
        XCTAssertEqual(QRStudio.Look(look.saved), look)
        look.kind = .gift
        XCTAssertEqual((look.input(premium: true, receivedGift: "7") as? [String: Any])?["received_gift_id"] as? String, "7")
        XCTAssertTrue(look.input(premium: true, receivedGift: nil) is NSNull)
    }

    // MARK: The window

    private var kept: DemoSettings?
    private func studio() throws -> QRStudio {
        let answers = DemoSettings(server, account: account)
        answers.begin(premium: true)
        kept = answers
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let settings = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("qr-\(UUID().uuidString).json"))
        return QRStudio(account: account, emoji: CustomEmoji(account: account, palette: palette), icons: IconStore(palette: palette, scale: 1), modals: modals, strings: Strings.shared, settings: settings, palette: palette)
    }

    func testOwnLookIsKeptByTelegram() async throws {
        let studio = try studio(), me = try XCTUnwrap(account.store.myId)
        let subject = QRStudio.Subject(peer: me, link: "https://t.me/alku_linux", username: "alku_linux", canEdit: true)
        studio.open(subject)
        let view = try XCTUnwrap(studio.modal?.view)
        await settle("the studio") { studio.session?.isReady == true }
        await settle("the name") { text(view).contains("@ALKU_LINUX") }
        var saved = ""
        studio.onSaveImage = { saved = $0; return true }
        studio.session?.choose { $0.backdrop = 2; $0.toggle("u:🐧") }
        studio.session?.flush()
        await settle("the look") { !server.requests("setProfileShareTheme").isEmpty }
        let theme = server.requests("setProfileShareTheme").first?.object("theme")
        XCTAssertEqual(theme?.int("background_backdrop_id"), 2)
        XCTAssertEqual(theme?.objects("emojis").first?.string("emoji"), "🐧")
        studio.session?.flush()
        XCTAssertEqual(server.requests("setProfileShareTheme").count, 1, "only when it changed")
        studio.session?.save()
        await settle("the picture") { !saved.isEmpty }
        let bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: saved))), (pixels, width, height) = try XCTUnwrap(StickerPixels.decode(bytes))
        XCTAssertEqual([width, height], [1080, 1920])
        XCTAssertEqual(QRCodeReader.read(bgra: pixels, width: width, height: height), subject.link)
        // Opened again, it is what Telegram keeps.
        studio.open(subject)
        await settle("the kept look") { studio.session?.look.emoji == ["u:🐧"] }
        XCTAssertEqual(studio.session?.look.backdrop, 2)
    }

    func testAnotherLinksLookStaysHere() async throws {
        let studio = try studio(), subject = QRStudio.Subject(peer: nil, link: "https://t.me/+AbCdEfGhIjKlMnOp", canEdit: true)
        studio.open(subject)
        await settle("the backdrops") { studio.session?.isReady == true }
        studio.session?.choose { $0.backdrop = 1 }
        studio.session?.flush()
        XCTAssertTrue(server.requests("setProfileShareTheme").isEmpty)
        studio.open(subject)
        await settle("the kept look") { studio.session?.look.backdrop == 1 }
    }

    func testSomeoneElsesLookCannotBeChanged() async throws {
        let studio = try studio()
        studio.open(.init(peer: 2001, link: "https://t.me/someone", username: "someone", canEdit: false))
        await settle("the studio") { studio.session?.isReady == true }
        studio.session?.choose { $0.backdrop = 1 }
        XCTAssertNil(studio.session?.look.backdrop)
        studio.session?.flush()
        XCTAssertTrue(server.requests("setProfileShareTheme").isEmpty)
    }
}
