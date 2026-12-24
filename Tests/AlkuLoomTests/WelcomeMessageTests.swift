@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// Welcome messages of a group: written in a room, so that nothing typed there can go to the group itself.
@MainActor
final class WelcomeMessageTests: AdminTestCase {
    private func text(_ text: String) -> [String: Any] { ["@type": "inputMessageText", "text": ["@type": "formattedText", "text": text, "entities": [Any]()] as [String: Any]] }
    private func ask(_ type: String, _ fields: [String: Any]) async throws -> TDObject { try await account.client.request(TDObject(type, fields)) }

    func testARoomWritesOnlyWelcomeMessages() async throws {
        let edit = await open(AdminEditPage(admin, group))
        var opened: Int64?
        admin.onWelcome = { opened = $0 }
        edit.open("welcome")
        XCTAssertEqual(opened, group)
        let room = account.replies.room(welcome: group)
        XCTAssertEqual(room, account.replies.room(welcome: group), "one room")
        account.replies.enter(room)
        await wait("asked for") { server.requests("loadChatWelcomeMessages").count == 1 }
        _ = try await ask("sendMessage", ["chat_id": room, "input_message_content": text("Hello")])
        await wait("one") { account.replies.welcome(group).count == 1 && account.history.messages(room).count == 1 }
        XCTAssertEqual(try last("addChatWelcomeMessage").int("chat_id"), group)
        await wait("the row says On") { account.store.chats[group]?.raw.bool("has_welcome_messages") == true }
        _ = try await ask("sendMessageAlbum", ["chat_id": room, "input_message_contents": [text("A"), text("B")]])
        await wait("three") { account.history.messages(room).count == 3 }
        XCTAssertEqual(account.history.messages(room).map(\.text), ["Hello", "A", "B"])
        let id = try XCTUnwrap(account.history.messages(room).first?.id)
        _ = try await ask("editMessageText", ["chat_id": room, "message_id": id, "input_message_content": text("Welcome")])
        await wait("edited") { account.history.messages(room).first?.text == "Welcome" }
        _ = try await ask("deleteMessages", ["chat_id": room, "message_ids": [id], "revoke": true])
        await wait("deleted") { account.history.messages(room).count == 2 }
        do { _ = try await ask("sendMessage", ["chat_id": room, "input_message_content": ["@type": "inputMessagePoll"]]); XCTFail("a poll") } catch {}
        do { _ = try await ask("setChatTitle", ["chat_id": room, "title": "x"]); XCTFail("not here") } catch {}
        for type in ["sendMessage", "sendMessageAlbum", "editMessageText", "deleteMessages"] { XCTAssertEqual(server.requests(type).count, 0, type) }
    }

    func testRowNeedsTheRight() async throws {
        let edit = await open(AdminEditPage(admin, group))
        XCTAssertTrue(rows(edit).contains("welcome"))
        demo.setRights(group, ["changeInfo", "banUsers"])
        await wait("gone") { !rows(edit).contains("welcome") }
    }
}
