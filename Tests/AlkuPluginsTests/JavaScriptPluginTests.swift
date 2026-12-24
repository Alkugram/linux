import AlkuCore
@testable import AlkuPluginKit
@testable import AlkuPlugins
import Foundation
import TDClient
import XCTest

/// The API as the Mac's plugins use it.
final class JavaScriptPluginTests: PluginCase {
    func testTheExamplesWork() throws {
        for example in plugins.examples {
            let offer = try XCTUnwrap(plugins.offer(example.source, from: "Examples"))
            XCTAssertTrue(plugins.install(offer, enable: true))
        }
        wait("both run") { plugins.items().filter(\.isRunning).count == 2 }
        XCTAssertEqual(item("commands")?.permissions, [.outgoing])
        XCTAssertEqual(item("keywords")?.permissions, [.incoming, .menu, .notify])
        XCTAssertEqual(outgoing(".calc 2+2*3"), .send("2+2*3 = 8"))
        XCTAssertEqual(outgoing(".rev abc"), .send("cba"))
        XCTAssertEqual(outgoing("hello"), .send("hello"))
        incoming("Это СРОЧНО!")
        wait("a notice") { !notes.isEmpty }
        XCTAssertEqual(notes, ["Ключевые слова: ⚡️ Chat -1009 — Chat 5: Это СРОЧНО!"])
    }

    func testTheSendHookChangesCancelsAndWaits() throws {
        try install("""
            AlkuGram.onOutgoing(function (t, chat) {
              if (t === "stop") return false;
              if (t === "throw") throw new Error("boom");
              if (t === "wait") return sleep(50).then(function () { return "waited in " + chat.type + " " + chat.id; });
              if (t === "reject") return Promise.reject(new Error("no luck"));
              if (t === "never") return new Promise(function () {});
              return t + "!";
            }, { timeout: 1000 });
            AlkuGram.onOutgoing(function (t) { return t + "?"; });
            """)
        XCTAssertTrue(plugins.wantsOutgoing(5))
        XCTAssertEqual(outgoing("a"), .send("a!?"))
        XCTAssertEqual(outgoing("stop"), .cancelled)
        XCTAssertEqual(outgoing("throw"), .send("throw?"), "a handler that throws is passed over")
        XCTAssertTrue(error().contains("boom"), error())
        XCTAssertEqual(outgoing("wait"), .send("waited in private 5?"))
        guard case .failed(let rejected) = outgoing("reject") else { return XCTFail("a rejected promise keeps the text") }
        XCTAssertTrue(rejected.contains("no luck"), rejected)
        guard case .failed(let late) = outgoing("never") else { return XCTFail("a promise without an answer keeps the text") }
        XCTAssertTrue(late.contains("1 s"), late)
    }

    func testTextsKeepTheirOrder() throws {
        try install("AlkuGram.onOutgoing(function (t) { return t === \"slow\" ? sleep(200).then(function () { return t; }) : t; });")
        var sent: [String] = []
        for text in ["slow", "b", "c"] { plugins.processOutgoing(text, chat: 5, reply: nil) { if case .send(let text) = $0 { sent.append(text) } } }
        wait("all three") { sent.count == 3 }
        XCTAssertEqual(sent, ["slow", "b", "c"])
    }

    func testAMessageSentWhileAPluginStartsWaitsForIt() throws {
        try install("AlkuGram.onOutgoing(function (t) { return t.toUpperCase(); });", runs: false)
        XCTAssertTrue(plugins.wantsOutgoing(5))
        XCTAssertEqual(outgoing("early"), .send("EARLY"))
    }

    func testMenuItemsSendAndReact() throws {
        server.on("getMessage") { TDObject("message", ["id": $0.int("message_id")!, "chat_id": $0.int("chat_id")!, "topic_id": ["@type": "messageTopicForum", "forum_topic_id": 4],
                                                       "interaction_info": ["@type": "messageInteractionInfo", "reactions": ["@type": "messageReactions", "reactions": [["@type": "messageReaction", "is_chosen": true, "type": ["@type": "reactionTypeEmoji", "emoji": "👎"]]]]]]) }
        try install("AlkuGram.addMessageAction(\"Do\", function (m) { AlkuGram.toast(m.text + m.id); AlkuGram.copy(m.text); AlkuGram.sendMessage(m.chatId, \"re\", m.id); AlkuGram.react(m.chatId, m.id, \"👍\"); });")
        let message = HistoryMessage(TDObject("message", ["id": Int64(7) << 20, "chat_id": 5, "date": 1, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "hey"]]]))
        let actions = plugins.actions(for: message)
        XCTAssertEqual(actions.map(\.title), ["Do"])
        actions.first?.run(message)
        wait("everything is done") { !toasts.isEmpty && server.requests("addMessageReaction").count == 1 && server.requests("sendMessage").count == 1 }
        XCTAssertEqual(toasts, ["t: hey7"])
        XCTAssertEqual(copied, ["hey"])
        let file = HistoryMessage(TDObject("message", ["id": Int64(8) << 20, "chat_id": 5, "date": 1, "content": ["@type": "messageDocument", "caption": ["@type": "formattedText", "text": "look"], "document": ["@type": "document", "file_name": "a.pdf"]]]))
        plugins.actions(for: file).first?.run(file)
        wait("the second") { toasts.count == 2 }
        XCTAssertEqual(toasts.last, "t: look8", "the caption, not the file's name")
        XCTAssertEqual(server.requests("removeMessageReaction").first?.object("reaction_type")?.string("emoji"), "👎")
        XCTAssertEqual(server.requests("sendMessage").first?.object("reply_to")?.int("message_id"), 7 << 20)
        XCTAssertEqual(server.requests("sendMessage").first?.object("topic_id")?.int("forum_topic_id"), 4)
        try assertFits()
    }

    func testStorageSettingsAndDialogs() throws {
        dialogAnswer = "typed"
        try install("""
            AlkuGram.storage.set("n", (AlkuGram.storage.get("n") || 0) + 1);
            AlkuGram.settings([
              { type: "header", text: "Main" },
              { type: "switch", key: "on", text: "Switch", default: true, onChange: function (v) { AlkuGram.toast("on " + v); } },
              { type: "text", text: "Ask", onClick: function () { AlkuGram.ui.prompt("Title", "Text").then(function (v) { AlkuGram.toast("got " + v + " n" + AlkuGram.storage.get("n")); }); } }]);
            """)
        XCTAssertEqual(item()?.hasSettings, true)
        var rows: [[String: Any]]?
        plugins.settings("t") { rows = $0 }
        wait("rows") { rows != nil }
        XCTAssertEqual(rows?.map { $0["type"] as? String }, ["header", "switch", "text"])
        XCTAssertEqual(rows?[1]["value"] as? Bool, true)
        plugins.setSetting("t", key: "on", value: false)
        plugins.clickSetting("t", index: 2)
        wait("both") { toasts.count == 2 }
        XCTAssertEqual(toasts, ["t: on false", "t: got typed n1"])
        XCTAssertEqual(dialogs, ["t prompt Title Text"])
        // A new start of the client.
        plugins.stopAll()
        make()
        wait("again") { item()?.isRunning == true }
        rows = nil
        plugins.settings("t") { rows = $0 }
        wait("rows") { rows != nil }
        XCTAssertEqual(rows?[1]["value"] as? Bool, false, "kept")
        plugins.clickSetting("t", index: 2)
        wait("n is 2") { toasts.contains("t: got typed n2") }
    }

    func testTheComposer() throws {
        field = (5, "draft")
        try install("AlkuGram.addMessageAction(\"x\", function () { AlkuGram.getInputText().then(function (t) { AlkuGram.setInputText(\"[\" + t + \"]\", 5); }); });")
        let message = HistoryMessage(TDObject("message", ["id": Int64(7) << 20, "chat_id": 5, "date": 1, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "hey"]]]))
        plugins.actions(for: message).first?.run(message)
        wait("changed") { field?.text == "[draft]" }
        field = (-2_000_000_000_001, "secret")
        plugins.actions(for: message).first?.run(message)
        plugins.actions(for: message).first?.run(message)
        RunLoop.main.run(until: Date() + 0.5)
        XCTAssertEqual(field?.text, "secret", "a secret chat's field is neither read nor written")
    }

    func testFetch() throws {
        plugins.allowsLocalRequests = true
        let web = try LocalServer { _ in LocalServer.ok("{\"a\": 5}", headers: "Set-Cookie: a=b\r\n") }
        let url = "http://127.0.0.1:\(web.port)/x"
        try install("""
            fetch("\(url)", { method: "POST", body: { q: 1 }, headers: { "X-A": "b" } }).then(function (r) { return r.json().then(function (j) {
              return fetch("\(url)").then(function () { AlkuGram.toast(r.status + " " + r.headers.get("x-test") + " " + j.a); }); }); });
            """)
        wait("an answer") { !toasts.isEmpty }
        XCTAssertEqual(toasts, ["t: 200 yes 5"])
        XCTAssertTrue(web.seen[0].hasPrefix("POST /x HTTP/1.1") && web.seen[0].contains("X-A: b") && web.seen[0].contains("application/json") && web.seen[0].hasSuffix("{\"q\":1}"), web.seen[0])
        XCTAssertFalse(web.seen[1].lowercased().contains("cookie"), "no cookies")
    }

    /// Hidden chats (TDVeil), also while their space is open: neither their messages nor their field.
    func testHiddenChatsAreNotForPlugins() throws {
        try install("""
            AlkuGram.onIncoming(function (m) { AlkuGram.toast(m.text); });
            AlkuGram.onOutgoing(function (t) { return t + "!"; });
            """)
        XCTAssertTrue(account.hidden.hide([-1009]))
        incoming("hidden")
        XCTAssertEqual(outgoing("mine", chat: -1009), .send("mine"))
        account.hidden.enter([-1009])
        incoming("hidden too")
        account.hidden.leave()
        XCTAssertTrue(account.hidden.unhide([-1009]))
        incoming("shown", id: 4 << 20)
        wait("a toast") { !toasts.isEmpty }
        XCTAssertEqual(toasts, ["t: shown"])
    }

    func testMessagesOfMutedChatsArriveButNotOnesOwn() throws {
        account.store.apply(TDObject("updateChatNotificationSettings", ["chat_id": -1009, "notification_settings": ["@type": "chatNotificationSettings", "use_default_mute_for": false, "mute_for": 999_999]]))
        try install("AlkuGram.onIncoming(function (m) { AlkuGram.toast(m.text + \" \" + m.id + \" \" + m.chatId); });")
        incoming("mine", isOutgoing: true)
        incoming("theirs")
        wait("a toast") { !toasts.isEmpty }
        XCTAssertEqual(toasts, ["t: theirs 3 -1009"])
    }
}
