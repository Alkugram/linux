import Foundation
import LoomGeometry
import LoomLinux
@testable import LoomUICore
import XCTest
@testable import LoomUILinux

final class RenderTests: XCTestCase {
    private func render(_ layer: LoomCoreLayer, width: Int, height: Int) -> [UInt8] {
        let context = LoomGraphicsContext(width: width, height: height)
        layer.render(in: context)
        guard let image = context.makeImage(), let canvas = LoomDrawingReplay.canvas(for: image) else {
            XCTFail("no canvas")
            return []
        }
        return canvas.pixels()
    }

    private func pixel(_ pixels: [UInt8], _ width: Int, _ x: Int, _ y: Int) -> (b: UInt8, g: UInt8, r: UInt8, a: UInt8) {
        let i = (y * width + x) * 4
        return (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
    }

    func testFillsAndRoundsALayer() {
        let root = LoomCoreLayer()
        root.frame = CGRect(x: 0, y: 0, width: 100, height: 60)
        root.backgroundColor = LoomCGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let card = LoomCoreLayer()
        card.frame = CGRect(x: 10, y: 10, width: 80, height: 40)
        card.backgroundColor = LoomCGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        card.cornerRadius = 12
        root.addSublayer(card)
        let pixels = render(root, width: 100, height: 60)
        let middle = pixel(pixels, 100, 50, 30)
        XCTAssertEqual(middle.r, 255)
        XCTAssertEqual(middle.g, 0)
        let corner = pixel(pixels, 100, 11, 11)
        XCTAssertEqual(corner.g, 255, "the rounded corner leaves the white background")
        let edge = pixel(pixels, 100, 11, 30)
        XCTAssertEqual(edge.r, 255)
        XCTAssertEqual(edge.g, 0)
    }

    func testOpacityGroupsAndBorders() {
        let root = LoomCoreLayer()
        root.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
        root.backgroundColor = LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        let box = LoomCoreLayer()
        box.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
        box.backgroundColor = LoomCGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        box.borderWidth = 4
        box.borderColor = LoomCGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        box.opacity = 0.5
        root.addSublayer(box)
        let pixels = render(root, width: 40, height: 40)
        let inside = pixel(pixels, 40, 20, 20)
        XCTAssertEqual(Int(inside.b), 128, accuracy: 2)
        XCTAssertEqual(inside.g, 0)
        let border = pixel(pixels, 40, 1, 20)
        XCTAssertEqual(Int(border.g), 128, accuracy: 2)
        XCTAssertEqual(border.b, 0)
    }

    func testShapesTextWithPango() throws {
        let font = LoomFont.systemFont(ofSize: 13)
        XCTAssertGreaterThan(font.ascent, 8)
        XCTAssertGreaterThan(font.descent, 1)
        let line = LoomTextLine("Hello, Linux", style: LoomTextStyle(font: font))
        XCTAssertGreaterThan(line.width, 40)
        XCTAssertLessThan(line.width, 120)
        XCTAssertEqual(line.range.length, 12)
        XCTAssertEqual(line.offset(at: 0), 0)
        XCTAssertEqual(line.offset(at: 12), line.width, accuracy: 0.01)
        XCTAssertEqual(line.index(at: CGPoint(x: line.width + 5, y: 0)), 12)
    }

    func testBreaksLinesAtWords() {
        let font = LoomFont.systemFont(ofSize: 13)
        let shaper = LoomTextShaper(runs: [LoomTextRun(text: "one two three four", style: LoomTextStyle(font: font))])
        let first = shaper.breakCount(from: 0, width: 60)
        XCTAssertGreaterThan(first, 0)
        XCTAssertLessThan(first, 18)
        let units = Array("one two three four".utf16)
        XCTAssertTrue(first == units.count || units[first - 1] == 0x20, "breaks after a space, got \(first)")
    }

    func testEncodesPNG() throws {
        let root = LoomCoreLayer()
        root.frame = CGRect(x: 0, y: 0, width: 8, height: 8)
        root.backgroundColor = LoomCGColor(srgbRed: 0, green: 0.5, blue: 1, alpha: 1)
        let context = LoomGraphicsContext(width: 8, height: 8)
        root.render(in: context)
        let image = try XCTUnwrap(context.makeImage())
        _ = LoomLinuxDisplay.shared
        let png = try XCTUnwrap(LoomCoreImage.encodePNG?(image))
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        let decoded = try XCTUnwrap(LoomCoreImage(encoded: png))
        XCTAssertEqual(decoded.width, 8)
    }
}
