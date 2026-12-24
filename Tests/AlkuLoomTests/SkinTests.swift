@testable import AlkuLoom
@testable import AlkuTheme
import Foundation
import LoomCore
import XCTest

/// Skins (docs/skins.md): what one may change, what it may not, and that a bad one costs nothing.
final class SkinTests: XCTestCase {
    var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("skins-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    /// Writes a skin's folder: its files by their paths.
    @discardableResult func write(_ id: String, _ files: [String: String] = [:], manifest: String = "", in place: String = "made") throws -> URL {
        let folder = root.appendingPathComponent(place).appendingPathComponent(id, isDirectory: true)
        for (path, text) in files.merging(["manifest.json": "{\"formatVersion\": 2, \"id\": \"\(id)\", \"name\": \"Skin \(id)\"\(manifest)}"], uniquingKeysWith: { a, _ in a }) {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return folder
    }
    var store: SkinStore { SkinStore(bundled: root.appendingPathComponent("own"), added: root.appendingPathComponent("added")) }
    func skin(_ components: [String: String] = [:], style: String = "{}") throws -> Skin {
        try? FileManager.default.removeItem(at: root.appendingPathComponent("made/one"))
        return try Skin(folder: write("one", Dictionary(uniqueKeysWithValues: components.map { ("components/\($0).loom", $1) }).merging(["style.json": style]) { a, _ in a }), isBundled: false)
    }
    func compiles(_ prelude: String, _ screen: String = "settings.appearance") throws {
        _ = try Screens.compiled(screen, text: XCTUnwrap(Screens.source(screen)), prelude: prelude, libraries: Screens.declarations(SettingsPages.libraries))
    }

    func testSizes() throws {
        let dressed = SkinPrelude(Screens.prelude, skin: try skin(style: #"{"tokens": {"cardCornerRadius": 4, "pageInset": 12.5, "noSuchSize": 1, "rowInset": -3}}"#))
        XCTAssertTrue(dressed.text.contains("\nlet cardCornerRadius = 4\n"))
        XCTAssertTrue(dressed.text.hasPrefix("let pageInset = 12.5\n"))
        XCTAssertTrue(dressed.text.contains("\nlet rowInset = 14\n"))
        XCTAssertEqual(dressed.problems.count, 2, "\(dressed.problems)")
        try compiles(dressed.text)
    }

    /// `BuiltIn()` draws what the component was before, with its content.
    func testAComponentRoundTheMacs() throws {
        let dressed = SkinPrelude(Screens.prelude, skin: try skin([
            "Card": "component Card(trailing = 1) {\n    VStack(spacing: 0) { BuiltIn() }.padding(v: 3)\n}\n",
            "RowSeparator": "component RowSeparator(inset = 0) { Spacer().frame(height: 0) }",
        ]))
        XCTAssertEqual(dressed.problems, [])
        XCTAssertTrue(dressed.text.contains("CardBuiltIn1(trailing: trailing) { content }"))
        XCTAssertTrue(dressed.text.contains("component RowSeparator(inset = 0) { Spacer().frame(height: 0) }"))
        XCTAssertFalse(dressed.sizesOnly.contains("BuiltIn1"))
        try compiles(dressed.text)
    }

    /// A component draws; it neither asks for data nor sends what the Mac's never sends.
    func testRefusals() throws {
        for (name, source) in [
            "Card": "component Card(trailing = 1) { VStack { content }.onTap { skins.remove(\"x\") } }",
            "RowSeparator": "component RowSeparator(inset = 0) { Divider().onTap { emit(\"deleteAccount\") } }",
            "SectionGap": "component SectionGap() { Spacer().onAppear { } }",
            "RowNext": "component RowNext(gap = 7) { Image(\"next\") }",
            "NoSuchThing": "component NoSuchThing() { Spacer() }",
            "RowCheck": "component RowIcon(name) { Spacer() }",
        ] {
            let dressed = SkinPrelude(Screens.prelude, skin: try skin([name: source]))
            XCTAssertEqual(dressed.problems.count, 1, "\(name): \(dressed.problems)")
            XCTAssertEqual(dressed.text, Screens.prelude, name)
        }
    }

    /// A screen the skin does not fit is drawn as on the Mac; money and passwords take only sizes from a skin that was added.
    func testFallsBackScreenByScreen() throws {
        let worn = try skin(["Card": "component Card(trailing = 1) { NoSuchView() }"], style: #"{"tokens": {"pageInset": 9}}"#)
        let dressed = SkinPrelude(Screens.prelude, skin: worn)
        let attempts = Screens.attempts("settings.appearance", skin: worn, dressed: dressed)
        XCTAssertEqual(attempts.count, 3)
        XCTAssertEqual(attempts.last?.prelude, Screens.prelude)
        XCTAssertThrowsError(try compiles(attempts[0].prelude))
        try compiles(attempts[1].prelude)
        for guarded in ["auth.password", "passcode.lock", "payments.checkout", "wallet.home", "recovery.window"] {
            XCTAssertFalse(Screens.attempts(guarded, skin: worn, dressed: dressed).contains { $0.prelude == dressed.text }, guarded)
        }
        XCTAssertEqual(Screens.attempts("settings.appearance", skin: nil, dressed: nil).count, 1)
    }

    func testColours() throws {
        let folder = try write("inked", ["palette.json": ##"{"loom": {"card": {"day": "#112233", "night": "#445566"}, "accent": {"day": "#ff0000", "night": "#00ff00"}}, "native": {"background": {"day": "#010203", "night": "#040506"}}}"##])
        let colors = try Skin(folder: folder, isBundled: false).colors
        let day = try XCTUnwrap(Palette.plain("day")), night = try XCTUnwrap(Palette.plain("nightAccent")), plain = try XCTUnwrap(Palette.plain("monochrome"))
        XCTAssertEqual(colors.over(day)["background"], RGBA("#010203"))
        XCTAssertEqual(colors.over(day).loomColors["card"], RGBA("#112233"))
        XCTAssertEqual(colors.over(night).loomColors["card"], RGBA("#445566"))
        XCTAssertEqual(colors.over(plain).loomColors, plain.loomColors)
        XCTAssertEqual(day.loomColors["card"], Palette.plain("day")?.loomColors["card"])
        try Data(#"{"loom": {"card": {"day": "red"}}}"#.utf8).write(to: folder.appendingPathComponent("palette.json"))
        XCTAssertThrowsError(try Skin(folder: folder, isBundled: false))
    }

    func testTheStore() throws {
        try write("base", ["style.json": #"{"tokens": {"pageInset": 1, "rowInset": 2}, "window": {"buttons": "left"}}"#], in: "own")
        try write("hidden", manifest: ", \"draft\": true", in: "own")
        let child = try write("child", ["style.json": #"{"tokens": {"rowInset": 5}}"#], manifest: ", \"extends\": \"base\"")
        XCTAssertEqual(store.all.map(\.id), ["base"])
        XCTAssertEqual(try store.add(child).name, "Skin child")
        try store.add(child) // an update of itself
        XCTAssertEqual(store.all.map(\.id), ["base", "child"])
        let worn = try store.skin("child")
        XCTAssertEqual(worn.tokens, ["pageInset": 1, "rowInset": 5])
        XCTAssertEqual(worn.windowButtons, "close,minimize,maximize:")
        XCTAssertFalse(worn.isBundled)
        store.remove("base") // AlkuGram's own stay
        store.remove("child")
        XCTAssertEqual(store.all.map(\.id), ["base"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: child.path))
    }

    func testWhatIsNoSkin() throws {
        try write("base", in: "own")
        XCTAssertThrowsError(try store.add(write("base")), "the name of one of AlkuGram's")
        XCTAssertThrowsError(try store.add(root), "no manifest")
        XCTAssertThrowsError(try store.add(write("orphan", manifest: ", \"extends\": \"nobody\"")))
        XCTAssertThrowsError(try store.add(write("round", manifest: ", \"extends\": \"round\"")))
        let linked = try write("linked")
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("style.json"), withDestinationURL: URL(fileURLWithPath: "/etc/hostname"))
        XCTAssertThrowsError(try store.add(linked))
        for id in ["../up", "macos", "Big", "", "-x"] { XCTAssertFalse(Skin.isID(id), id) }
        XCTAssertThrowsError(try store.skin("../made/base"))
        XCTAssertEqual(store.all.map(\.id), ["base"])
    }

    /// Those that come with AlkuGram can be read; the unfinished ones are not offered.
    func testAlkuGramsOwn() throws {
        let own = SkinStore(LocalSettings(url: root.appendingPathComponent("settings.json")))
        for id in ["linux", "windows"] {
            let skin = try own.skin(id)
            XCTAssertTrue(skin.isDraft)
            XCTAssertEqual(SkinPrelude(Screens.prelude, skin: skin).problems, [])
        }
        XCTAssertEqual(own.all.map(\.id), [])
    }
}
