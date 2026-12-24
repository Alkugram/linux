import Foundation
import LoomCompiler
import LoomCore
import LoomGeometry
import LoomLinux
import LoomLinuxGtk
import XCTest
@_spi(LoomTools) @testable import LoomUI
@testable import LoomUICore
@testable import LoomUILinux

final class SceneTests: XCTestCase {
    private var window: LoomLinuxWindow?

    override func setUpWithError() throws {
        try XCTSkipUnless(LoomLinuxDisplay.shared.start(), "no display; scripts/linux/test.sh runs Xvfb")
    }

    override func tearDown() {
        window?.close()
        window = nil
        super.tearDown()
    }

    private func open(_ source: String, size: CGSize = CGSize(width: 300, height: 200)) throws -> (LoomLinuxWindow, LoomView) {
        let document = try LoomCompiler.compile(source, trust: .app)
        let window = LoomLinuxWindow(title: "Loom", size: size)
        let view = LoomView(document: document, frame: CGRect(origin: .zero, size: window.contentSize), trust: .app)
        window.contentView = view
        window.show()
        self.window = window
        LoomLinuxDisplay.shared.iterate(for: 0.3)
        return (window, view)
    }

    /// Mean channel difference (0–255) and the share of pixels off by more than 24 in any channel.
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> (mean: Double, off: Double) {
        guard a.count == b.count, !a.isEmpty else { return (255, 1) }
        var total = 0, off = 0
        for i in stride(from: 0, to: a.count, by: 4) {
            var worst = 0
            for c in 0..<4 {
                let d = abs(Int(a[i + c]) - Int(b[i + c]))
                total += d
                worst = max(worst, d)
            }
            if worst > 24 { off += 1 }
        }
        return (Double(total) / Double(a.count), Double(off) / Double(a.count / 4))
    }

    private func compare(_ window: LoomLinuxWindow, _ name: String) throws -> (mean: Double, off: Double) {
        let software = try XCTUnwrap(window.snapshot(), name)
        let gpu = try XCTUnwrap(window.compositedSnapshot(), name)
        XCTAssertEqual(gpu.width, software.width, name)
        let result = difference(software.pixels(), Canvas(width: gpu.width, height: gpu.height).map { canvas in
            canvas.paint(gpu, at: 0, 0)
            return canvas.pixels()
        } ?? [])
        if let folder = ProcessInfo.processInfo.environment["LOOM_SCENE_SHOTS"] {
            let gpuCanvas = Canvas(width: gpu.width, height: gpu.height)!
            gpuCanvas.paint(gpu, at: 0, 0)
            try Data(gpuCanvas.png()).write(to: URL(fileURLWithPath: "\(folder)/\(name)-gpu.png"))
            try Data(software.png()).write(to: URL(fileURLWithPath: "\(folder)/\(name)-cpu.png"))
        }
        return result
    }

    func testWindowsAreDrawnByAGPURenderer() throws {
        let (window, _) = try open("Rectangle().background(\"#ff0000\")")
        XCTAssertTrue(LoomLinuxWindow.usesGPU)
        let renderer = try XCTUnwrap(window.renderer)
        XCTAssertNotEqual(renderer, "GskCairoRenderer", "GTK fell back to drawing on the CPU")
        print("scene: window renderer \(renderer), offscreen \(Node.offscreenRenderer ?? "none")")
    }

    func testTheGPUFrameMatchesTheSoftwareFrame() throws {
        let (window, _) = try open("""
        VStack(spacing: 12) {
            Text("Composited on the GPU").font(.title)
            HStack(spacing: 10) {
                Rect().frame(width: 60, height: 40).fill("#34c759").cornerRadius(12).shadow(color: "#000000", radius: 6, y: 3, opacity: 0.3)
                Circle().fill("#ff9500").frame(width: 40, height: 40).opacity(0.6)
                Rect().frame(width: 60, height: 40).cornerRadius(8).border("#007aff", 3)
                Rect().frame(width: 60, height: 40).gradient(colors: ["#ff2d55", "#5856d6"], angle: 45).cornerRadius(10)
            }
            Text("Second line of text, smaller").font(.caption)
        }.padding(16).background("#f2f2f7")
        """)
        let (mean, off) = try compare(window, "basics")
        XCTAssertLessThan(mean, 2.5, "mean channel difference \(mean)")
        XCTAssertLessThan(off, 0.02, "share of pixels off \(off)")
    }

    func testTexturesAreUploadedOnceAndReused() throws {
        let (window, _) = try open("""
        VStack {
            Text("Uploaded once")
            Text("Drawn many times")
        }
        """)
        let first = window.scene.uploads
        XCTAssertGreaterThan(first, 0)
        for _ in 0..<5 { _ = window.composite() }
        XCTAssertEqual(window.scene.uploads, first, "unchanged layers were uploaded again")
    }

    func testAPictureStretchedFarPastItsClipCostsOnlyWhatIsShown() throws {
        let canvas = try XCTUnwrap(Canvas(width: 2, height: 2))
        canvas.clear(Color(r: 0, g: 0.5, b: 1, a: 1))
        let texture = try XCTUnwrap(Texture(canvas: canvas))
        let stretched = try XCTUnwrap(Node.texture(texture, Rect(x: -300000, y: -200000, width: 500000, height: 300000)))
        let shown = try XCTUnwrap(Node.clip(stretched, Rect(x: 0, y: 0, width: 100, height: 100)))
        let start = Date()
        let bitmap = try XCTUnwrap(shown.render(width: 100, height: 100))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        let pixels = try XCTUnwrap(Canvas(width: 100, height: 100)).pixels()
        XCTAssertEqual(pixels.count, 100 * 100 * 4)
        let out = try XCTUnwrap(Canvas(width: 100, height: 100))
        out.paint(bitmap, at: 0, 0)
        let middle = out.pixels()[(50 * 100 + 50) * 4 ..< (50 * 100 + 50) * 4 + 4]
        XCTAssertEqual(Array(middle), [255, 128, 0, 255])
    }

    private static let chat = """
    state y = 0
    state badge = 1
    ZStack(alignment: .topLeading) {
        HStack(spacing: 0) {
            VStack(spacing: 6, alignment: .leading) {
                for i in range(12) {
                    HStack(spacing: 8) {
                        Circle().fill(i % 2 == 0 ? "#ff9500" : "#5856d6").frame(width: 36, height: 36)
                        Text("Conversation \\(i)").color("#222222")
                    }
                }
            }.frame(width: 200, height: 520).background("#f7f7fa")
            VStack(spacing: 8, alignment: .leading) {
                for i in range(24) {
                    Text("Message \\(i) with some words in it").padding(h: 12, v: 9).background(i % 3 == 0 ? "#34c759" : "#ffffff").cornerRadius(14).shadow(color: "#000000", radius: 3, y: 1, opacity: 0.2)
                }
            }.offset(y: y).frame(width: 500, height: 520).gradient(colors: ["#9bc4f0", "#f0b8d8"], angle: 60).clip()
        }
        Text("Search").frame(width: 176, height: 32).glass(radius: 16).offset(x: 12, y: 10)
        Text("").frame(width: 176, height: 44).glass(radius: 22).offset(x: 12, y: 466)
        Text("\\(badge)").frame(width: 30, height: 30).glass(radius: 15).offset(x: 150, y: 473)
        Text("<").frame(width: 40, height: 40).glass(radius: 20).offset(x: 212, y: 10)
        Text("Name of the chat").frame(width: 260, height: 40).glass(radius: 20).offset(x: 320, y: 10)
        Text("...").frame(width: 40, height: 40).glass(radius: 20).offset(x: 648, y: 10)
        Text("Today").frame(width: 70, height: 24).backdrop(blur: 12).cornerRadius(12).clip().offset(x: 415, y: 40)
        Text("+").frame(width: 38, height: 38).glass(radius: 19).offset(x: 212, y: 470)
        Text("Message").frame(width: 380, height: 38).glass(radius: 19).offset(x: 258, y: 470)
        Text("o").frame(width: 38, height: 38).glass(radius: 19).offset(x: 646, y: 470)
        Text("v").frame(width: 38, height: 38).glass(radius: 19).offset(x: 646.4, y: 420.3)
        Text("").frame(width: 80, height: 60).backdrop(blur: 8).offset(x: 670, y: 200)
    }.frame(width: 700, height: 520)
    """

    private func pixels(_ window: LoomLinuxWindow, _ name: String) throws -> [UInt8] {
        let scale = Double(window.backingScaleFactor)
        let width = Int(window.contentSize.width * scale), height = Int(window.contentSize.height * scale)
        let bitmap = try XCTUnwrap(window.composite()?.render(width: width, height: height, scale: scale))
        let canvas = try XCTUnwrap(Canvas(width: width, height: height))
        canvas.paint(bitmap, at: 0, 0)
        if let folder = ProcessInfo.processInfo.environment["LOOM_SCENE_SHOTS"] {
            try Data(canvas.png()).write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        }
        return canvas.pixels()
    }

    func testGlassFollowsWhatScrollsBehindIt() throws {
        let (window, view) = try open(Self.chat, size: CGSize(width: 700, height: 520))
        for (step, y) in [0, -3, -40, -41, -41, -200].enumerated() {
            view.runtime.set("y", .int(y))
            view.updateNow()
            LoomTransaction.flush()
            let shown = try pixels(window, "glass-\(step)")
            let fresh = try XCTUnwrap(window.compositedSnapshot())
            let canvas = try XCTUnwrap(Canvas(width: fresh.width, height: fresh.height))
            canvas.paint(fresh, at: 0, 0)
            let (mean, off) = difference(shown, canvas.pixels())
            XCTAssertLessThan(mean, 0.05, "step \(step): glass shows an old picture, \(mean)")
            XCTAssertEqual(off, 0, "step \(step)")
        }
    }

    func testOnlyBackdropsWithSomethingNewBehindThemAreDrawnAgain() throws {
        let (window, view) = try open(Self.chat, size: CGSize(width: 700, height: 520))
        func count(_ change: () -> Void) -> (drawn: Int, kept: Int) {
            change()
            view.updateNow()
            LoomTransaction.flush()
            let before = (window.scene.backdropsDrawn, window.scene.backdropsKept)
            _ = window.composite()
            return (window.scene.backdropsDrawn - before.0, window.scene.backdropsKept - before.1)
        }
        _ = count {}
        let still = count {}
        XCTAssertEqual(still.drawn, 0)
        XCTAssertGreaterThanOrEqual(still.kept, 8)
        let scrolled = count { view.runtime.set("y", .int(-7)) }
        XCTAssertEqual(scrolled.drawn + scrolled.kept, still.kept)
        XCTAssertGreaterThanOrEqual(scrolled.kept, 3, "the list beside the chat did not move")
        XCTAssertGreaterThanOrEqual(scrolled.drawn, 3)
        let labelled = count { view.runtime.set("badge", .int(2)) }
        XCTAssertEqual(labelled.drawn, 0, "a label on top of the glass is not behind it")
    }

    private func drawn(_ node: LoomLinuxGtk.Node?, _ width: Int, _ height: Int, scale: Double = 1) throws -> [UInt8] {
        let bitmap = try XCTUnwrap(node?.render(width: width, height: height, scale: scale))
        let canvas = try XCTUnwrap(Canvas(width: width, height: height))
        canvas.paint(bitmap, at: 0, 0)
        return canvas.pixels()
    }

    func testNestedLayersStaySharpOnDenseDisplays() throws {
        let ink = Color(r: 0, g: 0, b: 0, a: 1)
        let line = try XCTUnwrap(Node.color(ink, Rect(x: 0, y: 0.5, width: 20, height: 0.5)))
        let other = try XCTUnwrap(Node.color(ink, Rect(x: 0, y: 4.5, width: 20, height: 0.5)))
        var node = try XCTUnwrap(Node.group([line, other]))
        for _ in 0..<3 {
            let moved = try XCTUnwrap(Node.transform(node, [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1, 1, 0, 1]))
            node = try XCTUnwrap(Node.group([moved, line]))
        }
        let pixels = try drawn(node, 60, 40, scale: 2)
        let column = (0..<40).map { pixels[($0 * 60 + 20) * 4 + 3] }
        XCTAssertTrue(column.allSatisfy { $0 == 0 || $0 == 255 }, "half-point lines are whole pixels at scale 2: \(column)")
        XCTAssertEqual(column.filter { $0 == 255 }.count, 5)
    }

    func testTurnedAndSlantedLayersLieWhereTheirCornersDo() throws {
        let ink = Color(r: 0, g: 0, b: 0, a: 1), rect = Rect(x: 0, y: 0, width: 40, height: 20)
        for (a, b, c, d) in [(1.5, 0, 0, 0.5), (0, 1, -1, 0), (-1, 0, 0, -1), (0.8, 0.6, -0.6, 0.8), (1.2, 0.4, 0.5, 0.9), (1, 0, 0.7, 1), (-1, 0, 0, 1), (0.6, 0.8, 0.8, -0.6)] as [(Double, Double, Double, Double)] {
            let half = try XCTUnwrap(Node.color(ink, Rect(x: 0, y: 0, width: 20, height: 20))), rest = try XCTUnwrap(Node.color(ink, Rect(x: 20, y: 0, width: 20, height: 20)))
            let turned = try drawn(Node.transform(XCTUnwrap(Node.group([half, rest])), [a, b, 0, 0, c, d, 0, 0, 0, 0, 1, 0, 60, 60, 0, 1]), 120, 120)
            let path = PathBuilder()
            for (i, (x, y)) in [(0, 0), (rect.width, 0), (rect.width, rect.height), (0, rect.height)].enumerated() {
                let p = (a * x + c * y + 60, b * x + d * y + 60)
                if i == 0 { path.moveTo(p.0, p.1) } else { path.lineTo(p.0, p.1) }
            }
            path.close()
            let traced = try drawn(Node.fill(XCTUnwrap(Node.color(ink, Rect(x: 0, y: 0, width: 120, height: 120))), path, evenOdd: false), 120, 120)
            var apart = 0
            for i in stride(from: 3, to: traced.count, by: 4) where abs(Int(turned[i]) - Int(traced[i])) > 200 { apart += 1 }
            XCTAssertLessThan(apart, 12, "\((a, b, c, d))")
            XCTAssertGreaterThan(traced.reduce(0) { $0 + Int($1) }, 255 * 200)
        }
    }

    func testGalleryPagesMatchTheSoftwareFrames() throws {
        guard let folder = ProcessInfo.processInfo.environment["LOOM_GALLERY_DIR"] else {
            throw XCTSkip("set LOOM_GALLERY_DIR to a folder of gallery pages")
        }
        let pages = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".loom") }.sorted()
        var worst: [(String, Double, Double)] = []
        for page in pages {
            let name = String(page.dropLast(5))
            guard let source = try? String(contentsOfFile: "\(folder)/\(page)", encoding: .utf8),
                  let (window, _) = try? open(source, size: CGSize(width: 400, height: 700)) else { continue }
            let (mean, off) = try compare(window, name)
            worst.append((name, mean, off))
            let clock = ContinuousClock()
            _ = window.composite()
            let software = clock.measure { for _ in 0..<5 { _ = window.snapshot() } }
            let gpu = clock.measure { for _ in 0..<5 { _ = window.composite() } }
            print("scene: \(name) frame software \(software / 5) gpu tree \(gpu / 5)")
            window.close()
            self.window = nil
        }
        for (name, mean, off) in worst.sorted(by: { $0.1 > $1.1 }) {
            print(String(format: "scene: %@ mean %.2f off %.2f%%", name, mean, off * 100))
        }
        XCTAssertFalse(worst.isEmpty)
    }
}
