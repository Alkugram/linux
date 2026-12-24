@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// The composer's text tools against a fake TDLib: formatting a field, link previews, quotes, edits.
final class TextToolsTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var pane: ChatPaneLibrary!
    let chat: Int64 = 2001

    override func setUpWithError() throws {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("text-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        for update in Demo.updates() { account.store.apply(update) }
        for message in Demo.messages() { account.history.insert([message]) }
        pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings: Strings.shared)
        pane.onEditDraft = { [unowned self] in pane.field.set($0 ?? FormattedText()) }
        pane.link.delay = 0
        server.on("getLinkPreview") { request in
            let text = request.object("text")?.string("text") ?? ""
            guard text.contains("a.example") || text.contains("b.example") else { return TDObject("error", ["code": 404, "message": "No preview"]) }
            return TDObject("linkPreview", ["url": text.contains("a.example") ? "https://a.example/" : "https://b.example/", "display_url": "example", "site_name": "Example", "title": "A page",
                                            "has_large_media": true, "show_large_media": false, "show_above_text": false])
        }
        pane.show(chat)
        server.reset()
    }

    override func tearDown() {
        for request in server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [], request.type) }
    }

    var sent: [TDObject] { server.requests("sendMessage") }
    func content(_ request: TDObject?) -> FormattedText { FormattedText(request?.object("input_message_content")?.object("text")) }

    // MARK: The field

    func testFormattingFollowsEditsAndUndo() {
        let text = PlainComposerText(), field = ComposerField(text), formatting = ComposerFormatting(field)
        field.insert("👋🏽 hello world")
        XCTAssertFalse(formatting.run(.link), "nothing is selected")
        field.selection = 5..<10
        XCTAssertTrue(formatting.run(.bold))
        XCTAssertTrue(formatting.isOn(.bold))
        XCTAssertEqual(field.selection, 5..<10)
        // Text before it moves it, at its end joins it, after a link does not.
        field.selection = 0..<0
        field.insert("🎉")
        XCTAssertEqual(field.content.runs, [TextRun(.bold, 7..<12)])
        field.selection = 12..<12
        field.insert("!")
        XCTAssertEqual(field.content.runs, [TextRun(.bold, 7..<13)])
        field.selection = 9..<10
        field.insert("")
        XCTAssertEqual(field.content.runs, [TextRun(.bold, 7..<12)])
        text.undo(); text.undo()
        XCTAssertEqual(field.content.runs, [TextRun(.bold, 7..<12)])
        text.undo(); text.undo()
        XCTAssertTrue(field.content.runs.isEmpty)
        text.redo()
        XCTAssertEqual(field.content.runs, [TextRun(.bold, 5..<10)])
        field.selection = 5..<10
        formatting.askLink = { text, url, done in
            XCTAssertEqual(text, "hello")
            XCTAssertNil(url)
            done("hi", "https://a.b")
        }
        formatting.run(.link)
        XCTAssertEqual(field.text, "👋🏽 hi world")
        field.insert("X")
        XCTAssertEqual(field.text, "👋🏽 X world")
        XCTAssertTrue(field.content.runs.isEmpty)
    }

    func testAStyleForWhatIsTypedNext() {
        let field = ComposerField(), formatting = ComposerFormatting(field)
        field.insert("🎉 a ")
        formatting.run(.bold)
        formatting.run(.italic)
        field.insert("b")
        field.insert("c")
        XCTAssertEqual(field.content.runs, [TextRun(.bold, 5..<7), TextRun(.italic, 5..<7)])
        // Off again at the end of it; the other style goes on.
        formatting.run(.bold)
        field.insert("d")
        field.insert("e")
        XCTAssertEqual(field.content.runs, [TextRun(.italic, 5..<9), TextRun(.bold, 5..<7)])
        // A moved caret forgets it.
        formatting.run(.underline)
        field.selection = 0..<0
        field.insert("x")
        XCTAssertEqual(field.content.runs, [TextRun(.italic, 6..<10), TextRun(.bold, 6..<8)])
    }

    func testAnAnswerForAnotherTextIsDropped() {
        let field = ComposerField(), formatting = ComposerFormatting(field)
        field.insert("hello")
        field.selection = 0..<5
        var answer: ((String, String) -> Void)?
        formatting.askLink = { answer = $2 }
        formatting.run(.link)
        field.set("another chat's text")
        answer?("hello", "https://a.b")
        XCTAssertEqual(field.text, "another chat's text")
    }

    func testCommandsAndShortcuts() {
        let field = ComposerField(), formatting = ComposerFormatting(field)
        field.insert("one two")
        XCTAssertEqual(formatting.commands, [])
        field.selection = 0..<3
        XCTAssertEqual(formatting.commands, [.strikethrough, .underline, .spoiler, .code, .italic, .bold, .link, .date, .quote])
        formatting.run(.quote)
        XCTAssertEqual(formatting.commands.first, .clear)
        XCTAssertEqual(formatting.commands.last, .collapse)
        var told: [Bool] = []
        formatting.onCollapse = { told.append($0) }
        formatting.run(.collapse)
        XCTAssertEqual(field.content.runs.first?.style, .quote(collapsed: true))
        formatting.run(.collapse)
        XCTAssertEqual(told, [true, false])
        formatting.run(.clear)
        XCTAssertTrue(field.content.runs.isEmpty)
        for (letter, shift, command) in [("b", false, ComposerFormatting.Command.bold), ("i", false, .italic), ("i", true, .quote), ("u", true, .underline), ("U", true, .underline), ("u", false, .link),
                                         ("x", true, .strikethrough), ("k", true, .code), ("p", true, .spoiler), ("\\", false, .clear)] {
            XCTAssertEqual(ComposerFormatting.Command(shortcut: letter, shift: shift), command)
        }
        for (letter, shift) in [("x", false), ("c", false), ("k", false), ("b", true), ("", false)] { XCTAssertNil(ComposerFormatting.Command(shortcut: letter, shift: shift)) }
    }

    func testMarkdownIsReadWhenSending() {
        pane.field.set("say **hi**")
        XCTAssertTrue(pane.submit())
        XCTAssertEqual(content(sent.first), FormattedText("say hi", runs: [TextRun(.bold, 4..<6)]))
    }

    // MARK: Link previews

    func testALinksPreviewIsShownAndChosen() {
        pane.field.set("look at a.example/page")
        XCTAssertEqual(pane.accessory, .link)
        XCTAssertEqual(pane.replyRecord().record?["name"]?.asString, "Example")
        XCTAssertEqual(pane.inputHeight, 24 + 40 + 48)
        // The same link again asks nothing.
        let asked = server.requests("getLinkPreview").count
        pane.field.insert(" now")
        XCTAssertEqual(server.requests("getLinkPreview").count, asked)
        pane.link.setAbove(true)
        pane.link.setLarge(true)
        pane.submit()
        let options = sent.first?.object("input_message_content")?.object("link_preview_options")
        XCTAssertEqual(options?.bool("show_above_text"), true)
        XCTAssertEqual(options?.bool("force_large_media"), true)
        XCTAssertEqual(options?.string("url"), "https://a.example/")
        XCTAssertNil(pane.accessory)
        // The next message begins anew, and an untouched preview is TDLib's own business.
        pane.field.set("b.example")
        XCTAssertFalse(pane.link.options.aboveText)
        pane.submit()
        XCTAssertNil(sent.last?.object("input_message_content")?.object("link_preview_options"))
    }

    func testARemovedPreviewStaysAwayForItsLink() {
        pane.setReply(77)
        pane.field.set("a.example")
        pane.dismissAccessory()
        XCTAssertEqual(pane.accessory, .reply, "the reply was under it")
        pane.field.insert(" and more")
        XCTAssertEqual(pane.accessory, .reply)
        pane.submit()
        XCTAssertEqual(sent.first?.object("input_message_content")?.object("link_preview_options")?.bool("is_disabled"), true)
        pane.field.set("no page at c.example")
        XCTAssertNil(pane.accessory)
        XCTAssertFalse(pane.link.options.disabled)
    }

    func testLinksAreFound() {
        func links(_ text: String) -> [String] { ComposerLink.links(FormattedText(text)) }
        XCTAssertEqual(links("see https://a.b/c?d=1, or telegram.org."), ["https://a.b/c?d=1,", "telegram.org"])
        XCTAssertEqual(links("пример.рф и t.me/x"), ["пример.рф", "t.me/x"])
        XCTAssertEqual(links("3.14 is not one, nor me@mail.com nor a..b"), [])
        XCTAssertEqual(ComposerLink.links(FormattedText("here", runs: [TextRun(.link("https://x.y"), 0..<4)])), ["https://x.y"])
        XCTAssertEqual(ComposerLink.links(FormattedText("a.example", runs: [TextRun(.code, 0..<9)])), [])
    }

    func testASecretChatsLinksWaitForTheUsersYes() {
        var allowed: Bool?
        pane.link.allowsSecret = { allowed }
        let content = FormattedText("a.example")
        pane.link.onAnswer = { [unowned self] in pane.link.update(content, secret: true, allowed: true) }
        pane.link.update(content, secret: true, allowed: true)
        for answer in [false, true] {
            XCTAssertTrue(server.requests("getLinkPreview").isEmpty)
            XCTAssertEqual(pane.link.chosen?.disabled, true)
            allowed = answer
            pane.link.lookAgain()
        }
        XCTAssertNotNil(pane.link.preview)
        // Taken back: the preview goes, and the message goes without one.
        allowed = false
        pane.link.lookAgain()
        XCTAssertNil(pane.link.preview)
        XCTAssertEqual(pane.link.chosen?.disabled, true)
    }

    // MARK: Replies

    func testAQuoteAndAReplyFromAnotherChat() throws {
        let other = try XCTUnwrap(account.history.messages(3001).last { !MessageMenu.copyText($0).isEmpty })
        let text = ChatPaneLibrary.formatted(other)
        pane.setReply(other.id, quote: SendOptions.Quote(text, 0..<4), from: 3001, message: other)
        XCTAssertEqual(pane.replyRecord().record?["text"]?.asString, text.slice(0, 4).text)
        pane.field.set("yes")
        pane.submit()
        let reply = sent.first?.object("reply_to")
        XCTAssertEqual(reply?.type, "inputMessageReplyToExternalMessage")
        XCTAssertEqual(reply?.int("chat_id"), 3001)
        XCTAssertEqual(reply?.object("quote")?.int("position"), 0)
        XCTAssertNil(pane.accessory)
    }

    // MARK: Edits

    func add(_ id: Int64, _ content: [String: Any]) {
        account.history.insert([TDObject(["@type": "message", "id": id, "chat_id": chat, "date": 2_000_000_000, "is_outgoing": true,
                                          "sender_id": ["@type": "messageSenderUser", "user_id": account.store.myId ?? 1], "content": content] as [String: Any])])
    }

    func testEditsKeepFormattingAndThePreviewsPlace() {
        let text = FormattedText("see a.example\nlet a = 1", runs: [TextRun(.italic, 0..<3), TextRun(.pre("swift"), 14..<23)])
        add(990_001, ["@type": "messageText", "text": text.td, "link_preview": ["@type": "linkPreview", "url": "https://a.example/", "site_name": "Example", "has_large_media": true] as [String: Any],
                      "link_preview_options": ["@type": "linkPreviewOptions", "url": "https://a.example/", "show_above_text": true] as [String: Any]])
        pane.setEdit(990_001)
        XCTAssertEqual(pane.field.text, "see a.example\n```swift\nlet a = 1\n```")
        XCTAssertEqual(pane.accessory, .link)
        pane.field.selection = 0..<0
        pane.field.insert("do ")
        XCTAssertTrue(pane.submit())
        let edit = server.requests("editMessageText").first
        XCTAssertEqual(content(edit), FormattedText("do see a.example\nlet a = 1", runs: [TextRun(.italic, 3..<6), TextRun(.pre("swift"), 17..<26)]))
        XCTAssertEqual(edit?.object("input_message_content")?.object("link_preview_options")?.bool("show_above_text"), true)
        XCTAssertNil(pane.editing)
        XCTAssertNil(pane.accessory)
    }

    func testARemovedPreviewIsNotBroughtBackByAnEdit() {
        add(990_002, ["@type": "messageText", "text": FormattedText("a.example").td, "link_preview_options": ["@type": "linkPreviewOptions", "is_disabled": true] as [String: Any]])
        pane.setEdit(990_002)
        XCTAssertEqual(pane.accessory, .edit)
        pane.field.insert("!")
        pane.submit()
        XCTAssertEqual(server.requests("editMessageText").first?.object("input_message_content")?.object("link_preview_options")?.bool("is_disabled"), true)
    }

    func testACaptionAndItsMedia() throws {
        add(990_003, ["@type": "messagePhoto", "photo": ["@type": "photo", "sizes": [Any]()] as [String: Any], "caption": FormattedText("a.example").td, "show_caption_above_media": true])
        pane.setEdit(990_003)
        XCTAssertEqual(pane.accessory, .edit, "a caption has no link preview")
        XCTAssertTrue(pane.editHasMedia)
        XCTAssertTrue(pane.editCaptionAbove)
        pane.field.clear()
        XCTAssertTrue(pane.submit(), "a caption may be emptied")
        XCTAssertEqual(server.requests("editMessageCaption").first?.bool("show_caption_above_media"), true)
        // Another file in its place.
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("replacement-\(UUID().uuidString).txt").path
        try Data("hello".utf8).write(to: URL(fileURLWithPath: path))
        pane.setEdit(990_003)
        pane.setEditMedia(OutgoingFile(path: path), asFile: true)
        XCTAssertEqual(pane.replyRecord().record?["text"]?.asString, (path as NSString).lastPathComponent)
        XCTAssertTrue(pane.submit())
        let done = expectation(description: "sent")
        func look() { server.requests("editMessageMedia").isEmpty ? DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: look) : done.fulfill() }
        look()
        wait(for: [done], timeout: 10)
        let media = server.requests("editMessageMedia").first
        XCTAssertEqual(media?.object("input_message_content")?.type, "inputMessageDocument")
        XCTAssertEqual(media?.object("input_message_content")?.object("caption")?.string("text"), "a.example")
        XCTAssertNil(pane.editMedia)
    }

    func testTheLastOwnMessages() {
        add(990_010, ["@type": "messageText", "text": FormattedText("mine").td])
        XCTAssertEqual(pane.lastOwnMessages(1).map(\.id), [990_010])
        add(990_011, ["@type": "messageSticker"])
        XCTAssertEqual(pane.lastOwnMessages(1).map(\.id), [990_010])
    }

    func testWhatALinkIs() {
        XCTAssertEqual(InputURL.detect("telegram.org"), "http://telegram.org")
        XCTAssertEqual(InputURL.detect("https://a.b/c"), "https://a.b/c")
        XCTAssertEqual(InputURL.detect("tg://resolve?domain=x"), "tg://resolve?domain=x")
        for bad in ["", "hello", "javascript:alert(1)", "two words.com", "file:///etc", "tg://", "https://", "https://a b"] { XCTAssertNil(InputURL.detect(bad), bad) }
    }
}
private extension Value { var record: LoomRecord? { if case let .record(record) = self { return record } else { return nil } } }
