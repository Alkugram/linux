@testable import AlkuGramPlugins
@testable import AlkuPluginKit
import Foundation
import XCTest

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
        XCTAssertEqual(notes, ["Ключевые слова: ⚡️ Chat 9 — Chat 5: Это СРОЧНО!"])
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
        XCTAssertTrue(plugins.wantsOutgoing(Self.person))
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
        for text in ["slow", "b", "c"] { plugins.processOutgoing(text, chat: Self.person, reply: nil) { if case .send(let text) = $0 { sent.append(text) } } }
        wait("all three") { sent.count == 3 }
        XCTAssertEqual(sent, ["slow", "b", "c"])
    }

    func testAMessageSentWhileAPluginStartsWaitsForIt() throws {
        try install("AlkuGram.onOutgoing(function (t) { return t.toUpperCase(); });", runs: false)
        XCTAssertTrue(plugins.wantsOutgoing(Self.person))
        XCTAssertEqual(outgoing("early"), .send("EARLY"))
    }

    func testMenuItemsSendAndReact() throws {
        try install("AlkuGram.addMessageAction(\"Do\", function (m) { AlkuGram.toast(m.text + m.id); AlkuGram.copy(m.text); AlkuGram.sendMessage(m.chatId, \"re\", m.id); AlkuGram.react(m.chatId, m.id, \"👍\"); });")
        let actions = plugins.actions(in: Self.person)
        XCTAssertEqual(actions.map(\.title), ["Do"])
        actions.first?.run(message("hey"))
        wait("everything is done") { !toasts.isEmpty && reactions.count == 1 && sent.count == 1 }
        XCTAssertEqual(toasts, ["t: hey7"])
        XCTAssertEqual(copied, ["hey"])
        XCTAssertEqual(reactions, ["7 👍"])
        XCTAssertEqual([sent[0].text, sent[0].reply?.description], ["re", "7"])
        XCTAssertTrue(plugins.actions(in: Self.closed).isEmpty)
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
        field = (Self.person, "draft")
        try install("AlkuGram.addMessageAction(\"x\", function () { AlkuGram.getInputText().then(function (t) { AlkuGram.setInputText(\"[\" + t + \"]\", 5); }); });")
        plugins.actions(in: Self.person).first?.run(message("hey"))
        wait("changed") { field?.text == "[draft]" }
        field = (Self.closed, "secret")
        plugins.actions(in: Self.person).first?.run(message("hey"))
        plugins.actions(in: Self.person).first?.run(message("hey"))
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

    func testClosedChatsAreNotForPlugins() throws {
        try install("""
            AlkuGram.onIncoming(function (m) { AlkuGram.toast(m.text); });
            AlkuGram.onOutgoing(function (t) { return t + "!"; });
            """)
        incoming("closed", chat: Self.closed)
        XCTAssertEqual(outgoing("mine", chat: Self.closed), .send("mine"))
        incoming("shown")
        wait("a toast") { !toasts.isEmpty }
        XCTAssertEqual(toasts, ["t: shown"])
    }

    func testMessagesArriveButNotOnesOwn() throws {
        try install("AlkuGram.onIncoming(function (m) { AlkuGram.toast(m.text + \" \" + m.id + \" \" + m.chatId); });")
        incoming("mine", isOutgoing: true)
        incoming("theirs")
        wait("a toast") { !toasts.isEmpty }
        XCTAssertEqual(toasts, ["t: theirs 3 8589934601"])
    }
}
