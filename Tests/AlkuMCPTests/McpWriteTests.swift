@testable import AlkuLoom
@testable import AlkuMCP
import Foundation
import Glibc
import TDClient
import XCTest

/// Every changing tool: what its window says, what it sends after a yes, and that nothing is sent otherwise.
@MainActor
final class McpWriteTests: McpWriteCase {
    private var made: [String: String] = [:]

    override func setUp() async throws {
        try await super.setUp()
        update("updateChatActionBar", ["chat_id": 8, "action_bar": ["@type": "chatActionBarAddContact"]])
        update("updateChatBusinessBotManageBar", ["chat_id": 8, "business_bot_manage_bar": ["@type": "businessBotManageBar", "bot_user_id": Self.bot, "manage_url": "", "is_bot_paused": false, "can_bot_reply": true] as [String: Any]])
        made = ["$PICTURE": picture(), "$PNG": write("sticker.png", Data([0x89, 0x50, 0x4E, 0x47])), "$TEXT": write("notes.txt", Data("Hello".utf8)), "$OGG": write("ding.ogg", Data("OggS".utf8)), "$TOMORROW": ISO8601DateFormatter().string(from: Date().addingTimeInterval(86400))]
    }

    private func arguments(_ sample: McpSample) -> [String: Any] { sample.arguments.mapValues { ($0 as? String).flatMap { made[$0] } ?? $0 } }

    /// Without what is different each time.
    private func plain(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: MediaViewer.downloadsFolder, with: "$DOWNLOADS")
        if let files { text = text.replacingOccurrences(of: files.resolvingSymlinksInPath().path, with: "$FILES") }
        for (pattern, word) in [("[0-9]{1,2} [A-Z][a-z]+ 20[0-9]{2}, [0-9]{2}:[0-9]{2}", "$DATE"), ("20[0-9]{2}-[0-9]{2}-[0-9]{2} [0-9:]{8}", "$DATE"), ("## 20[0-9-]{8}\n\n", ""), ("\\*\\* [0-9]{2}:[0-9]{2}:", "** $TIME:"), (" 20[0-9]{2}-[0-9]{2}-[0-9]{2}( [0-9]{6})?\\.", " $DATE."), ("\"[^\"]*/([^/\"]+)\\.(jpg|jpeg|png|txt|ogg)\"", "\"$COPY.$2\""), ("\"(send_date|sending_id|expiration_date|start_date|from|to)\":[1-9][0-9]*", "\"$1\":0"), ("20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:+-]+Z?", "$DATE"), ("[0-9]{2}\\.[0-9]{2}\\.20[0-9]{2}[^|\"]*", "$DATE")] {
            text = text.replacingOccurrences(of: pattern, with: word.replacingOccurrences(of: "$COPY", with: "\\$COPY").replacingOccurrences(of: "$DATE", with: "\\$DATE").replacingOccurrences(of: "$TIME", with: "\\$TIME"), options: .regularExpression)
        }
        return text
    }

    private func shown(_ question: McpQuestion) -> String {
        guard case let .change(words) = question.kind else { return "not a change" }
        return ([words.isDestructive ? "RED" : "", words.title, words.button].filter { !$0.isEmpty } + question.facts.map { "\($0.title): \($0.value.replacingOccurrences(of: "\n", with: " / "))" } + [question.text, words.note].filter { !$0.isEmpty }).joined(separator: " | ")
    }

    private func forget() {
        // Every request is one TDLib knows, with fields it has.
        if let schema = TDSchema.shared { for request in server.requests { XCTAssertEqual(schema.problems(request), [], request.type) } }
        server.reset()
        questions = []
        performed = []
        try? FileManager.default.removeItem(atPath: service.exportFolder)
    }

    /// The window and the exact requests of every tool, against McpWriteExpected. With ALKUGRAM_MCP_RECORD=<file> they are written there instead.
    func testWhatIsAskedAndSent() async throws {
        let language = Strings.shared.language
        var record: [String: [String]] = [:]
        for sample in McpSample.all {
            forget()
            let answer = await raw(sample.tool, arguments(sample))
            var lines = ["? " + (questions.map(shown).joined(separator: " ?? "))]
            lines += changes.map { "> " + text($0.fields) } + actions.map { "! \($0.name) " + text($0.fields) }
            lines += saved.map { "+ \($0.name)\n\($0.text)" }
            lines.append((answer["ok"] as? Bool == true ? "= " : "ERROR ") + text(answer["result"] ?? ["error": answer["error"] ?? ""]))
            let got = lines.map(plain)
            record[sample.name] = got
            XCTAssertEqual(answer["ok"] as? Bool, true, "\(sample.name): \(answer["error"] ?? "")")
            XCTAssertEqual(questions.count, 1, sample.name)
            XCTAssertFalse(changes.isEmpty && actions.isEmpty && saved.isEmpty, "\(sample.name) changed nothing")
            guard ProcessInfo.processInfo.environment["ALKUGRAM_MCP_RECORD"] == nil else { continue }
            guard let expected = McpWriteExpected.all[sample.name] else { XCTFail("nothing is expected of \(sample.name)"); continue }
            // The window's words are in the language of the tests.
            let skips = language != "en"
            XCTAssertEqual(got.filter { !skips || !$0.hasPrefix("? ") }, expected.filter { !skips || !$0.hasPrefix("? ") }, sample.name)
        }
        if let path = ProcessInfo.processInfo.environment["ALKUGRAM_MCP_RECORD"] { try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: path)) }
    }

    func testEveryChangingToolHasASample() {
        let tools = Set(McpWriteDefinitions.all.map(\.name)), sampled = Set(McpSample.all.map(\.tool))
        XCTAssertEqual(tools.subtracting(sampled).sorted(), [])
        XCTAssertEqual(sampled.subtracting(tools).sorted(), [])
        XCTAssertEqual(tools.subtracting(McpTool.all.map(\.name)).sorted(), [], "defined, but without code")
        XCTAssertEqual(Set(McpTool.all.map(\.name)).count, McpTool.all.count, "a name twice")
    }

    func testNoSendsNothing() async {
        reply = { _ in false }
        for sample in McpSample.all {
            forget()
            let error = await refusal(sample.tool, arguments(sample))
            XCTAssertEqual(error, "The user declined.", sample.name)
            XCTAssertEqual(questions.count, 1, sample.name)
            XCTAssertEqual(changes.map(\.type), [], sample.name)
            XCTAssertEqual(actions.map(\.name), [], sample.name)
            XCTAssertEqual(saved.map(\.name), [], sample.name)
        }
    }

    func testNothingRunsWhileChangingIsOff() async {
        XCTAssertFalse(LocalSettings(url: folder.appendingPathComponent("fresh.json")).bool("mcp.writes"))
        service.settings.writes = false
        for sample in McpSample.all {
            forget()
            let error = await refusal(sample.tool, arguments(sample))
            XCTAssertEqual(error, McpService.changingIsOff, sample.name)
            XCTAssertEqual(questions.count, 0, sample.name)
            XCTAssertEqual(changes.map(\.type), [], sample.name)
            XCTAssertEqual(actions.map(\.name), [], sample.name)
            XCTAssertEqual(saved.map(\.name), [], sample.name)
        }
    }

    /// The user agreed, but by then changing was off, or AlkuGram locked.
    func testAYesThatCameTooLate() async {
        for sample in McpSample.all {
            forget()
            service.settings.writes = true
            reply = { [unowned self] _ in service.settings.writes = false; return true }
            _ = await refusal(sample.tool, arguments(sample))
            XCTAssertEqual(changes.map(\.type), [], sample.name)
            XCTAssertEqual(actions.map(\.name), [], sample.name)
            XCTAssertEqual(saved.map(\.name), [], sample.name)
        }
    }

    /// A locked chat, the service chat, a secret one and one of a locked folder, in every argument that names a chat or a person.
    func testClosedChatsStayClosed() async {
        let single = ["chat", "from_chat", "to_chat", "user", "bot", "channel", "as", "of"], lists = ["chats", "add_chats", "remove_chats", "users", "always_allow", "never_allow"]
        let peers = ["Anna", "Clara", "Linux Porting", "My News", "My Forum", "Small Group", "Helper", "@helper_bot"]
        var tried = 0
        for sample in McpSample.all {
            let given = arguments(sample), isPeople = sample.tool == "close_friends"
            for key in given.keys.sorted() {
                let isOne = single.contains(key) && peers.contains(given[key] as? String ?? "") || sample.tool == "frequent_contacts" && key == "remove"
                guard isOne || lists.contains(key) || isPeople else { continue }
                for closed in ["6", "777000", String(Self.secret), String(Self.hidden)] {
                    forget()
                    tried += 1
                    var arguments = given
                    arguments[key] = isOne ? closed as Any : [closed]
                    let error = await refusal(sample.tool, arguments)
                    XCTAssertTrue(error == McpAccess.closed || error.contains("closed to AI tools"), "\(sample.name), \(key) \(closed): \(error)")
                    XCTAssertEqual(questions.count, 0, "\(sample.name), \(key) \(closed)")
                    XCTAssertEqual(changes.map(\.type), [], "\(sample.name), \(key) \(closed)")
                    // Nor is TDLib asked about it.
                    if closed != "6" { XCTAssertEqual(server.requests.filter { $0.json().contains(closed) }.map(\.type), [], "\(sample.name), \(key) \(closed)") }
                }
            }
        }
        XCTAssertGreaterThan(tried, 400)
    }

    /// A hidden chat is not there for any changing tool: named by id, title, @username or link, it is refused without a word
    /// about its being hidden, without a window and without a request.
    func testHiddenChatsAreNotThereForAnyChange() async {
        XCTAssertTrue(account.hidden.hide([5, Self.group]))
        // The server knows the group by its name; the veil answers for it.
        server.on("searchPublicChat", TDObject("chat", ["id": Self.group, "title": "Linux Porting", "type": ["@type": "chatTypeSupergroup", "supergroup_id": 9, "is_channel": false]]))
        let single = ["chat", "from_chat", "to_chat", "user", "bot", "channel", "as", "of"], lists = ["chats", "add_chats", "remove_chats", "users", "always_allow", "never_allow"]
        let peers = ["Anna", "Clara", "Linux Porting", "My News", "My Forum", "Small Group", "Helper", "@helper_bot"]
        var tried = 0
        for sample in McpSample.all {
            let given = arguments(sample), isPeople = sample.tool == "close_friends"
            for key in given.keys.sorted() {
                let isOne = single.contains(key) && peers.contains(given[key] as? String ?? "") || sample.tool == "frequent_contacts" && key == "remove"
                guard isOne || lists.contains(key) || isPeople else { continue }
                for hidden in ["5", String(Self.group), "Anna", "@anna_b", "https://t.me/porting"] {
                    forget()
                    tried += 1
                    var arguments = given
                    arguments[key] = isOne ? hidden as Any : [hidden]
                    let error = await refusal(sample.tool, arguments), place = "\(sample.name), \(key) \(hidden)"
                    XCTAssertFalse(error.contains("closed to AI tools") || error.lowercased().contains("hidden"), "\(place): \(error)")
                    XCTAssertEqual(questions.count, 0, place)
                    XCTAssertEqual(changes.map(\.type), [], place)
                    XCTAssertTrue(actions.isEmpty, place)
                }
            }
        }
        XCTAssertGreaterThan(tried, 400)
        // Tools that name no chat, or another one, say nothing of them either, in the answer or in the window.
        for sample in McpSample.all {
            forget()
            let answer = await raw(sample.tool, arguments(sample)), said = text(["said": answer["result"] ?? ""]) + questions.map(shown).joined()
            for word in ["anna_b", "Linux Porting", "t.me/porting", String(Self.group)] { XCTAssertFalse(said.contains(word), "\(sample.name): \(word)") }
        }
    }

    /// Files of hidden chats stay, and the size told does not count them.
    func testClearingTheCacheLeavesHiddenChats() async {
        _ = await raw("clear_cache")
        let all = questions.last.map(shown) ?? ""
        XCTAssertTrue(account.hidden.hide([5]))
        forget()
        _ = await raw("clear_cache")
        XCTAssertNotEqual(questions.last.map(shown), all)
        XCTAssertTrue(questions.last.map(shown)?.contains("0 ") == true || questions.last.map(shown)?.contains(": 0") == true, questions.last.map(shown) ?? "")
        XCTAssertEqual(changes.last?.ints("exclude_chat_ids").contains(5), true)
    }

    /// What removes, deletes, blocks or leaves has the red button.
    func testRedButtons() async {
        reply = { _ in false }
        var red: [String] = [], calm: [String] = []
        for sample in McpSample.all {
            forget()
            _ = await raw(sample.tool, arguments(sample))
            if questions.first?.isDestructive == true { red.append(sample.name) } else { calm.append(sample.name) }
        }
        for name in ["delete_messages", "manage_scheduled cancel", "clear_history", "delete_chat person", "delete_chat channel", "leave_chat", "remove_member", "restrict_member ban", "block_user block", "delete_contact", "delete_folder", "topic_action delete",
                     "delete_member_messages", "clear_call_history", "delete_story", "story_albums delete", "my_sticker_sets delete", "my_profile_photos delete", "notification_sounds delete", "delete_quick_reply", "delete_business_link", "disconnect_business_bot",
                     "revoke_invite_link", "delete_invite_link one", "delete_invite_link all", "revoke_folder_link", "remove_sticker_set remove", "unpin_all", "clear_cache all", "report"] {
            XCTAssertTrue(red.contains(name), name)
        }
        for name in calm { XCTAssertFalse(["delete", "clear", "remove", "revoke", "leave", "block"].contains { name.hasPrefix($0) && !name.contains("unblock") && !name.contains("archive") && !["clear_recent_searches"].contains(name) }, name) }
    }

    /// Mixed tools read with changing off, and don't with reading off.
    func testMixedToolsRead() async {
        let reading: [(String, [String: Any])] = [("send_as", ["chat": "Linux Porting"]), ("my_sticker_sets", [:]), ("saved_stickers", [:]), ("chat_settings", ["chat": "Linux Porting"]), ("chat_options", ["chat": "Linux Porting"]), ("channel_direct_messages", ["chat": "My News"]), ("set_forum", ["chat": "Linux Porting"]),
                                                  ("communities", [:]), ("communities", ["action": "chats", "community": "Makers"]), ("chat_translation", ["chat": "Anna"]), ("do_not_translate", [:]), ("usernames", [:]), ("name_color", [:]), ("main_profile_tab", [:]), ("personal_channel", [:]), ("profile_music", [:]), ("quick_reaction", [:]),
                                                  ("my_profile_photos", [:]), ("privacy_exceptions", ["setting": "last_seen"]), ("my_bots", [:]), ("chat_business_bot", ["chat": "Clara"]), ("add_shared_folder", ["link": "https://t.me/addlist/abc"]), ("folder_tags", [:]), ("default_auto_delete", [:]), ("notification_sounds", [:]),
                                                  ("archive_settings", [:]), ("close_friends", [:]), ("frequent_contacts", [:]), ("network_usage", [:]), ("story_albums", [:]), ("story_stealth", [:]), ("news_interests", [:])]
        XCTAssertEqual(Set(reading.map(\.0)), Set(McpWriteDefinitions.all.filter { $0.kind == .mixed }.map(\.name)))
        service.settings.writes = false
        for (tool, arguments) in reading { _ = await call(tool, arguments) }
        XCTAssertEqual(questions.count, 0)
        XCTAssertEqual(changes.map(\.type), [])
        service.settings.reads = false
        service.settings.writes = true
        for (tool, arguments) in reading {
            let error = await refusal(tool, arguments)
            XCTAssertEqual(error, McpService.readingIsOff, tool)
        }
        XCTAssertEqual(questions.count, 0)
    }

    /// Nothing that costs anything, signs in or opens something else.
    func testWhatIsRefused() async {
        let sets: [(String, [String: Any], String)] = [
            ("press_button", ["chat": "Anna", "message_id": 36, "button": "Pay"], ""), ("qr_code", ["chat": "Anna", "link": "tg://login?token=abc"], "Sign-in"), ("set_app_settings", ["key": "mcp.writes", "value": "true"], "can't change"), ("set_app_settings", ["key": "alkugram.ghostMode", "value": "true"], "can't change"),
            ("my_bots", ["bot": "Anna", "name": "X"], ""), ("set_notifications", ["enabled": true], "scope"), ("set_app_appearance", ["night_from": 3], "together"), ("remove_member", ["chat": "Linux Porting", "user": "me"], "leave_chat"), ("delete_messages", ["chat": "Anna", "message_ids": [999]], "999"),
        ]
        for (tool, arguments, words) in sets {
            forget()
            let error = await refusal(tool, arguments)
            XCTAssertTrue(words.isEmpty || error.contains(words), "\(tool): \(error)")
            XCTAssertEqual(questions.count, 0, tool)
            XCTAssertEqual(changes.map(\.type), [], tool)
        }
        // A price for messages, and a link that costs Stars.
        server.on("getNewChatPrivacySettings", TDObject("newChatPrivacySettings", ["allow_new_chats_from_unknown_users": true, "incoming_paid_message_star_count": 50]))
        server.on("checkChatInviteLink", TDObject("chatInviteLinkInfo", ["title": "Club", "subscription_info": ["@type": "chatInviteLinkSubscriptionInfo", "can_reuse": false] as [String: Any]]))
        forget()
        _ = await refusal("set_privacy", ["setting": "messages", "audience": "premium"])
        _ = await refusal("join_chat", ["chat": "https://t.me/+abcdef"])
        XCTAssertEqual(questions.count, 0)
        XCTAssertEqual(changes.map(\.type), [])
    }

    // MARK: Several calls

    /// A batch asks about each of its calls, and stops nothing from being refused.
    func testABatchAsksAboutEachCall() async {
        let calls: [[String: Any]] = [["name": "pin_message", "arguments": ["chat": "Anna", "message_id": 3]], ["name": "leave_chat", "arguments": ["chat": "Linux Porting"]], ["name": "delete_messages", "arguments": ["chat": "6", "message_ids": [3]]], ["name": "batch", "arguments": ["calls": [["name": "mark_read", "arguments": ["chat": "Anna"]]]]]]
        reply = { [unowned self] _ in questions.count == 1 }
        let result = await call("batch", ["calls": calls])
        XCTAssertEqual(questions.count, 2)
        XCTAssertEqual(questions.map(\.isDestructive), [false, true])
        XCTAssertEqual(changes.map(\.type), ["pinChatMessage"])
        XCTAssertEqual((result["results"] as? [[String: Any]])?.map { $0["ok"] as? Bool }, [true, false, false, false])
        forget()
        service.settings.writes = false
        _ = await call("batch", ["calls": calls])
        XCTAssertEqual(questions.count, 0)
        XCTAssertEqual(changes.map(\.type), [])
        // Changes alone: the batch runs, and what reads in it is refused.
        service.settings.writes = true
        service.settings.reads = false
        let alone = await call("batch", ["calls": [["name": "unread_count"], ["name": "pin_message", "arguments": ["chat": "Anna", "message_id": 3]]]])
        XCTAssertEqual((alone["results"] as? [[String: Any]])?.map { $0["ok"] as? Bool }, [false, true])
        XCTAssertEqual(questions.count, 1)
    }

    /// The bot is asked only by inline_query, after its yes.
    func testAnInlineResultIsNotAskedForTwice() async {
        service.inlineAnswers = [:]
        let sent: [String: Any] = ["bot": "@helper_bot", "query": "cats", "chat": "Anna", "result_id": "r1"]
        _ = await refusal("send_inline_result", sent)
        XCTAssertEqual(server.requests.filter { $0.type == "getInlineQueryResults" }.count, 0)
        _ = await call("inline_query", ["bot": "@helper_bot", "query": "cats"])
        _ = await call("send_inline_result", sent)
        XCTAssertEqual(changes.map(\.type), ["getInlineQueryResults", "sendInlineQueryResultMessage"])
    }

    // MARK: Exports

    func testExportsLeaveOutWhatIsClosed() async throws {
        let shared = LocalSettings.shared, key = AlkuGramSwitch.ignoreCopyProtection.key, was = shared.bool(key)
        shared.set(key, false)
        defer { shared.set(key, was) }
        messages[Self.group] = [message(Self.group, 1, "hello", from: 5), message(Self.group, 2, "code 12345", from: 777000), message(Self.group, 3, "kept", from: 5, more: ["can_be_saved": false])]
        _ = await call("export_chat", ["chat": "Linux Porting"])
        XCTAssertEqual(saved.count, 1)
        XCTAssertTrue(saved[0].text.contains("hello"))
        XCTAssertFalse(saved[0].text.contains("12345") || saved[0].text.contains("kept"))
        // A second one doesn't write over the first.
        _ = await call("export_chat", ["chat": "Linux Porting"])
        XCTAssertEqual(saved.count, 2)
        // Protected chats aren't saved, nor is anything through a link.
        forget()
        update("updateChatHasProtectedContent", ["chat_id": Self.group, "has_protected_content": true])
        for tool in ["export_chat", "export_chat_html"] { _ = await refusal(tool, ["chat": "Linux Porting"]) }
        XCTAssertEqual(questions.count, 0)
        try FileManager.default.createSymbolicLink(atPath: service.exportFolder, withDestinationPath: files.path)
        _ = await refusal("export_chat", ["chat": "Anna"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.path).filter { $0.hasSuffix(".md") }, [])
    }

    // MARK: Files

    func testFilesThatStayHere() async throws {
        let notes = made["$TEXT"]!, folder = (notes as NSString).deletingLastPathComponent, files = FileManager.default
        try files.createSymbolicLink(atPath: folder + "/link.txt", withDestinationPath: notes)
        try files.createDirectory(atPath: folder + "/real", withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/real/a.txt"))
        try files.createSymbolicLink(atPath: folder + "/way", withDestinationPath: folder + "/real")
        try files.createDirectory(atPath: folder + "/.ssh", withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/.ssh/config"))
        for name in ["login.keyring", "vault.kdbx", "server.pem", "id_rsa"] { try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/" + name)) }
        try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/twice.txt"))
        try files.linkItem(atPath: folder + "/twice.txt", toPath: folder + "/again.txt")
        try Data().write(to: URL(fileURLWithPath: folder + "/empty.txt"))
        XCTAssertEqual(mkfifo(folder + "/pipe.txt", 0o600), 0)
        let own = account.config.directory.path
        try files.createDirectory(atPath: own, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: own + "/db.txt"))
        let closed = ["notes.txt", "~/notes.txt", folder + "/none.txt", folder + "/link.txt", folder + "/way/a.txt", folder + "/.ssh/config", folder + "/real/../notes.txt", folder + "/login.keyring", folder + "/vault.kdbx", folder + "/server.pem", folder + "/id_rsa", folder + "/twice.txt", folder + "/empty.txt", folder + "/pipe.txt", folder,
                      own + "/db.txt", "/etc/passwd", "/proc/self/environ", "/dev/zero"]
        for path in closed {
            for (tool, more) in [("send_file", ["chat": "Anna"]), ("import_chat", ["chat": "Anna"])] {
                _ = await refusal(tool, more.merging(["path": path]) { $1 })
                XCTAssertEqual(questions.count, 0, "\(tool) \(path)")
            }
        }
        XCTAssertEqual(changes.map(\.type), [])
    }

    /// What was in the file when the user was asked goes, or nothing.
    func testAFileChangedWhileTheUserReads() async throws {
        let notes = made["$TEXT"]!
        reply = { _ in try? Data("Other words".utf8).write(to: URL(fileURLWithPath: notes)); return true }
        let handle = try FileHandle(forUpdating: URL(fileURLWithPath: notes))
        reply = { _ in handle.write(Data("Other words".utf8)); return true }
        let error = await refusal("send_file", ["chat": "Anna", "path": notes])
        XCTAssertTrue(error.contains("changed"), error)
        XCTAssertEqual(changes.map(\.type), [])
        // Another file under its name: the one the user saw goes.
        let second = write("second.txt", Data("Seen".utf8))
        reply = { _ in try? FileManager.default.removeItem(atPath: second); try? Data("Put in its place".utf8).write(to: URL(fileURLWithPath: second)); return true }
        _ = await call("send_file", ["chat": "Anna", "path": second])
        let sent = try XCTUnwrap(server.requests("sendMessage").first?.object("input_message_content")?.object("document")?.object("document")?.string("path"))
        XCTAssertEqual(try String(contentsOfFile: sent, encoding: .utf8), "Seen")
    }

    /// The window has the whole path and the whole text.
    func testTheWindowHidesNothing() async {
        let path = made["$TEXT"]!, long = (1...120).map { "line \($0)" }.joined(separator: "\n")
        reply = { _ in false }
        _ = await refusal("send_file", ["chat": "Anna", "path": path])
        XCTAssertTrue(questions[0].facts.contains { $0.value == path })
        _ = await refusal("edit_message", ["chat": "Anna", "message_id": 4, "text": long])
        XCTAssertTrue(questions[1].text.contains("line 120"))
        XCTAssertTrue(questions[1].facts.contains { $0.value.contains("120") })
    }

    /// Each program is still asked about once, and a yes to a change is good for that one only.
    func testAYesIsForOneChange() async {
        for _ in 0..<3 { _ = await call("pin_message", ["chat": "Anna", "message_id": 3]) }
        XCTAssertEqual(questions.count, 3)
        XCTAssertEqual(server.requests("pinChatMessage").count, 3)
    }
}
