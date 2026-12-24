@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient
import XCTest

/// Every action the Loom documents in use call has a handler in the Swift sources: an action without one is silently
/// nothing, so its button is dead (docs/buttons.md). The presses themselves are checked by scripts/linux/sweep.sh.
final class ButtonHandlersTests: XCTestCase {
    /// Actions without a handler that no one can press here, with the reason.
    static let unreachable = [
        "chatList.openPreview": "the opened preview of a row is not offered (ChatListLibrary sends no preview)",
        "chatList.rowMenuHover": "the rows' menus are the app's own (NativeMenus)",
        "chatList.rowMenuPick": "the rows' menus are the app's own (NativeMenus)",
        "chatList.searchMessage": "ChatSearch makes the results' rows itself",
        "chatListChrome.appearance": "a source with a default value, not a button",
        "chatListChrome.createTopic": "an empty forum's page: the list never shows one (stateRow says isForum false)",
        "chatListChrome.disableForum": "an empty forum's page: the list never shows one (stateRow says isForum false)",
        "chatListChrome.refreshCaptions": "drawing only",
        "groupCallScreen.cancelShareScreencast": "the screen is not shared here: canShareScreen is false",
        "groupCallScreen.hideSharePicker": "the screen is not shared here: canShareScreen is false",
        "groupCallScreen.shareScreencast": "the screen is not shared here: canShareScreen is false",
        "groupCallScreen.invitePeer": "the button of people outside the call: the list has only those in it",
        "groupCallScreen.openMessageEmoji": "the message field is the app's own",
        "groupCallScreen.openMessageLink": "the messages in a call come without links",
        "groupCallScreen.setWindowPinned": "the window's own buttons do it",
        "groupCallScreen.zoomWindow": "the window's own buttons do it",
        "monetization.showAdMenu": "hasAdMenu is false: the menu is on the ad itself",
        "peerMediaPhotos.dragSelection": "selecting by dragging, not a button",
        "peerMediaPhotos.showSensitive": "sensitivity() says enabled, so nothing is covered",
        "peerMediaPhotos.verifyAge": "sensitivity() says enabled, so nothing is covered",
        "ui.revealMinimal": "scrolling to the selected row",
    ]

    static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")

    static func matches(_ pattern: String, _ text: String) -> [String] {
        let source = text as NSString
        return try! NSRegularExpression(pattern: pattern, options: .anchorsMatchLines).matches(in: text, range: NSRange(location: 0, length: source.length)).map { source.substring(with: $0.range(at: 1)) }
    }

    /// Each document's text without its comments, by name.
    static let documents: [String: String] = {
        var found: [String: String] = [:]
        for folder in ["Mac/Loom", "Linux"] {
            for file in try! FileManager.default.contentsOfDirectory(at: sources.appendingPathComponent("AlkuLoom/" + folder), includingPropertiesForKeys: nil) where file.pathExtension == "loom" {
                let text = try! String(contentsOf: file, encoding: .utf8)
                found[file.deletingPathExtension().lastPathComponent] = text.replacingOccurrences(of: "(?m)//.*$", with: "", options: .regularExpression)
            }
        }
        return found
    }()

    /// The string literals of each Swift file.
    static let literals: [(text: String, words: Set<String>)] = {
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && $0.lastPathComponent != "ButtonSweep.swift" } // it names actions, it handles none
        return files.map { file in
            let text = try! String(contentsOf: file, encoding: .utf8)
            return (text, Set(matches("\"([A-Za-z0-9_.\\-]+)\"", text)))
        }
    }()

    /// The declared functions of the libraries: "library.function".
    static let declared: Set<String> = {
        var names: Set<String> = []
        for path in ["AlkuLoom/Mac/TelegramLibraries.json", "AlkuLoom/Linux/AlkuGramLibraries.json"] {
            let list = try! JSONSerialization.jsonObject(with: Data(contentsOf: sources.appendingPathComponent(path))) as! [[String: Any]]
            for library in list {
                let name = library["name"] as! String
                for function in library["functions"] as! [[String: Any]] {
                    let f = function["name"] as! String
                    names.insert(f.hasPrefix(name + ".") ? f : name + "." + f)
                }
            }
        }
        return names
    }()

    /// The documents the app opens by name, and what they import.
    static let used: Set<String> = {
        var used = Set(documents.keys.filter { name in literals.contains { $0.words.contains(name) } }), queue = Array(used)
        while let name = queue.popLast() {
            for part in matches("^\\s*import\\s+(?:\\w+ from )?\"\\./([A-Za-z0-9_.\\-]+?)(?:\\.loom)?\"", documents[name]!) where documents[part] != nil && used.insert(part).inserted { queue.append(part) }
        }
        return used
    }()

    func testEveryActionHasAHandler() {
        XCTAssertGreaterThan(Self.used.count, 250)
        var missing: [String: [String]] = [:]
        for name in Self.used {
            for call in Set(Self.matches("\\b([A-Za-z][A-Za-z0-9]*\\.[A-Za-z][A-Za-z0-9]*)\\s*\\(", Self.documents[name]!)) where Self.declared.contains(call) {
                let parts = call.split(separator: ".").map(String.init)
                // Either the whole name, or the function's name in a file that puts the library's name before it.
                let handled = Self.literals.contains { file in
                    file.words.contains(call) || file.words.contains(parts[1]) && (file.text.contains("\"\(parts[0]).") || file.words.contains(parts[0]))
                }
                if !handled { missing[call, default: []].append(name) }
            }
        }
        for (call, names) in missing.sorted(by: { $0.key < $1.key }) where Self.unreachable[call] == nil {
            XCTFail("\(call) has no handler: what calls it in \(names.sorted().joined(separator: ", ")).loom does nothing")
        }
        for call in Self.unreachable.keys where missing[call] == nil { XCTFail("\(call) has a handler now: take it off the list") }
    }

    /// A press that ends in the log only is a press that does nothing: `NotHere.tell` shows a toast too.
    func testNothingIsUnavailableInSilence() {
        for file in Self.literals where file.text.contains("not available yet") {
            let lines = file.text.components(separatedBy: "\n").filter { $0.contains("not available yet") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("///") }
            for line in lines { XCTAssertTrue(line.contains("alkugram: \\(what): not available yet"), line) }
        }
        var said: [String] = []
        NotHere.show = { said.append($0) }
        defer { NotHere.show = nil }
        NotHere.tell("a test")
        XCTAssertEqual(said, [NotHere.text])
    }

    /// The handle between the list and the chat took every press in its band, also those on a window or a menu over it.
    func testTheDividerIsUnderWhatLiesOverTheWindow() {
        final class Solid: LoomCoreView { override func hitTest(_ point: CGPoint) -> LoomCoreView? { frame.contains(point) ? self : nil } }
        func view() -> LoomCoreView { LoomCoreView(frame: .zero) }
        let shell = ShellView(list: view(), header: view(), history: view(), input: view(), backdrop: { _ in view() }, border: "#000000", listColor: "#ffffff", chatColor: "#ffffff")
        shell.frame = CGRect(x: 0, y: 0, width: 1112, height: 860)
        let point = CGPoint(x: 390, y: 400)
        XCTAssertFalse(shell.isCovered(point))
        let host = LoomCoreView(frame: shell.bounds)
        shell.overlays += [host]
        XCTAssertFalse(shell.isCovered(point), "an empty container covers nothing")
        host.addSubview(Solid(frame: CGRect(x: 300, y: 300, width: 200, height: 200)))
        XCTAssertTrue(shell.isCovered(point))
        XCTAssertFalse(shell.isCovered(CGPoint(x: 390, y: 700)))
        host.isHidden = true
        XCTAssertFalse(shell.isCovered(point))
    }

    /// What the documents name `icon.*` has a picture: a button without one cannot be seen.
    func testIconsHavePictures() throws {
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.sources.appendingPathComponent("AlkuLoom/Icons/icons.json"))) as! [String: Any]
        let icons = Set((file["icons"] as! [String: Any]).keys)
        // Drawn by the app, or on pages that are not opened here.
        let drawn = Self.literals.reduce(into: Set<String>()) { $0.formUnion($1.words.filter { $0.hasPrefix("icon.") }) }
        let absent: Set<String> = ["icon.chatListAssistant", "icon.chatListAssistantActive", "icon.chatListAssistantMuted", "icon.giftCount", "icon.giftCount1x"]
        for name in Self.used.sorted() {
            for icon in Set(Self.matches("\"(icon\\.[A-Za-z0-9_.]*[A-Za-z0-9])\"", Self.documents[name]!)) where !icons.contains(icon) && !drawn.contains(icon) && !absent.contains(icon) {
                XCTFail("\(icon) in \(name).loom has no picture")
            }
        }
    }

    /// A refused action nobody waits for is told; what goes out by itself, or was never sent, is not.
    @MainActor func testARefusedActionIsTold() async {
        let server = FakeTDServer(), client = TDClient(fake: server)
        var told: [String] = []
        client.onRefused = { told.append($0.string("message") ?? "") }
        for type in ["pinChatMessage", "setChatDraftMessage", "toggleChatIsPinned", "openChat"] { server.fail(type, type + " refused") }
        server.fail("editMessageText", "MESSAGE_NOT_MODIFIED")
        client.send(TDObject("pinChatMessage", ["chat_id": 1, "message_id": 2]))
        client.send(TDObject("setChatDraftMessage", ["chat_id": 1]))
        client.send(TDObject("openChat", ["chat_id": 1]))
        client.send(TDObject("editMessageText", ["chat_id": 1, "message_id": 2]))
        client.send(TDObject("toggleChatIsPinned", ["chat_id": 1])) { _ in }
        client.send(TDObject("leaveChat", ["chat_id": 1])) // agreed to
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(told, ["pinChatMessage refused"])
    }

    /// Code in a message is copied by a click: inline code by itself, a block of it by the strip above it. (Both were dead.)
    @MainActor func testCodeIsCopiedByAClick() throws {
        let text = "Run swift build now\nlet a = 1\nlet b = 2\nand done"
        func entity(_ part: String, _ type: String) -> TDObject {
            let range = (text as NSString).range(of: part)
            return TDObject("textEntity", ["offset": range.location, "length": range.length, "type": ["@type": type, "language": "swift"]])
        }
        let style = MessageText(palette: try XCTUnwrap(Palette.builtIn("day")), incoming: true, font: .systemFont(ofSize: 13), copyLabel: "copy")
        let pieces = style.pieces(text, entities: [entity("swift build", "textEntityTypeCode"), entity("let a = 1\nlet b = 2", "textEntityTypePreCode")])
        let shaped = HostTexts().shape("t", pieces, maxWidth: 400)
        let inline = try XCTUnwrap(shaped.links.first { $0.target == "code:swift build" })
        let block = try XCTUnwrap(shaped.links.first { $0.target == "code:let a = 1\nlet b = 2" })
        XCTAssertFalse(pieces.contains { $0.underline }, "code is no underlined link")
        XCTAssertEqual(block.rect.height, 22)
        XCTAssertGreaterThan(block.rect.minY, inline.rect.minY)
        XCTAssertEqual(MessageText.target(TDObject("textEntityTypeBankCardNumber"), "4242 4242"), "card:4242 4242")
    }
}
