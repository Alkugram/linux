import Foundation
import LoomCompiler
import LoomCore
import LoomPlatform
import XCTest
@testable import LoomUI
@testable import LoomUICore
@testable import LoomUILinux

final class GlassTests: XCTestCase {
    private func render(_ source: String, dark: Bool = false) throws -> (Int, Int) -> (r: Int, g: Int, b: Int) {
        let document = try LoomCompiler.compile(source, trust: .app)
        let view = LoomView(document: document, theme: dark ? .dark : .light, frame: CGRect(x: 0, y: 0, width: 120, height: 100), trust: .app)
        view.updateNow()
        LoomTransaction.flush()
        let layer = try XCTUnwrap(view.layer)
        let context = LoomGraphicsContext(width: 120, height: 100)
        context.translateBy(x: 0, y: 100)
        context.scaleBy(x: 1, y: -1)
        layer.render(in: context)
        let canvas = try XCTUnwrap(context.makeImage().flatMap(LoomDrawingReplay.canvas(for:)))
        let pixels = canvas.pixels()
        return { x, y in
            let i = (y * canvas.width + x) * 4
            return (Int(pixels[i + 2]), Int(pixels[i + 1]), Int(pixels[i]))
        }
    }

    private func glass(_ arguments: String, dark: Bool = false) throws -> (glass: (r: Int, g: Int, b: Int), band: (r: Int, g: Int, b: Int)) {
        let at = try render("""
        ZStack {
            Rectangle().background("#34c759").frame(width: 120, height: 100)
            Text("").frame(width: 80, height: 40).glass(radius: 20\(arguments))
        }
        """, dark: dark)
        return (at(60, 50), at(5, 5))
    }

    func testLightGlassLightensWhatIsBehindAndStaysClear() throws {
        let (glass, band) = try glass("")
        XCTAssertEqual(band.g, 199)
        XCTAssertGreaterThan(glass.r, band.r + 20, "light glass lifts what is behind it")
        XCTAssertGreaterThan(glass.g, glass.r)
    }

    func testDarkGlassDimsOnlySlightly() throws {
        let (glass, band) = try glass("", dark: true)
        XCTAssertLessThan(glass.g, band.g)
        XCTAssertGreaterThan(glass.g, band.g - 50, "dark glass stays translucent")
        XCTAssertGreaterThan(glass.g, glass.r)
    }

    /// NSGlassEffectView in an active window lays its tint over the glass about as strongly as the tint's alpha.
    func testATintCoversTheGlassByItsAlphaWhateverItsColour() throws {
        for dark in [false, true] {
            let clear = try glass("", dark: dark).glass
            for (tint, alpha) in [([0.18, 0.18, 0.18], 0.92), ([0.18, 0.18, 0.18], 0.5), ([1, 1, 1], 0.3), ([1, 0, 0], 0.5), ([1, 0, 0], 1)] {
                let shown = try glass(", tint: [\(tint[0]), \(tint[1]), \(tint[2]), \(alpha)]", dark: dark).glass
                func mixed(_ behind: Int, _ colour: Double) -> Double { Double(behind) * (1 - alpha) + colour * 255 * alpha }
                let name = "\(tint) at \(alpha), dark \(dark): \(shown) over \(clear)"
                XCTAssertEqual(Double(shown.r), mixed(clear.r, tint[0]), accuracy: 6, name)
                XCTAssertEqual(Double(shown.g), mixed(clear.g, tint[1]), accuracy: 6, name)
                XCTAssertEqual(Double(shown.b), mixed(clear.b, tint[2]), accuracy: 6, name)
            }
        }
    }

    func testBackdropsSampleOnlyWhatIsUnderThem() throws {
        let at = try render("""
        VStack(spacing: 0) {
            Rectangle().background("#ff0000").frame(width: 120, height: 30)
            ZStack {
                Rectangle().background("#34c759").frame(width: 120, height: 70)
                Text("").frame(width: 80, height: 40).backdrop(blur: 12)
            }
        }
        """)
        let top = at(60, 37)
        XCTAssertLessThan(top.r, 70, "the red band above the backdrop does not bleed into it: \(top)")
        XCTAssertGreaterThan(top.g, 180)
    }
}
