import Foundation
@testable import LoomUICore
import XCTest

final class TextEditorTests: XCTestCase {
    private func editor(_ text: String, multiline: Bool = false) -> LoomTextEditor {
        var editor = LoomTextEditor()
        editor.multiline = multiline
        editor.setText(text)
        return editor
    }

    private func type(_ text: String, into editor: inout LoomTextEditor) {
        for character in text { editor.insert(String(character)) }
    }

    private func stops(_ text: String, forward: Bool) -> [Int] {
        let editor = editor(text, multiline: true)
        var at = forward ? 0 : editor.length
        var stops: [Int] = []
        while at != (forward ? editor.length : 0) {
            at = forward ? editor.next(at, .word) : editor.previous(at, .word)
            stops.append(at)
        }
        return stops
    }

    func testTypingGoesWhereTheCaretIs() {
        var editor = editor("ac")
        editor.move(forward: false, .character, extending: false)
        type("b", into: &editor)
        XCTAssertEqual(editor.text, "abc")
        XCTAssertEqual(editor.head, 2)
    }

    func testTypingReplacesTheSelection() {
        var editor = editor("hello world")
        editor.select(from: 6, to: 11)
        editor.insert("there")
        XCTAssertEqual(editor.text, "hello there")
        XCTAssertEqual(editor.selection, NSRange(location: 11, length: 0))
    }

    func testTheCaretStepsOverWholeCharacters() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", accented = "e\u{301}"
        var editor = editor("a" + family + accented)
        XCTAssertEqual(editor.length, 1 + 8 + 2)
        editor.move(forward: false, .character, extending: false)
        XCTAssertEqual(editor.head, 9)
        editor.move(forward: false, .character, extending: false)
        XCTAssertEqual(editor.head, 1)
        editor.select(from: 4, to: 5)
        XCTAssertEqual(editor.selection, NSRange(location: 1, length: 0))
        editor.delete(forward: true, .character)
        XCTAssertEqual(editor.text, "a" + accented)
    }

    func testAMarkTypedAfterALetterJoinsIt() {
        var editor = editor("e")
        editor.insert("\u{301}")
        XCTAssertEqual(editor.text, "e\u{301}")
        XCTAssertEqual(editor.head, 2)
        editor.delete(forward: false, .character)
        XCTAssertEqual(editor.text, "")
    }

    func testWordsStopAtTheirStarts() {
        XCTAssertEqual(stops("one two  three", forward: true), [4, 9, 14])
        XCTAssertEqual(stops("one two  three", forward: false), [9, 4, 0])
        XCTAssertEqual(stops("don't (stop)", forward: true), [6, 7, 11, 12])
        XCTAssertEqual(stops("don't (stop)", forward: false), [11, 7, 6, 0])
        XCTAssertEqual(stops("a\n\nb", forward: true), [1, 2, 3, 4])
        XCTAssertEqual(stops("a\n\nb", forward: false), [3, 2, 1, 0])
        XCTAssertEqual(stops("привет мир", forward: true), [7, 10])
    }

    func testAWordAndAParagraphAreFoundAroundAPlace() {
        let editor = editor("one two\nthree", multiline: true)
        XCTAssertEqual(editor.word(at: 5), NSRange(location: 4, length: 3))
        XCTAssertEqual(editor.word(at: 7), NSRange(location: 4, length: 3))
        XCTAssertEqual(editor.word(at: 13), NSRange(location: 8, length: 5))
        XCTAssertEqual(editor.word(at: 3), NSRange(location: 3, length: 1))
        XCTAssertEqual(editor.paragraph(at: 2), NSRange(location: 0, length: 7))
        XCTAssertEqual(editor.paragraph(at: 10), NSRange(location: 8, length: 5))
        XCTAssertEqual(self.editor("").word(at: 0), NSRange(location: 0, length: 0))
    }

    func testASelectionGrowsAndCollapses() {
        var editor = editor("hello")
        editor.move(forward: false, .character, extending: true)
        editor.move(forward: false, .character, extending: true)
        XCTAssertEqual(editor.selectedText, "lo")
        editor.move(forward: false, .character, extending: false)
        XCTAssertEqual(editor.selection, NSRange(location: 3, length: 0))
        editor.selectAll()
        editor.move(forward: true, .character, extending: false)
        XCTAssertEqual(editor.selection, NSRange(location: 5, length: 0))
        editor.move(to: 1, extending: true)
        XCTAssertEqual(editor.selectedText, "ello")
    }

    func testDeletingTakesCharactersWordsAndSelections() {
        var editor = editor("one two three")
        XCTAssertTrue(editor.delete(forward: false, .word))
        XCTAssertEqual(editor.text, "one two ")
        XCTAssertFalse(editor.delete(forward: true, .character))
        editor.move(to: 0, extending: false)
        XCTAssertFalse(editor.delete(forward: false, .character))
        XCTAssertTrue(editor.delete(forward: true, .word))
        XCTAssertEqual(editor.text, "two ")
        editor.selectAll()
        XCTAssertTrue(editor.delete(forward: false, .word))
        XCTAssertEqual(editor.text, "")
    }

    func testUndoTakesBackAWordAtATime() {
        var editor = editor("")
        type("one two", into: &editor)
        XCTAssertTrue(editor.undo())
        XCTAssertEqual(editor.text, "one ")
        XCTAssertTrue(editor.undo())
        XCTAssertEqual(editor.text, "")
        XCTAssertFalse(editor.undo())
        XCTAssertTrue(editor.redo())
        XCTAssertTrue(editor.redo())
        XCTAssertEqual(editor.text, "one two")
        XCTAssertEqual(editor.head, 7)
        XCTAssertFalse(editor.redo())
    }

    func testUndoSeparatesTypingFromWhatCameBefore() {
        var editor = editor("")
        type("abc", into: &editor)
        editor.delete(forward: false, .character)
        editor.delete(forward: false, .character)
        editor.insert("pasted text")
        editor.undo()
        XCTAssertEqual(editor.text, "a")
        editor.undo()
        XCTAssertEqual(editor.text, "abc")
        editor.move(to: 0, extending: false)
        type("x", into: &editor)
        XCTAssertFalse(editor.canRedo)
        editor.undo()
        XCTAssertEqual(editor.text, "abc")
        XCTAssertEqual(editor.head, 0)
    }

    func testUndoRestoresADeletedSelection() {
        var editor = editor("hello world")
        editor.select(from: 11, to: 6)
        editor.insert("x")
        editor.undo()
        XCTAssertEqual(editor.text, "hello world")
        XCTAssertEqual(editor.selectedText, "world")
        XCTAssertEqual(editor.head, 6)
    }

    func testTextSetFromOutsideKeepsTheCaretAndForgetsUndo() {
        var editor = editor("hello")
        editor.setText("hello there")
        XCTAssertEqual(editor.head, 11)
        editor.move(to: 2, extending: false)
        type("x", into: &editor)
        editor.setText("HEXLLO")
        XCTAssertEqual(editor.head, 3)
        XCTAssertFalse(editor.canUndo)
        editor.setText("")
        XCTAssertEqual(editor.selection, NSRange(location: 0, length: 0))
    }

    func testOneLineTakesNoNewlines() {
        var one = editor("")
        one.insert("a\r\nb\nc\n")
        XCTAssertEqual(one.text, "a b c")
        XCTAssertFalse(one.insert("\n"))
        var many = editor("", multiline: true)
        many.insert("a\r\nb\rc\n")
        XCTAssertEqual(many.text, "a\nb\nc\n")
    }

    func testControlCharactersAreLeftOut() {
        var editor = editor("")
        XCTAssertFalse(editor.insert("\u{1}\u{1B}\u{7F}"))
        XCTAssertFalse(editor.insert(""))
        editor.insert("a\u{0}b\u{1F468}\u{200D}\u{1F469}")
        XCTAssertEqual(editor.text, "ab\u{1F468}\u{200D}\u{1F469}")
    }

    /// Replays an editor's changes on the text they started from.
    private func replay(_ changes: [LoomTextFieldChange], on text: String) -> String {
        changes.reduce(text) { text, change in
            let start = String.Index(utf16Offset: change.range.location, in: text)
            let end = String.Index(utf16Offset: change.range.location + change.range.length, in: text)
            return text.replacingCharacters(in: start..<end, with: change.text)
        }
    }

    func testChangesTellWhatWasReplaced() {
        var editor = editor("aab")
        _ = editor.takeChanges()
        editor.select(from: 1, to: 1)
        editor.insert("a")
        XCTAssertEqual(editor.takeChanges(), [LoomTextFieldChange(range: NSRange(location: 1, length: 0), text: "a")])
        editor.delete(forward: true, .character)
        XCTAssertEqual(editor.takeChanges(), [LoomTextFieldChange(range: NSRange(location: 2, length: 1), text: "")])
        editor.edit(NSRange(location: 0, length: 2), with: "x\u{1F600}")
        XCTAssertEqual(editor.takeChanges(), [LoomTextFieldChange(range: NSRange(location: 0, length: 2), text: "x\u{1F600}")])
        XCTAssertEqual(editor.head, 3)
        editor.setText("x\u{1F600}cb")
        XCTAssertEqual(editor.takeChanges(), [LoomTextFieldChange(range: NSRange(location: 3, length: 0), text: "c")])
    }

    func testUndoAndRedoTellWhatTheyReplace() {
        var editor = editor("one two")
        _ = editor.takeChanges()
        type("aa", into: &editor)
        XCTAssertEqual(editor.text, "one twoaa")
        editor.delete(forward: false, .character)
        editor.delete(forward: false, .character)
        editor.delete(forward: false, .character)
        editor.select(from: 0, to: 3)
        editor.insert("1")
        XCTAssertEqual(editor.text, "1 tw")
        _ = editor.takeChanges()
        var texts = [editor.text]
        while editor.undo() {
            XCTAssertEqual(replay(editor.takeChanges(), on: texts.last!), editor.text)
            texts.append(editor.text)
        }
        XCTAssertEqual(texts, ["1 tw", "one tw", "one twoaa", "one two"])
        while editor.redo() {
            XCTAssertEqual(replay(editor.takeChanges(), on: texts.removeLast()), editor.text)
        }
        XCTAssertEqual(editor.text, "1 tw")
    }

    private func span(_ location: Int, _ length: Int, _ tag: String, grows: Bool = true, picture: Bool = false) -> LoomTextFieldSpan {
        LoomTextFieldSpan(range: NSRange(location: location, length: length),
                          style: LoomTextFieldStyle(bold: !picture, picture: picture ? .init(image: nil, size: CGSize(width: 20, height: 20)) : nil), tag: tag, growsAtEnd: grows)
    }

    private func places(_ editor: LoomTextEditor) -> [String] {
        editor.spans.map { "\($0.tag!) \($0.range.location)+\($0.range.length)" }
    }

    func testStylesMoveWithTheirText() {
        var editor = editor("one two three")
        editor.style([span(4, 3, "b"), span(8, 5, "link", grows: false)])
        editor.edit(NSRange(location: 0, length: 0), with: "ab")
        XCTAssertEqual(places(editor), ["b 6+3", "link 10+5"])
        editor.select(from: 9, to: 9)
        editor.insert("x")
        XCTAssertEqual(places(editor), ["b 6+4", "link 11+5"], "text typed after bold joins it")
        editor.select(from: 16, to: 16)
        editor.insert("y")
        XCTAssertEqual(places(editor), ["b 6+4", "link 11+5"], "text typed after a link does not")
        editor.select(from: 6, to: 6)
        editor.insert("z")
        XCTAssertEqual(places(editor), ["b 7+4", "link 12+5"], "nor does text typed before bold")
        editor.select(from: 13, to: 13)
        editor.insert("-")
        XCTAssertEqual(places(editor), ["b 7+4", "link 12+6"], "text typed inside stays inside")
        editor.edit(NSRange(location: 9, length: 5), with: "")
        XCTAssertEqual(places(editor), ["b 7+2", "link 9+4"], "a cut across both leaves what is left of each")
    }

    func testTypingOverBoldStaysBoldAndNewContentDoesNot() {
        var editor = editor("one two")
        editor.style([span(4, 3, "b"), span(0, 3, "link", grows: false)])
        editor.select(from: 4, to: 7)
        editor.insert("2")
        XCTAssertEqual(places(editor), ["b 4+1", "link 0+3"])
        editor.select(from: 0, to: 3)
        editor.insert("1")
        XCTAssertEqual(places(editor), ["b 2+1"])
        editor.edit(NSRange(location: 0, length: 3), with: "draft", spans: [span(1, 2, "i"), span(4, 9, "long")])
        XCTAssertEqual(places(editor), ["i 1+2", "long 4+1"])
    }

    func testStylesAreUndoneWithTheText() {
        var editor = editor("one two")
        editor.style([span(4, 3, "b")])
        editor.selectAll()
        editor.delete(forward: true, .character)
        XCTAssertEqual(places(editor), [])
        editor.undo()
        XCTAssertEqual(places(editor), ["b 4+3"])
        _ = editor.takeChanges()
        editor.undo()
        XCTAssertEqual(places(editor), [])
        XCTAssertEqual(editor.text, "one two", "styling is a step of its own")
        XCTAssertEqual(editor.takeChanges(), [LoomTextFieldChange(range: NSRange(location: 0, length: 0), text: "")])
        editor.redo()
        XCTAssertEqual(places(editor), ["b 4+3"])
        editor.redo()
        XCTAssertEqual(editor.text, "")
    }

    func testAPictureIsWholeOrGone() {
        var editor = editor("a\u{1F600}b")
        editor.style([span(1, 2, "p", picture: true)])
        editor.select(from: 3, to: 3)
        editor.insert("c")
        XCTAssertEqual(places(editor), ["p 1+2"])
        editor.select(from: 1, to: 1)
        editor.insert("c")
        XCTAssertEqual(places(editor), ["p 2+2"])
        editor.select(from: 4, to: 4)
        editor.delete(forward: false, .character)
        XCTAssertEqual(places(editor), [])
        editor.undo()
        XCTAssertEqual(places(editor), ["p 2+2"])
    }

    func testAPagesCorrectionKeepsTheStylesAroundIt() {
        var editor = editor("one two three")
        editor.style([span(0, 3, "a"), span(4, 3, "b"), span(8, 5, "c")])
        editor.setText("one 2 three")
        XCTAssertEqual(places(editor), ["a 0+3", "c 6+5"])
    }

    func testTakingAStyleOffTheMiddleSplitsIt() {
        XCTAssertEqual(span(0, 9, "b").pieces(outside: NSRange(location: 3, length: 3)), [span(0, 3, "b"), span(6, 3, "b")])
        XCTAssertEqual(span(0, 9, "b").pieces(outside: NSRange(location: 0, length: 9)), [])
        XCTAssertEqual(span(0, 9, "b").pieces(outside: NSRange(location: 9, length: 2)), [span(0, 9, "b")])
    }
}
