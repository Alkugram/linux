@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// The shared building blocks without a window: modals, forms, the peer picker and server changes, on a fake TDLib.
@MainActor
final class BuildingBlocksTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var modals: ModalHost!
    var pickers: PeerPicker!
    var avatars: Avatars!

    override func setUp() async throws {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("blocks-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        for update in Demo.updates() { account.store.apply(update) }
        let strings = Strings.shared
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let theme = AppTheme(palette: palette, scale: 1).loomTheme
        avatars = Avatars(account: account, palette: palette, scale: 1)
        modals = ModalHost(strings: strings) { name, libraries in
            var context = LoomUIContext(theme: theme, localize: { strings($0) })
            context.libraries = libraries
            let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: theme, environment: AppEnvironment(strings: strings), frame: .zero,
                                native: context, trust: .app)
            view.install(libraries: libraries)
            return view
        }
        modals.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        pickers = PeerPicker(account: account, avatars: avatars, pane: ChatPaneLibrary(account: account, avatars: avatars, strings: strings), strings: strings, modals: modals)
    }

    /// Lets the main queue's work run until `done` (2 seconds at most).
    func settle(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    // MARK: Modals

    func testAlertAnswersWithTheButtonAndOptions() async throws {
        var answer: (String?, [Bool])?
        let modal = try XCTUnwrap(modals.openAlert(title: "Delete", text: "Sure?", options: [("For everyone", true), ("Report", false)],
                                                   buttons: [.init("ok", "Delete", .red), .init("cancel", "Cancel")]) { answer = ($0, $1) })
        XCTAssertTrue(modals.isOpen)
        XCTAssertGreaterThan(modal.view.frame.height, 80)
        XCTAssertLessThan(modal.view.frame.height, 260, "sized to its content")
        modal.view.handle("toggle", [.int(1)])
        XCTAssertEqual(modals.key(36), true, "Return presses the main button")
        await settle { answer != nil }
        XCTAssertEqual(answer?.0, "ok")
        XCTAssertEqual(answer?.1, [true, true])
        XCTAssertFalse(modals.isOpen)
        XCTAssertNil(modals.key(36), "no modal: the window has its keys")
    }

    func testEscapeCancelsTheTopModalOnly() async {
        var answers: [String] = []
        modals.info(text: "one") { answers.append("one") }
        modals.info(text: "two") { answers.append("two") }
        XCTAssertEqual(modals.key(53), true)
        await settle { !answers.isEmpty }
        XCTAssertEqual(answers, ["two"])
        XCTAssertEqual(modals.stack.count, 1)
    }

    func testFormValidatesAndReturnsItsValues() async throws {
        var form = ModalForm(title: "Folder", sections: [.init(rows: [.text("name", placeholder: "Name", value: "", limit: 12), .toggle("muted", "Muted", on: false),
                                                                      .choice("kind", options: [("a", "A"), ("b", "B")], selected: "a")])])
        form.check = { $0.text("name").isEmpty ? .init("name", "Empty") : nil }
        var values: ModalForm.Values?
        let modal = try XCTUnwrap(modals.openForm(form) { values = $0 })
        let runtime = modal.view.runtime
        modal.press()
        await settle { if case let .record(e)? = runtime.value(of: "error") { return e["text"]?.asString == "Empty" }; return false }
        XCTAssertTrue(modals.isOpen, "refused")
        XCTAssertFalse(modal.isLoading)
        runtime.set("t0", .string("Work"))
        modal.view.handle("toggle", [.string("muted")])
        modal.view.handle("choose", [.string("kind"), .string("b")])
        modal.press()
        await settle { values != nil }
        XCTAssertEqual(values, .init(texts: ["name": "Work"], flags: ["muted": true], choices: ["kind": "b"]))
    }

    func testMacInputDocumentsAnswer() async throws {
        var result: Value?
        let modal = try XCTUnwrap(modals.open("input.options", button: "Done", state: [
            "options": .list(["A", "B"].map { .record(["title": .string($0), "editable": .bool(true)]) }),
            "selection": .list([.bool(false), .bool(true)]), "selectOne": .bool(true)]) { result = $0 })
        modal.view.handle("choose", [.int(0)])
        modal.press()
        await settle { result != nil }
        XCTAssertEqual(result?.asList?.map(\.isTruthy), [true, false])
    }

    // MARK: Peer picker

    func ids(_ request: PeerPickerRequest, query: String = "", loaded: String? = nil) async throws -> [Int64] {
        var ended = false
        let modal = try XCTUnwrap(pickers.open(request) { _ in ended = true })
        let session = try XCTUnwrap(pickers.session)
        if let loaded { await settle { !server.requests(loaded).isEmpty && !session.sections().allSatisfy(\.ids.isEmpty) } }
        if !query.isEmpty { session.search(query) }
        let ids = session.sections().flatMap(\.ids)
        modal.finish(nil)
        await settle { ended }
        return ids
    }

    func testPickerFilters() async throws {
        let store = account.store
        let groups = try await ids(.init(kinds: .groups))
        XCTAssertFalse(groups.isEmpty)
        XCTAssertTrue(groups.allSatisfy { store.chats[$0]?.userId == nil && store.chats[$0]?.raw.object("type")?.bool("is_channel") != true })
        let bots = try await ids(.init(kinds: .bots))
        XCTAssertEqual(bots, [2004])
        let found = try await ids(.init(kinds: .users), query: "mari")
        XCTAssertEqual(found, [2001])
        var request = PeerPickerRequest(source: .peers([2001, 2002, 2003]))
        request.excluded = [2002]
        request.allows = { $0 != 2003 }
        let peers = try await ids(request)
        XCTAssertEqual(peers, [2001])
    }

    func testPickerContactsAndMembers() async throws {
        server.on("getContacts") { _ in TDObject("users", ["user_ids": [2002, 2001]]) }
        let contacts = try await ids(.init(source: .contacts), loaded: "getContacts")
        XCTAssertEqual(contacts, [2001, 2002], "by name")
        server.on("searchChatMembers") { _ in
            TDObject("chatMembers", ["members": [["@type": "chatMember", "member_id": ["@type": "messageSenderUser", "user_id": 2003]]]])
        }
        let members = try await ids(.init(source: .members(of: -100)), loaded: "searchChatMembers")
        XCTAssertEqual(members, [2003])
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for sent in server.requests { XCTAssertEqual(schema.problems(sent), []) }
    }

    func testPickerReturnsThePickedInOrderWithinTheLimit() async throws {
        var picked: [Int64]?
        let modal = try XCTUnwrap(pickers.open(.init(limit: 2)) { picked = $0 })
        for id in ["2003", "2001", "2002"] { modal.view.handle("togglePeer", [.string(id)]) }
        modal.press()
        await settle { picked != nil }
        XCTAssertEqual(picked, [2003, 2001])
        // One: a tap answers.
        picked = nil
        let single = try XCTUnwrap(pickers.open(.init()) { picked = $0 })
        single.view.handle("togglePeer", [.string("2002")])
        await settle { picked != nil }
        XCTAssertEqual(picked, [2002])
    }

    // MARK: Server changes

    func testServerChangeIsKeptOrTakenBack() async throws {
        let settings = SettingsLibrary(account: account, avatars: avatars, strings: .shared,
                                       settings: LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")))
        var errors: [String] = []
        settings.onError = { errors.append($0) }
        settings.server["privacy.ttl"] = TDObject("accountTtl", ["days": 180])
        func days() -> Int64? { settings.server["privacy.ttl"]?.int("days") }

        settings.setAccountTtl(days: 365)
        XCTAssertEqual(days(), 365, "shown at once")
        await settle { server.requests("setAccountTtl").count == 1 }
        XCTAssertEqual(server.requests.last?.json(), #"{"@type":"setAccountTtl","ttl":{"@type":"accountTtl","days":365}}"#)
        XCTAssertEqual(TDSchema.shared?.problems(try XCTUnwrap(server.requests.last)), [])
        try? await Task.sleep(nanoseconds: 50_000_000)

        server.fail("setAccountTtl", "FLOOD_WAIT_5")
        settings.setAccountTtl(days: 30)
        settings.setAccountTtl(days: 90)
        XCTAssertEqual(days(), 90)
        await settle { errors.count == 2 }
        XCTAssertEqual(errors.count, 2)
        XCTAssertEqual(days(), 365, "back to what the server last confirmed")
    }
}
