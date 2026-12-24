@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// What the poll and checklist forms send (PollEditor.swift, ChecklistEditor.swift, RichFields.swift), checked against
/// TDLib's schema.
final class AttachFormsTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var pane: ChatPaneLibrary!

    override func setUpWithError() throws {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("forms-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        for update in Demo.updates() { account.store.apply(update) }
        for message in Demo.messages() { account.history.insert([message]) }
        pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings: Strings.shared)
        pane.show(3001)
    }

    func record(_ fields: [String: Value]) -> LoomRecord { LoomRecord(fields) }
    func option(_ id: String, _ text: String, selected: Bool = false) -> Value {
        .record(["id": .string(id), "text": .string(text), "entities": .list([]), "selected": .bool(selected)])
    }

    /// The content as it leaves, in a message with a reply and a topic; every field must be TDLib's.
    @discardableResult
    func send(_ content: [String: Any]?, file: StaticString = #filePath, line: UInt = #line) throws -> TDObject {
        let content = try XCTUnwrap(content, file: file, line: line)
        pane.setPlace(.topic(.forum(5)))
        pane.setReply(7)
        XCTAssertTrue(pane.send([[content]]), file: file, line: line)
        let request = try XCTUnwrap(server.requests("sendMessage").last, file: file, line: line)
        XCTAssertEqual(try XCTUnwrap(TDSchema.shared).problems(request), [], file: file, line: line)
        XCTAssertEqual(request.object("reply_to")?.int("message_id"), 7, file: file, line: line)
        XCTAssertEqual(request.object("topic_id")?.int("forum_topic_id"), 5, file: file, line: line)
        XCTAssertNil(pane.replyTo, file: file, line: line)
        return try XCTUnwrap(request.object("input_message_content"), file: file, line: line)
    }

    func testPoll() throws {
        let editor = PollEditor(account: account, strings: .shared, isChannel: false)
        let bold: Value = .list([.record(["type": .string("bold"), "offset": .int(2), "length": .int(5)])])
        editor.attach("description", type: "other", media: PollEditor.media(["@type": "inputMessagePhoto", "photo": ["@type": "inputPhoto", "photo": ["@type": "inputFileLocal", "path": "/p.jpg"], "width": 3, "height": 2] as [String: Any]]))
        editor.attach("opt_1", place: PickedPlace(latitude: 1, longitude: 2))
        var fields: [String: Value] = [
            "mode": .string("multiple"), "question": .string("  Lunch today? "), "questionEntities": bold, "description": .string("pick"), "isAnonymous": .bool(false),
            "allowAddingOptions": .bool(true), "allowRevoting": .bool(true), "shuffleOptions": .bool(true), "options": .list([option("opt_1", "Pizza"), option("opt_2", "  "), option("opt_3", "Soup")]),
            "limitDuration": .bool(true), "deadlineTimeout": .int(3600), "hideResults": .bool(true),
        ]
        let content = try send(editor.content(record(fields)))
        XCTAssertEqual(content.object("question")?.string("text"), "Lunch today?")
        XCTAssertEqual(content.object("question")?.objects("entities").first?.int("offset"), 0, "moves with the trimmed spaces")
        XCTAssertEqual(content.objects("options").map { $0.object("text")?.string("text") }, ["Pizza", "Soup"])
        XCTAssertEqual(content.objects("options").first?.object("media")?.type, "inputPollMediaLocation")
        XCTAssertEqual(content.object("media")?.type, "inputPollMediaPhoto")
        XCTAssertEqual(content.int("open_period"), 3600)
        XCTAssertTrue(content.bool("allows_multiple_answers"))
        XCTAssertFalse(content.bool("is_anonymous"))
        // A date instead of a period, and nobody adds options to an anonymous poll.
        fields["deadlineDate"] = .double(5000)
        fields["isAnonymous"] = .bool(true)
        let dated = try send(editor.content(record(fields), now: Date(timeIntervalSince1970: 1000)))
        XCTAssertEqual(dated.int("close_date"), 5000)
        XCTAssertNil(dated.int("open_period"))
        XCTAssertFalse(try XCTUnwrap(dated.object("type")).bool("allow_adding_options"))
        fields["question"] = .string(" ")
        XCTAssertNil(editor.content(record(fields)))
    }

    func testQuiz() throws {
        let editor = PollEditor(account: account, strings: .shared, isChannel: false, isQuiz: true)
        var fields: [String: Value] = ["mode": .string("quiz"), "question": .string("Capital?"), "explanation": .string("Because"),
                                       "options": .list([option("a", ""), option("b", "Rome"), option("c", "Oslo", selected: true)])]
        let type = try XCTUnwrap(try send(editor.content(record(fields))).object("type"))
        XCTAssertEqual(type["correct_option_ids"] as? [Int], [1], "counted without the empty answers")
        XCTAssertEqual(type.object("explanation")?.string("text"), "Because")
        fields["options"] = .list([option("b", "Rome"), option("c", "Oslo")])
        XCTAssertNil(editor.content(record(fields)), "no right answer")
    }

    func testChannelPoll() throws {
        let editor = PollEditor(account: account, strings: .shared, isChannel: true)
        let content = try send(editor.content(record([
            "mode": .string("normal"), "question": .string("?"), "isAnonymous": .bool(false), "options": .list([option("a", "1"), option("b", "2")]),
            "restrictToSubscribers": .bool(true), "limitByCountry": .bool(true), "countries": .list([.record(["id": .string("DE")]), .record(["id": .string("FI")])]),
        ])))
        XCTAssertTrue(content.bool("is_anonymous"), "a channel's polls always are")
        XCTAssertTrue(content.bool("members_only"))
        XCTAssertEqual(content["country_codes"] as? [String], ["DE", "FI"])
    }

    func testChecklist() throws {
        func task(_ text: String, id: Int? = nil, enabled: Bool = true) -> Value {
            .record(["text": .string(text), "entities": .list([]), "enabled": .bool(enabled), "taskId": id.map(Value.int) ?? .null])
        }
        func draft(_ tasks: [Value]) -> LoomRecord {
            record(["title": .string("Trip"), "titleEntities": .list([]), "tasks": .list(tasks), "othersCanComplete": .bool(false), "othersCanAdd": .bool(true)])
        }
        let list = try XCTUnwrap(ChecklistEditor(account: account).checklist(draft([task("Tickets"), task(""), task("Bags")])))
        let sent = try XCTUnwrap(try send(["@type": "inputMessageChecklist", "checklist": list]).object("checklist"))
        XCTAssertEqual(sent.objects("tasks").map { $0.int("id") }, [1, 2])
        XCTAssertFalse(sent.bool("others_can_add_tasks"), "only together with completing them")

        let original = TDObject("checklist", ["title": ["@type": "formattedText", "text": "Trip"], "tasks": [
            ["@type": "checklistTask", "id": 2, "text": ["@type": "formattedText", "text": "Old"]], ["@type": "checklistTask", "id": 5, "text": ["@type": "formattedText", "text": "Older"]],
        ] as [[String: Any]]])
        let edited = try XCTUnwrap(ChecklistEditor(account: account, source: .edit(original, task: nil)).checklist(draft([task("Older", id: 5), task("New")])))
        XCTAssertEqual((edited["tasks"] as? [[String: Any]])?.map { $0["id"] as? Int }, [5, 6], "old numbers stay, new ones are free")
        let more = try XCTUnwrap(ChecklistEditor(account: account, source: .append(original)).checklist(draft([task("Old", id: 2, enabled: false), task("New")])))
        XCTAssertEqual((more["tasks"] as? [[String: Any]])?.count, 1, "only the new tasks")
        XCTAssertEqual(try XCTUnwrap(TDSchema.shared).problems(TDObject("editMessageChecklist", ["chat_id": 1, "message_id": 2, "checklist": edited])), [])
        XCTAssertEqual(try XCTUnwrap(TDSchema.shared).problems(TDObject("addChecklistTasks", ["chat_id": 1, "message_id": 2, "tasks": more["tasks"] ?? []])), [])
        XCTAssertEqual(ChecklistEditor.pasteTasks("a\n\n  bcd \ne", limit: 3, length: 2), ["a", "bc"])
    }

    func testRichFields() {
        func bold(_ offset: Int, _ length: Int) -> TDObject { TDObject("textEntity", ["offset": offset, "length": length, "type": ["@type": "textEntityTypeBold"]]) }
        let question = RichFields.filter("question", FormattedText("\n\nab\n\n\n\ncd", entities: [bold(2, 8)]))
        XCTAssertEqual(question.text, "ab\n\ncd")
        XCTAssertEqual(question.entities.map { [$0.int("offset"), $0.int("length")] }, [[0, 6]])
        XCTAssertEqual(RichFields.filter("singleLine", FormattedText("a\nb")).text, "ab")
        XCTAssertEqual(RichFields.filter("task", FormattedText("\na\nb\n")).text, "a\nb")
        // There and back.
        let link = FormattedText("see here", entities: [TDObject("textEntity", ["offset": 4, "length": 4, "type": ["@type": "textEntityTypeTextUrl", "url": "https://t.me"]])])
        XCTAssertEqual(RichFields.text(link.text, RichFields.records(link)).entities.first?.object("type")?.string("url"), "https://t.me")
    }

    // MARK: Location

    func testCoordinatesInText() throws {
        func same(_ text: String, _ latitude: Double, _ longitude: Double, line: UInt = #line) throws {
            let found = try XCTUnwrap(LocationPicker.coordinates(in: text), line: line)
            XCTAssertEqual(found.0, latitude, accuracy: 1e-9, line: line)
            XCTAssertEqual(found.1, longitude, accuracy: 1e-9, line: line)
        }
        try same("55.75, 37.61", 55.75, 37.61)
        try same(" -33.9 151.2 ", -33.9, 151.2)
        try same("https://www.google.com/maps/@48.8584,2.2945,17z", 48.8584, 2.2945)
        try same("https://yandex.ru/maps/?ll=37.61%2C55.75&z=12", 55.75, 37.61)
        for text in ["", "pizza", "12 Mill Street", "99, 10", "10, 200", "24 7 365"] { XCTAssertNil(LocationPicker.coordinates(in: text), text) }
    }

    func testStartAndMercator() throws {
        let moscow = try XCTUnwrap(LocationPicker.degrees("+5545+03735"))
        XCTAssertEqual(moscow.0, 55.75, accuracy: 1e-9)
        XCTAssertEqual(moscow.1, 37 + 35.0 / 60, accuracy: 1e-9)
        let south = try XCTUnwrap(LocationPicker.degrees("-345327-0563000"))
        XCTAssertEqual(south.0, -(34 + 53.0 / 60 + 27.0 / 3600), accuracy: 1e-9)
        XCTAssertEqual(south.1, -56.5, accuracy: 1e-9)
        for place in [(55.75, 37.6), (-34.9, -56.2), (0, 0), (70, 179.9)] {
            let back = Mercator.place(Mercator.point((latitude: place.0, longitude: place.1), zoom: 16), zoom: 16)
            XCTAssertEqual(back.latitude, place.0, accuracy: 1e-9)
            XCTAssertEqual(back.longitude, place.1, accuracy: 1e-9)
        }
    }

    func testPlacesAreAskedForNearThePinAndSent() throws {
        server.on("searchPublicChat", DemoServer.placesBot)
        server.on("getInlineQueryResults") { DemoServer.places($0) }
        let picker = LocationPicker(account: account, maps: MapPictures(account: account), chat: 3001, start: (1, 2), zoom: 16, scale: 1)
        let libraries = Screens.declarations(["locationPicker"])
        picker.install(into: libraries)
        var answers: [LoomRecord] = []
        let found = expectation(description: "places")
        let stop = picker.search((10, 20), "museum", true) { value in
            guard case let .record(record) = value else { return }
            answers.append(record)
            if record["loading"]?.isTruthy == false { found.fulfill() }
        }
        wait(for: [found], timeout: 5)
        let request = try XCTUnwrap(server.requests("getInlineQueryResults").first)
        XCTAssertEqual(try XCTUnwrap(TDSchema.shared).problems(request), [])
        XCTAssertEqual(request.object("user_location")?.double("latitude"), 10)
        XCTAssertEqual(request.int("chat_id"), 3001)
        let item = try XCTUnwrap(answers.last?["items"]?.asList?.first)
        guard case let .record(row) = item else { return XCTFail() }
        XCTAssertEqual(row["title"]?.asString, "Loom Museum")
        XCTAssertEqual(row["color"]?.asString, "#e56dd6")
        let place = try XCTUnwrap(picker.place(.record(["kind": .string("location"), "location": .null, "venue": row["id"] ?? .null])))
        XCTAssertEqual(try send(place.content).object("venue")?.string("title"), "Loom Museum")
        let point = try XCTUnwrap(picker.place(.record(["kind": .string("location"), "venue": .null, "location": .record(["latitude": .double(3), "longitude": .double(4)])])))
        XCTAssertEqual(try send(point.content).object("location")?.double("longitude"), 4)
        XCTAssertNil(picker.place(nil))
        stop()
    }

    func testMenusOfferMoreOptionsAndTasks() throws {
        func ids(_ content: [String: Any]) throws -> [String] {
            let message = HistoryMessage(TDObject("message", ["id": 5, "chat_id": 3001, "date": 1, "content": content]))
            return MessageMenu.items(for: message, permissions: MessagePermissions()).map(\.id)
        }
        let poll: [String: Any] = ["@type": "poll", "options": [[String: Any]](), "type": ["@type": "pollTypeRegular"]]
        XCTAssertTrue(try ids(["@type": "messagePoll", "poll": poll, "can_add_option": true]).contains("addOption"))
        XCTAssertFalse(try ids(["@type": "messagePoll", "poll": poll, "can_add_option": false]).contains("addOption"))
        XCTAssertTrue(try ids(["@type": "messageChecklist", "list": ["@type": "checklist", "can_add_tasks": true]]).contains("addTasks"))
        XCTAssertFalse(try ids(["@type": "messageChecklist", "list": ["@type": "checklist"]]).contains("addTasks"))
    }

    func testARecordingTakesTheReplyTheTopicAndTheWay() {
        pane.setPlace(.topic(.forum(5)))
        pane.setReply(7)
        let options = pane.optionsForSending { $0.silent = true }
        XCTAssertEqual(options.topic, .forum(5))
        XCTAssertTrue(options.silent)
        XCTAssertNotNil(options.reply)
        XCTAssertNil(pane.replyTo)
        XCTAssertNil(pane.optionsForSending().reply)
    }
}
