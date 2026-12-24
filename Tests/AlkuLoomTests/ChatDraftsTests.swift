@testable import AlkuLoom
import AlkuCore
import TDClient
import XCTest

final class ChatDraftsTests: XCTestCase {
    typealias Fake = PresenceTests.Fake

    final class Composer { var text = "" }

    func make(shot: Bool = false) -> (Fake, ChatDrafts, Composer) {
        let fake = Fake(shot: shot), composer = Composer()
        let drafts = ChatDrafts(account: fake.account, pane: fake.pane)
        drafts.readText = { composer.text }
        drafts.writeText = { composer.text = $0 }
        fake.pane.onWillSwitch = { drafts.willLeave() }
        fake.pane.onSwitch = { drafts.didOpen($0) }
        fake.pane.onEditDraft = { drafts.editing($0) }
        return (fake, drafts, composer)
    }

    func draftText(_ request: TDObject?) -> String? { request.map { ChatDraft($0.object("draft_message")).text } }

    /// The bug this fixes: a text typed in one chat stayed in the composer of the next one.
    func testATextNeverFollowsToAnotherChat() {
        let (fake, drafts, composer) = make()
        fake.pane.show(10)
        composer.text = "for ten only"
        drafts.textChanged()
        XCTAssertEqual(fake.take("setChatDraftMessage").count, 0, "saved when the chat is left, or after ten seconds")
        fake.pane.show(20)
        XCTAssertEqual(composer.text, "")
        let saved = fake.take("setChatDraftMessage")
        XCTAssertEqual(saved.map { $0.int("chat_id") }, [10])
        XCTAssertEqual(saved.first?.object("draft_message")?.object("content")?.type, "draftMessageContentText")
        XCTAssertEqual(draftText(saved.first), "for ten only")
        fake.pane.show(10)
        XCTAssertEqual(composer.text, "for ten only")
        XCTAssertEqual(fake.take("setChatDraftMessage").count, 0, "nothing changed")
        // Sent: the document empties the field.
        composer.text = ""
        drafts.textChanged()
        let cleared = fake.take("setChatDraftMessage")
        XCTAssertEqual(cleared.count, 1)
        XCTAssertNil(cleared[0].object("draft_message"))
        XCTAssertNil(fake.account.store.chats[10]?.draft)
    }

    func testShotsKeepDraftsApartWithoutSending() {
        let (fake, drafts, composer) = make(shot: true)
        fake.pane.show(10)
        composer.text = "x"
        drafts.textChanged()
        fake.pane.show(20)
        XCTAssertEqual(composer.text, "")
        fake.pane.show(10)
        XCTAssertEqual(composer.text, "x")
        XCTAssertFalse(fake.types.contains("setChatDraftMessage"))
    }

    func testTheReplyIsPartOfTheDraft() {
        let (fake, _, composer) = make()
        fake.pane.show(10)
        fake.pane.setReply(77)
        composer.text = "yes"
        fake.pane.show(20)
        XCTAssertNil(fake.pane.replyTo)
        XCTAssertEqual(fake.take("setChatDraftMessage").first?.object("draft_message")?.object("reply_to")?.int("message_id"), 77)
        fake.pane.show(10)
        XCTAssertEqual(fake.pane.replyTo, 77)
    }

    func testEditingPutsTheDraftAside() {
        let (fake, drafts, composer) = make()
        fake.account.history.insert([TDObject("message", ["id": 5, "chat_id": 10, "is_outgoing": true,
                                                           "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "old"]]])])
        fake.pane.show(10)
        composer.text = "draft"
        fake.pane.setEdit(5)
        XCTAssertEqual(composer.text, "old")
        composer.text = "old, edited"
        drafts.textChanged()
        fake.pane.show(20)
        XCTAssertEqual(draftText(fake.take("setChatDraftMessage").first), "draft", "the edited text is not the chat's draft")
        fake.pane.show(10)
        XCTAssertEqual(composer.text, "draft")
        fake.pane.setEdit(5)
        fake.pane.setEdit(nil)
        XCTAssertEqual(composer.text, "draft")
    }

    func testDraftsFromOtherDevices() {
        let (fake, drafts, composer) = make()
        func update(_ text: String?) -> TDObject {
            TDObject("updateChatDraftMessage", ["chat_id": 10, "draft_message": text.flatMap { ChatDraft(text: $0).td() } ?? NSNull()])
        }
        fake.pane.show(10)
        drafts.handle(update("from the phone"))
        XCTAssertEqual(composer.text, "from the phone")
        composer.text = "from the phone, more"
        drafts.handle(update("phone again"))
        XCTAssertEqual(composer.text, "from the phone, more", "what is being typed wins")
        // This client's own save coming back late does not undo newer typing.
        drafts.save()
        composer.text = "from the phone, more and more"
        drafts.save()
        drafts.handle(update("from the phone, more"))
        XCTAssertEqual(composer.text, "from the phone, more and more")
        drafts.handle(update("from the phone, more and more"))
        drafts.handle(update(nil))
        XCTAssertEqual(composer.text, "")
    }

    func testAVoiceDraftIsLeftAlone() {
        let (fake, _, composer) = make()
        fake.account.store.apply(TDObject("updateChatDraftMessage", ["chat_id": 10, "draft_message": [
            "@type": "draftMessage", "content": ["@type": "draftMessageContentVoiceNote", "file_path": "/x", "duration": 3]]]))
        fake.pane.show(10)
        XCTAssertEqual(composer.text, "")
        fake.pane.show(20)
        XCTAssertFalse(fake.types.contains("setChatDraftMessage"))
    }
}
