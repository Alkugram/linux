@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import Foundation
import XCTest

/// The Mac's BackgroundView: how a wallpaper lies at each size of the chat.
final class WallpaperPainterTests: XCTestCase {
    private func area(_ w: Int, _ h: Int, scale: Double = 1, layout: Wallpaper.Layout = .chat) -> Wallpaper.Area {
        Wallpaper.Area(width: Int(Double(w) * scale), height: Int(Double(h) * scale), part: .init(x: 0, y: 0, width: 1, height: 1), scale: scale, layout: layout)
    }
    private let svg = CGSize(width: 400, height: 800)

    func testAPatternRepeatsAtTheChatsHeight() {
        XCTAssertEqual(area(900, 800).tiles(svg), [0, 400, 800].map { CGRect(x: $0, y: 0, width: 400, height: 800) })
        // Wider shows more of it, at the same size; higher makes it larger; on a dense screen it is as large in points.
        XCTAssertEqual(area(1300, 800).tiles(svg)[0], area(420, 800).tiles(svg)[0])
        XCTAssertEqual(area(900, 900).tiles(svg)[0].size, CGSize(width: 450, height: 900))
        XCTAssertEqual(area(900, 800, scale: 2).tiles(svg)[1], CGRect(x: 800, y: 0, width: 800, height: 1600))
        // Never for less than 500 points of height.
        XCTAssertEqual(area(900, 300).tiles(svg)[0], CGRect(x: 0, y: 0, width: 250, height: 500))
        // A chat narrower than one tile is covered by it.
        XCTAssertEqual(area(380, 900).tiles(svg), [CGRect(x: -35, y: 0, width: 450, height: 900)])
        XCTAssertEqual(area(106, 163, layout: .thumbnail).tiles(svg), [CGRect(x: 0, y: -25, width: 106, height: 212)])
    }

    func testAPartIsWhatTheWholeShowsThere() throws {
        for theme in ["dayClassic", "nightAccent"] {
            let wallpaper = Wallpaper(palette: try XCTUnwrap(Palette.builtIn(theme)), scale: 1)
            let whole = try XCTUnwrap(wallpaper.pixels(600, 520)), part = try XCTUnwrap(wallpaper.pixels(600, 520, part: .init(x: 410, y: 0, width: 90, height: 520)))
            for y in [0, 100, 519] {
                XCTAssertEqual(Array(whole[(y * 600 + 410) * 4..<(y * 600 + 500) * 4]), Array(part[y * 90 * 4..<(y + 1) * 90 * 4]), theme)
            }
        }
    }

    /// What a window shows while it is resized: a wallpaper a little larger, hardly another in the part that is seen.
    func testALargerWallpaperStandsInDuringAResize() throws {
        for theme in ["dayClassic", "nightAccent"] {
            let wallpaper = Wallpaper(palette: try XCTUnwrap(Palette.builtIn(theme)), scale: 1)
            for width: CGFloat in [1100, 1152] {
                let edge = try XCTUnwrap(wallpaper.roomy(CGSize(width: width, height: 820), sameHeight: true))
                XCTAssertEqual(edge.drawn, CGSize(width: 1152, height: 820))
                XCTAssertEqual(edge.shown, edge.drawn)
            }
            for size in [CGSize(width: 1100, height: 820), CGSize(width: 1090, height: 800), CGSize(width: 1500, height: 1000)] {
                let corner = try XCTUnwrap(wallpaper.roomy(size))
                XCTAssertEqual(corner.shown.height, size.height)
                XCTAssertGreaterThanOrEqual(corner.shown.width, size.width)
                XCTAssertEqual(corner.shown.width / corner.shown.height, corner.drawn.width / corner.drawn.height, accuracy: 0.0001, "scaled, not stretched")
            }
            let steps = Set((0..<40).compactMap { wallpaper.roomy(CGSize(width: 1100 - 2 * $0, height: 820 - $0)).map { "\($0.drawn)" } })
            XCTAssertLessThan(steps.count, 6, "\(steps)")
            XCTAssertNil(wallpaper.roomy(CGSize(width: 200, height: 820)), "one tile covers it: its size goes by the width")
            let own = try XCTUnwrap(wallpaper.pixels(1100, 520)), roomy = try XCTUnwrap(wallpaper.pixels(1152, 520, part: .init(x: 0, y: 0, width: 1100, height: 520)))
            XCTAssertLessThanOrEqual(zip(own, roomy).map { abs(Int($0) - Int($1)) }.max() ?? 255, 8, theme)
        }
    }

    /// The first colour's point is at the lower right, the third's at the upper left.
    func testAFreeformGradientsColoursAreInTheirPlaces() {
        let colors: [(Float, Float, Float)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1)]
        let size = Wallpaper.gradientSize(800, 400)
        XCTAssertEqual([size.width, size.height], [16, 8])
        let grid = Wallpaper.gradient(16, 16, colors: colors, positions: Wallpaper.positions(0))
        func at(_ x: Int, _ y: Int) -> [Float] { Array(grid[(y * 16 + x) * 3..<(y * 16 + x) * 3 + 3]) }
        XCTAssertGreaterThan(at(13, 14)[0], 0.6)
        XCTAssertGreaterThan(at(3, 1)[2], 0.6)
    }

    func testALinearGradientTurnsAsOnTheMac() {
        let fill = Wallpaper.Fill(colors: [(1, 1, 1), (0, 0, 0)], rotation: 45), painter = fill.painter(width: 100, height: 100)
        var row = [Float](repeating: 0, count: 300)
        painter.row(0, from: 0, count: 100, into: &row)
        XCTAssertGreaterThan(row[99], 0.95, "the first colour is at the top right")
        XCTAssertEqual(row[0], 0.5, accuracy: 0.05)
    }

    func testAPictureCoversTheChatAndKeepsItsMiddle() throws {
        // Three columns: red, green, blue, in BGRA.
        let line: [UInt8] = [0, 0, 255, 255, 0, 255, 0, 255, 255, 0, 0, 255]
        let picture = Wallpaper.Bitmap(pixels: line + line + line, width: 3, height: 3)
        let upright = picture.filled(10, 90)
        XCTAssertEqual(upright[4 * 4 + 1] > 245, true, "a narrow chat shows the middle")
        XCTAssertEqual(picture.sampled(part: .init(x: 0, y: 0, width: 1, height: 1), origin: (-14.5, 0), size: (30, 30), keep: 0.5)[1], 127)
        let blurred = Wallpaper.Bitmap(pixels: (0..<200 * 200).flatMap { i -> [UInt8] in i % 200 < 100 ? [0, 0, 0, 255] : [255, 255, 255, 255] }, width: 200, height: 200).blurred()
        XCTAssertEqual(Int(blurred.pixels[(blurred.height / 2 * blurred.width + blurred.width / 2) * 4]), 127, accuracy: 25)
        XCTAssertLessThan(blurred.pixels[blurred.height / 2 * blurred.width * 4], 12)
    }

    func testTheShadeAtTheEdges() throws {
        let day = Wallpaper(palette: try XCTUnwrap(Palette.builtIn("dayClassic")), scale: 1), night = Wallpaper(palette: try XCTUnwrap(Palette.builtIn("nightAccent")), scale: 1)
        XCTAssertEqual(day.edgeColor.rgbHex, Wallpaper.average(Wallpaper.colors.map { RGBA(hex: $0) }).rgbHex)
        XCTAssertEqual(night.edgeColor.rgbHex, "#000000")
        let plain = ChatBackground(id: 0, kind: .fill, colors: [0xffffff])
        day.set(plain, path: nil)
        XCTAssertEqual(day.serviceColors.text.rgbHex, Palette.builtIn("dayClassic")!["grayText"].rgbHex, "on the page's own colour the date is plain grey")
    }

    /// Measured on the Mac: the folder column is glass over the window's wallpaper.
    func testTheFolderColumn() throws {
        func column(_ theme: String, _ under: UInt32) throws -> RGBA {
            let palette = try XCTUnwrap(Palette.builtIn(theme))
            return MacGlass.column(over: RGBA(hex: under), background: palette["background"], dark: palette.isDark)
        }
        for (theme, under, mac) in [("monochromeDark", 0xebebeb, 0x3b3b3b), ("nightAccent", 0x101820, 0x1e2934), ("day", 0xefeff3, 0xffffff), ("dayClassic", 0xa0c090, 0xf8fff4)] as [(String, UInt32, UInt32)] {
            let shown = try column(theme, under), wanted = RGBA(hex: mac)
            for (a, b) in [(shown.r, wanted.r), (shown.g, wanted.g), (shown.b, wanted.b)] { XCTAssertEqual(a, b, accuracy: 0.045, theme) }
        }
        let wallpaper = Wallpaper(palette: try XCTUnwrap(Palette.builtIn("dayClassic")), scale: 2)
        XCTAssertNotNil(wallpaper.column(window: CGSize(width: 900, height: 600), width: 90, plain: nil))
    }

    /// The Mac's SVG code scales the centring too, so the shapes lie 8 points lower than centred ones in its 400 × 800 picture.
    func testWhereAPatternsShapesLie() {
        let pattern = Wallpaper.pattern(svg: "<svg viewBox=\"0 0 1440 2960\"><path d=\"M0 500H1440V600H0Z\"/></svg>")
        let rows = pattern.coverage(400, 800)
        XCTAssertEqual(rows[133 * 400 + 200], 0) // centred ones would begin at 127.8
        XCTAssertEqual(rows[138 * 400 + 200], 255)
        XCTAssertEqual(rows[166 * 400 + 200], 0)
    }
}
