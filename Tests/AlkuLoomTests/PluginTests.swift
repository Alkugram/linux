@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import XCTest

/// The Loom plugins the documents need (Screens.installPlugins).
final class PluginTests: XCTestCase {
    /// main.tabbar.loom has no taps of its own: LoomTabGroup's plugin takes the clicks.
    func testAClickOnEachTabSelectsIt() throws {
        Screens.installPlugins()
        TabBarLibrary.offersNews = true
        defer { TabBarLibrary.offersNews = false }
        let bar = TabBarLibrary(palette: try XCTUnwrap(Palette.builtIn("day")), strings: Strings(language: "en"), scale: 1)
        let libraries = Screens.declarations(["mainTabBar", "ui"])
        bar.install(into: libraries)
        let view = LoomView(document: try Screens.compile("main.tabbar", libraries: libraries), frame: CGRect(x: 0, y: 0, width: 300, height: 600), trust: .app)
        view.install(libraries: libraries)
        view.runtime.set("viewport", .record(["width": .double(300), "height": .double(600), "hidden": .bool(false), "empty": .bool(false)]))
        bar.onTabs = { args in _ = view.handle("tabs", args) }
        _ = view.handle("tabs", bar.tabsEvent())
        LoomTransaction.flush()
        view.layout()
        for index in [0, 1, 4, 3, 2] {
            // The capsule: 20 in from the sides, 16 from the bottom, 48 high, its tabs inset by 4.
            let place = CGPoint(x: 24 + 252 * (Double(index) + 0.5) / 5, y: 560)
            for type in [LoomInputEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = LoomInputEvent(type: type, locationInWindow: view.convert(place, to: nil), timestamp: ProcessInfo.processInfo.systemUptime, window: nil)
                if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
            }
            LoomTransaction.flush()
            XCTAssertEqual(bar.selectedKey, TabBarLibrary.keys[index])
        }
    }

    /// The plugins that are not installed: no document may need one.
    func testNoDocumentNeedsAPluginThatIsNotInstalled() throws {
        let libraries = Screens.declarations(Array(MacCatalog.libraries.keys), own: [EmptyTips.declaration])
        let bundle = try XCTUnwrap(Screens.resources)
        var checked = 0
        for folder in ["Mac/Loom", "Linux"] {
            let directory = try XCTUnwrap(bundle.resourceURL).appendingPathComponent(folder)
            for file in try FileManager.default.contentsOfDirectory(atPath: directory.path) where file.hasSuffix(".loom") {
                let name = String(file.dropLast(5))
                guard let document = try? Screens.compile(name, libraries: libraries) else { continue }
                checked += 1
                let needs = document.nodes.contains { node in
                    node.props.contains { $0.key == .physics || $0.key == .game || $0.key == .scene3d || $0.key == .sound || $0.key == .audio }
                }
                XCTAssertFalse(needs, name)
                XCTAssertFalse(document.functions.contains { $0.hasPrefix("audio.") || $0.hasPrefix("g3d.") || $0.hasPrefix("p2d.") }, name)
            }
        }
        print("PluginTests: \(checked) documents checked")
        XCTAssertGreaterThan(checked, 60)
    }
}
