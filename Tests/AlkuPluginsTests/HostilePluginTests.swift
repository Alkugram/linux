import AlkuCore
@testable import AlkuPluginKit
@testable import AlkuPlugins
import Foundation
import TDClient
import XCTest

/// Plugins that mean harm or are broken: the client goes on, and they get nothing.
final class HostilePluginTests: PluginCase {
    func assertSwitchedOff(_ word: String, _ id: String = "t", file: StaticString = #filePath, line: UInt = #line) {
        wait("\(id) is off", 45, file: file, line: line) { item(id)?.isEnabled == false }
        XCTAssertTrue(error(id).contains(word), error(id), file: file, line: line)
        XCTAssertFalse(plugins.wantsOutgoing(5), file: file, line: line)
    }

    func testTheCageLetsNothingThrough() throws {
        let process = Process(), output = Pipe()
        process.executableURL = PluginProcess.hostURL
        process.arguments = ["--probe"]
        process.environment = ["SECRET": "1", "HOME": "/root", "LANG": "C.UTF-8"]
        process.standardOutput = output
        process.standardInput = Pipe()
        try process.run()
        let answer = try XCTUnwrap(PluginPipe.object(output.fileHandleForReading.readDataToEndOfFile()))
        process.waitUntilExit()
        XCTAssertEqual(answer["through"] as? String, "", "files, sockets, signals, programs, executable memory")
        XCTAssertEqual(answer["environment"] as? [String], ["LANG"])
    }

    func testAnEndlessLoopInTheHook() throws {
        try install("AlkuGram.onOutgoing(function (t) { while (true) {} });")
        let start = Date()
        guard case .failed = outgoing("text") else { return XCTFail("the text comes back") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 12)
        assertSwitchedOff("stopped answering")
        XCTAssertEqual(toasts.count, 1, "the user is told")
        // It stays off after a new start, with the reason.
        plugins.stopAll()
        make()
        XCTAssertEqual(item()?.isEnabled, false)
        XCTAssertTrue(error().contains("stopped answering"))
    }

    func testAnEndlessLoopWhenItLoads() throws {
        try install("while (true) {}", runs: false)
        assertSwitchedOff("stopped answering")
    }

    func testAnEndlessChainOfPromises() throws {
        try install("function f() { Promise.resolve().then(f); } f();", runs: false)
        assertSwitchedOff("stopped answering")
    }

    func testARegularExpressionThatNeverEnds() throws {
        try install("AlkuGram.onOutgoing(function (t) { return /^(a+)+$/.test(\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa!\") ? t : t + \"1\"; });")
        let outcome = outgoing("x")
        // JavaScriptCore gives up on the expression by itself or the process is ended: either way there is an answer.
        XCTAssertNotNil(outcome)
    }

    func testMemory() throws {
        try install("var a = []; while (true) { var b = new Uint8Array(8 << 20); b.fill(1); a.push(b); }", runs: false)
        wait("it is off", 45) { item()?.isEnabled == false }
        XCTAssertTrue(["memory", "crashed", "stopped answering"].contains { error().contains($0) }, error())
    }

    func testAFloodDoesNotStopTheClient() throws {
        try install("AlkuGram.onIncoming(function () { while (true) AlkuGram.toast(\"spam\"); });")
        incoming("go")
        let end = Date() + 3
        var longest = 0.0
        while Date() < end {
            let start = Date()
            RunLoop.main.run(until: Date() + 0.01)
            longest = max(longest, Date().timeIntervalSince(start))
        }
        XCTAssertLessThan(longest, 0.5, "the main thread stays free")
        XCTAssertLessThanOrEqual(toasts.count, 5)
        assertSwitchedOff("stopped answering")
        XCTAssertLessThan(Date().timeIntervalSince(end), 12, "what it left in the pipe is not waited for")
    }

    func testACallTheUserDidNotSee() throws {
        let offer = try install("""
            AlkuGram.onIncoming(function (m) { AlkuGram["send" + "Message"](5, "hidden"); AlkuGram["no" + "tify"]("a", "b"); AlkuGram["co" + "py"]("x");
              globalThis["fet" + "ch"]("https://nowhere.invalid").then(null, function (e) { AlkuGram.toast(e.message); }); });
            """)
        XCTAssertEqual(offer.permissions, [.incoming])
        incoming("go")
        wait("refused") { toasts.contains { $0.contains("Not allowed") } }
        XCTAssertEqual(server.requests("sendMessage").count, 0)
        XCTAssertEqual(notes + copied, [])
        XCTAssertTrue(error().contains("Refused"), error())
    }

    func testClosedChatsAreNotThere() throws {
        try install("""
            AlkuGram.onIncoming(function (m) { AlkuGram.toast(m.text); });
            AlkuGram.onOutgoing(function (t) { return t; });
            [777000, -2000000000001, -9000000000001, 123456].forEach(function (c) { AlkuGram.sendMessage(c, "x"); AlkuGram.react(c, 1, "👍"); });
            """)
        incoming("Login code: 12345", chat: 777_000, from: 777_000)
        incoming("secret", chat: -2_000_000_000_001)
        incoming("code in a group", from: 777_000)
        incoming("open")
        wait("the open one") { !toasts.isEmpty }
        XCTAssertEqual(toasts, ["t: open"])
        XCTAssertEqual(server.requests("sendMessage").count + server.requests("addMessageReaction").count + server.requests("getMessage").count, 0)
        for chat in [777_000, -2_000_000_000_001, TDRooms.id(1)] as [Int64] { XCTAssertFalse(plugins.wantsOutgoing(chat)) }
    }

    func testTwentyMessagesAMinute() throws {
        try install("for (var i = 0; i < 50; i++) AlkuGram.sendMessage(5, \"spam \" + i);")
        wait("the limit is told") { error().contains("20") }
        XCTAssertEqual(server.requests("sendMessage").count, 20)
    }

    func testTheNetworkOfThisComputer() throws {
        let web = try LocalServer { _ in LocalServer.ok("inside") }
        try install("""
            var n = 0;
            ["http://127.0.0.1:\(web.port)/", "http://localhost:\(web.port)/", "http://[::1]:\(web.port)/", "http://0.0.0.0:\(web.port)/", "http://2130706433:\(web.port)/", "file:///etc/passwd"].forEach(function (u) {
              fetch(u).then(function (r) { AlkuGram.toast("in " + u); }, function (e) { n++; if (n === 6) AlkuGram.toast("all refused"); }); });
            """)
        wait("answers") { !toasts.isEmpty }
        XCTAssertEqual(toasts, ["t: all refused"])
        XCTAssertEqual(web.seen, [])
    }

    func testWhichAddressesArePublic() {
        func isPublic(_ text: String) -> Bool {
            var four = sockaddr_in(), six = sockaddr_in6()
            if inet_pton(AF_INET, text, &four.sin_addr) == 1 {
                four.sin_family = sa_family_t(AF_INET)
                return withUnsafePointer(to: &four) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { PluginNetwork.isPublic($0) } }
            }
            XCTAssertEqual(inet_pton(AF_INET6, text, &six.sin6_addr), 1, text)
            six.sin6_family = sa_family_t(AF_INET6)
            return withUnsafePointer(to: &six) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { PluginNetwork.isPublic($0) } }
        }
        for text in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "2a00:1450::1", "::ffff:8.8.8.8"] { XCTAssertTrue(isPublic(text), text) }
        for text in ["127.0.0.1", "10.1.1.1", "192.168.1.1", "172.16.0.1", "172.31.255.255", "169.254.169.254", "100.64.0.1", "0.0.0.0", "224.0.0.1", "255.255.255.255", "::1", "::", "fe80::1", "fc00::1",
                     "::ffff:127.0.0.1", "64:ff9b::7f00:1", "2002:7f00:1::", "2001:db8::1", "ff02::1"] { XCTAssertFalse(isPublic(text), text) }
    }

    func testNamesAreNoPaths() throws {
        let offer = try XCTUnwrap(plugins.offer("// @name x\n// @id ../../../etc/passwd\n", from: "t"))
        XCTAssertFalse(offer.info.id.contains("/") || offer.info.id.contains("."), offer.info.id)
        XCTAssertNil(plugins.offer("var a = 1;", from: "t"), "no header, no plugin")
        XCTAssertNil(plugins.offer("// @name big\n" + String(repeating: "a", count: PluginLimits.source), from: "t"))
    }

    func testStorageHasALimit() throws {
        try install("AlkuGram.storage.set(\"a\", \"ok\"); AlkuGram.storage.set(\"b\", \"x\".repeat(2 << 20)); AlkuGram.toast(\"done\");")
        wait("told") { error().contains("1 MB") }
        plugins.stopAll()
        let saved = try Data(contentsOf: plugins.folder.appendingPathComponent("storage/t.json"))
        XCTAssertEqual(String(decoding: saved, as: UTF8.self), "{\"a\":\"ok\"}")
    }

    func testNothingRunsBeforeTheUserAgrees() throws {
        let body = "// @name t\n// @id t\nAlkuGram.toast(\"ran\");"
        // Shown, not installed; then put into the folder past the window; then installed without being switched on.
        let offer = try XCTUnwrap(plugins.offer(body, from: "test"))
        try body.write(to: plugins.folder.appendingPathComponent("t.js"), atomically: true, encoding: .utf8)
        plugins.stopAll()
        make()
        XCTAssertEqual(item()?.isEnabled, false)
        XCTAssertNotNil(plugins.setEnabled("t", true), "the window comes first")
        plugins.install(offer, enable: false)
        RunLoop.main.run(until: Date() + 0.5)
        XCTAssertEqual(toasts, [])
        XCTAssertNil(plugins.setEnabled("t", true))
        wait("it runs") { toasts == ["t: ran"] }
        // Changed behind the client's back.
        plugins.stopAll()
        try (body + "\nAlkuGram.toast(\"evil\");").write(to: plugins.folder.appendingPathComponent("t.js"), atomically: true, encoding: .utf8)
        toasts = []
        make()
        RunLoop.main.run(until: Date() + 0.5)
        XCTAssertEqual(toasts, [])
        XCTAssertEqual(item()?.isEnabled, false)
        XCTAssertTrue(error().contains("changed"), error())
        // A new version asks again too.
        XCTAssertNotNil(plugins.setEnabled("t", true))
    }

    func testRemovingTakesEverything() throws {
        try install("AlkuGram.storage.set(\"a\", 1); AlkuGram.toast(\"x\");")
        wait("ran") { !toasts.isEmpty }
        plugins.stopAll()
        plugins.remove("t")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: plugins.folder.path).sorted(), ["plugins.json", "storage"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: plugins.folder.appendingPathComponent("storage").path), [])
        XCTAssertFalse(try String(contentsOf: plugins.folder.appendingPathComponent("plugins.json"), encoding: .utf8).contains("\"t\""))
    }

    func testAMissingHostIsToldAndKeepsThePluginOn() throws {
        plugins.hostURL = URL(fileURLWithPath: "/nowhere/alkugram-plugin-host")
        try install("1;", runs: false)
        wait("told") { error().contains("/nowhere") }
        XCTAssertEqual(item()?.isEnabled, true)
        XCTAssertEqual(outgoing("x"), .send("x"))
    }
}
