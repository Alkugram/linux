@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient
import XCTest

@MainActor
final class TextSelectionTests: XCTestCase {
    private let font = LoomShapedFont.systemFont(ofSize: 13)
    private let black = RGBA(0, 0, 0)

    private func geometry(_ pieces: [TextPiece], width: CGFloat = 200) throws -> TextGeometry {
        try XCTUnwrap(HostTexts().shape("t", pieces, maxWidth: width).geometry)
    }

    // MARK: Where characters are

    func testPlacesAndHighlight() throws {
        let text = "First line of words that wraps somewhere\n\nПривет 👩‍👩‍👧 end"
        let geometry = try geometry([TextPiece(text, font, black)], width: 120)
        XCTAssertEqual(geometry.index(at: CGPoint(x: 0, y: -5)), 0)
        XCTAssertEqual(geometry.index(at: CGPoint(x: 0, y: 1000)), geometry.length)
        // Every character is found where it is highlighted.
        var at = 0
        while at < geometry.length {
            let next = geometry.after(at)
            if let rect = geometry.rects(at..<next).first, rect.width > 1 {
                XCTAssertEqual(geometry.index(at: CGPoint(x: rect.minX + 0.3, y: rect.midY)), at)
                XCTAssertEqual(geometry.character(at: CGPoint(x: rect.midX, y: rect.midY)), at)
            }
            at = next
        }
        let all = geometry.rects(0..<geometry.length)
        XCTAssertGreaterThan(all.count, 2)
        XCTAssertEqual(all[0].maxY, all[1].minY, accuracy: 0.01, "lines after each other touch")
        XCTAssertNil(geometry.character(at: CGPoint(x: 119.9, y: all.last!.midY)))
        // A family is one character.
        let family = (text as NSString).range(of: "👩‍👩‍👧")
        XCTAssertEqual(geometry.whole(family.location + 3), family.location)
        XCTAssertEqual(geometry.after(family.location), NSMaxRange(family))
    }

    func testWordsAndParagraphs() throws {
        let block = TextBlock(id: 1, color: black)
        let geometry = try geometry([TextPiece("Two words, ", font, black), TextPiece("https://a.b/c", font, black, link: "url:https://a.b/c"), TextPiece("\n", font, black),
                                     TextPiece("one\ntwo", font, black, block: block), TextPiece("\nlast one", font, black)])
        func string(_ range: Range<Int>) -> String { (geometry.text as NSString).substring(with: NSRange(range)) }
        XCTAssertEqual(string(geometry.word(at: 5)), "words")
        XCTAssertEqual(string(geometry.word(at: 9)), ",")
        XCTAssertEqual(string(geometry.word(at: 14)), "https://a.b/c")
        XCTAssertEqual(string(geometry.paragraph(at: 5)), "Two words, https://a.b/c")
        XCTAssertEqual(string(geometry.paragraph(at: 26)), "one\ntwo", "a quote is taken whole")
        XCTAssertEqual(string(geometry.paragraph(at: geometry.length)), "last one")
    }

    func testReplacedPieces() throws {
        var date = TextPiece("tomorrow", font, black)
        date.source = "1 May"
        let geometry = try geometry([TextPiece("At ", font, black), date, TextPiece(" then", font, black)])
        XCTAssertEqual(geometry.text, "At tomorrow then")
        XCTAssertEqual(geometry.source(0..<2), 0..<2)
        XCTAssertEqual(geometry.source(5..<13), 3..<10, "a date counts whole")
        XCTAssertEqual(geometry.source(12..<16), 9..<13)
        XCTAssertEqual(geometry.shown(9..<13), 12..<16)
        XCTAssertEqual(geometry.shown(4..<5), 3..<11)
    }

    func testOutline() {
        XCTAssertEqual(SelectionOutline.svg([CGRect(x: 0, y: 0, width: 10, height: 10)], radius: 0).filter { $0 == "Q" }.count, 4)
        // Two lines of one width make one box, of two widths a shape with more corners.
        let same = SelectionOutline.svg([CGRect(x: 0, y: 0, width: 50, height: 10), CGRect(x: 0, y: 10, width: 50, height: 10)], radius: 2)
        XCTAssertEqual(same.filter { $0 == "Q" }.count, 4)
        let step = SelectionOutline.svg([CGRect(x: 20, y: 0, width: 50, height: 10), CGRect(x: 0, y: 10, width: 40, height: 10)], radius: 2)
        XCTAssertEqual(step.filter { $0 == "Q" }.count, 8)
        XCTAssertEqual(step.filter { $0 == "M" }.count, 1)
    }

    // MARK: The selection

    private var folder: URL!
    private var account: Account!
    private var history: ChatHistoryLibrary!
    private var selection: HistorySelection!

    private func open(_ chat: Int64 = 2001) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("select-\(UUID().uuidString)")
        let demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        history.loadsFromServer = false
        history.width = 700
        account.history.insert(Demo.messages())
        selection = HistorySelection(history)
        history.onPublished = { [selection] in selection?.check() }
        history.show(chat)
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        (account, history, selection) = (nil, nil, nil)
    }

    private func place(_ message: Int64) throws -> (row: Int, text: Int) {
        let row = try XCTUnwrap(history.textRows.first { history.selectables[$0]!.contains { $0.message.id == message } })
        return (row, history.selectables[row]!.firstIndex { $0.message.id == message }!)
    }

    func testPartOfAMessageKeepsItsFormatting() throws {
        try open()
        let at = try place(50_001) // "Formatting check: bold, italic, …"
        selection.begin(at.row, at.text, 20, unit: .word)
        XCTAssertEqual(selection.content { _ in "" }.text, "bold")
        XCTAssertEqual(selection.content { _ in "" }.entities.first?.object("type")?.type, "textEntityTypeBold")
        selection.extend(at.row, at.text, 26)
        XCTAssertEqual(selection.content { _ in "" }.text, "bold, italic", "a drag goes on by words")
        selection.extend(at.row, at.text, 12)
        XCTAssertEqual(selection.content { _ in "" }.text, "check: bold", "and back over the first word")
        XCTAssertEqual(selection.quote?.range, 11..<22)
        XCTAssertEqual(selection.quote?.message.id, 50_001)
        let fields = try XCTUnwrap(selection.interactions()["\(at.row)"])
        XCTAssertTrue(fields["sp"]?.asString?.hasPrefix("M") == true)
        XCTAssertEqual(fields["sw"]?.asDouble, 700)
    }

    func testStepsByCharacters() throws {
        try open()
        let at = try place(50_001)
        selection.begin(at.row, at.text, 18, unit: .character)
        XCTAssertTrue(selection.isEmpty)
        selection.extend(at.row, at.text, 20)
        selection.step(1)
        XCTAssertEqual(selection.content { _ in "" }.text, "bol")
        selection.step(-1)
        XCTAssertEqual(selection.content { _ in "" }.text, "bo")
    }

    func testAcrossMessages() throws {
        try open()
        let a = try place(50_001), b = try place(50_004)
        selection.begin(b.row, b.text, 21, unit: .character) // upwards
        selection.extend(a.row, a.text, 18)
        XCTAssertEqual(selection.parts.map(\.text.message.id), [50_001, 50_002, 50_003, 50_004])
        let text = selection.content { $0.isOutgoing ? "Me" : "Marina" }
        XCTAssertTrue(text.text.hasPrefix("Marina, ["))
        XCTAssertTrue(text.text.contains("]\n...bold, italic"))
        XCTAssertTrue(text.text.contains("\n\nMe, ["))
        XCTAssertTrue(text.text.hasSuffix("As the Mac draws it:..."))
        XCTAssertTrue(text.entities.contains { $0.object("type")?.type == "textEntityTypeTextUrl" })
        XCTAssertNil(selection.quote, "a quote is of one message")
        XCTAssertEqual(selection.interactions().count, 4)
    }

    func testStaysWhileTheTextIsTheSame() throws {
        try open()
        let at = try place(50_001)
        selection.begin(at.row, at.text, 20, unit: .word)
        history.publish()
        XCTAssertFalse(selection.isEmpty)
        account.history.apply(TDObject("updateMessageContent", ["chat_id": 2001 as Int64, "message_id": 50_001 as Int64,
                                                                "new_content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "Other"]]]))
        history.publish()
        XCTAssertTrue(selection.isEmpty)
        selection.begin(at.row, at.text, 1, unit: .word)
        XCTAssertFalse(selection.isEmpty)
        history.show(3001)
        XCTAssertTrue(selection.isEmpty)
    }

    func testCaptionsAndLinks() throws {
        try open()
        XCTAssertTrue(history.textRows.contains { history.selectables[$0]!.contains { $0.message.text == "Sunset from the office window" } })
        let at = try place(50_002)
        selection.begin(at.row, at.text, 10, unit: .word)
        XCTAssertEqual(selection.link, "url:https://telegram.org")
        history.show(3001)
        XCTAssertTrue(history.textRows.contains { history.selectables[$0]!.contains { $0.message.content?.object("document") != nil || $0.message.content?.object("audio") != nil } })
    }

    func testBigEmojiIsSelectedAndGreyWithoutTheKeys() throws {
        try open()
        let row = try XCTUnwrap(history.textRows.first { history.selectables[$0]!.contains { $0.message.text == "👋😄" } })
        selection.begin(row, 0, 0, unit: .character)
        selection.extend(row, 0, 4)
        XCTAssertEqual(selection.content { _ in "" }.text, "👋😄")
        let own = selection.interactions()["\(row)"]?["sc"]?.asString
        XCTAssertEqual(own, history.palette["selectTextBubble_incoming"].hex)
        var told = 0
        selection.onChange = { told += 1 }
        selection.isInactive = true
        XCTAssertEqual(told, 1)
        XCTAssertEqual(selection.interactions()["\(row)"]?["sc"]?.asString, HistorySelection.inactive.hex)
        // Beside the emoji a drag takes whole messages.
        let text = history.selectables[row]![0]
        XCTAssertFalse(history.isBeside(row: row, at: CGPoint(x: text.frame.midX, y: text.frame.midY)))
        XCTAssertTrue(history.isBeside(row: row, at: CGPoint(x: text.frame.maxX + 150, y: text.frame.midY)))
    }

    func testADragTakesWholeMessages() throws {
        try open()
        let pane = ChatPaneLibrary(account: account, avatars: history.avatars, strings: history.strings)
        let actions = ChatActions(account: account, strings: history.strings, pane: pane, history: history, menu: MenuOverlay())
        let ids = actions.selectableIds
        actions.dragSelection(from: ids[4], to: ids[2], begins: true)
        XCTAssertEqual(actions.selected, Array(ids[2...4]))
        actions.dragSelection(from: ids[4], to: ids[5], begins: false)
        XCTAssertEqual(actions.selected, Array(ids[4...5]), "what the drag left is as before")
        // From a selected message a drag lets go.
        actions.dragSelection(from: ids[5], to: ids[6], begins: true)
        XCTAssertEqual(actions.selected ?? [], [ids[4]])
    }

    func testRowStatesGoTogether() {
        let states = RowStates()
        var last: Value = .null
        states.onChange = { last = $0 }
        states.set("text", ["1": ["sp": .string("M")]])
        states.set("focus", ["1": ["fo": .int(1)], "2": ["fo": .int(1)]])
        guard case let .record(rows) = last, case let .record(row)? = rows["1"] else { return XCTFail() }
        XCTAssertEqual(row["sp"]?.asString, "M")
        XCTAssertEqual(row["fo"]?.asDouble, 1)
        states.set("text", [:])
        states.set("focus", [:])
        XCTAssertEqual(last, .record([:]))
    }
}
