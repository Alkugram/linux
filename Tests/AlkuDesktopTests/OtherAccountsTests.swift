@testable import AlkuCore
@testable import AlkuDesktop
import TDClient
import XCTest

/// Notifications from the accounts that are not open, over a stand-in for TDLib.
final class OtherAccountsTests: XCTestCase {
    var servers: [String: FakeTDServer] = [:]
    var made: [String] = []

    @MainActor func makeAccounts(keys: @escaping (URL) async throws -> [Data] = { _ in [Data([7])] }) -> OtherAccounts {
        OtherAccounts(make: { [unowned self] folder in
            let server = FakeTDServer()
            servers[folder.name] = server
            made.append(folder.name)
            let state = { (name: String) in server.push(TDObject("updateAuthorizationState", ["authorization_state": ["@type": name]])) }
            server.on("getOption") { _ in state("authorizationStateWaitTdlibParameters"); return TDObject("optionValueString", ["value": "1"]) }
            server.on("setTdlibParameters") { _ in state("authorizationStateReady"); return TDObject("ok") }
            server.on("close") { _ in state("authorizationStateClosed"); return TDObject("ok") }
            server.fail("loadChats", "Not Found", code: 404)
            let account = Account(config: AccountConfig(directory: folder.url, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
            return .init(folder: folder, account: account, notifier: nil, badge: LauncherBadge(bus: nil, store: account.store, setting: { _ in true }))
        }, keys: keys)
    }
    func folder(_ name: String) -> AccountFolder {
        AccountFolder(name: name, url: FileManager.default.temporaryDirectory.appendingPathComponent("other-\(name)"),
                      info: AccountInfo(userId: 1, firstName: "Name \(name)", lastName: "", phone: "", testDC: true))
    }
    @MainActor func until(_ condition: () -> Bool) async throws { for _ in 0..<400 where !condition() { try await Task.sleep(nanoseconds: 5_000_000) } }

    @MainActor func testItListensAndTellsNobody() async throws {
        let accounts = makeAccounts()
        accounts.listen(to: [folder("2"), folder("3")])
        try await until { servers.count == 2 && servers.values.allSatisfy { !$0.requests("loadChats").isEmpty } }
        XCTAssertEqual(servers["2"]?.requests("setTdlibParameters").first?.string("database_encryption_key"), Data([7]).base64EncodedString())
        servers["2"]?.push(TDObject("updateUnreadMessageCount", ["chat_list": ["@type": "chatListMain"], "unread_count": 9, "unread_unmuted_count": 4]))
        try await until { accounts.unread == 4 }
        XCTAssertEqual(accounts.unread, 4)
        accounts.listeners["2"]?.account.client.send(TDObject("viewMessages", ["chat_id": 1]))
        for server in servers.values { XCTAssertEqual(server.requests.map(\.type).filter { !["getOption", "setTdlibParameters", "loadChats"].contains($0) }, []) }
        // One goes, the other stays.
        accounts.listen(to: [folder("3")])
        try await until { accounts.listeners.count == 1 }
        XCTAssertEqual(Array(accounts.listeners.keys), ["3"])
        XCTAssertEqual(accounts.unread, 0)
        var closed = false
        accounts.stopAll { closed = true }
        try await until { closed }
        XCTAssertTrue(accounts.listeners.isEmpty)
        accounts.listen(to: [folder("3")])
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertTrue(accounts.listeners.isEmpty, "the next program may have it open")
    }

    @MainActor func testConnectedForSomethingElseItNotifiesOfNothing() async throws {
        let accounts = makeAccounts()
        var ready: [String] = [], closed: [String] = []
        accounts.notifies = { false }
        accounts.onReady = { ready.append($0.folder.name) }
        accounts.onClosed = { closed.append($0) }
        accounts.listen(to: [folder("2")])
        try await until { !ready.isEmpty }
        servers["2"]?.push(TDObject("updateUnreadMessageCount", ["chat_list": ["@type": "chatListMain"], "unread_count": 9, "unread_unmuted_count": 4]))
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(accounts.unread, 0)
        accounts.listen(to: [])
        try await until { !closed.isEmpty }
        XCTAssertEqual([ready, closed], [["2"], ["2"]])
    }

    @MainActor func testAnAccountWithoutItsKeyIsLeftAlone() async throws {
        struct Locked: Error {}
        let accounts = makeAccounts { _ in throw Locked() }
        accounts.listen(to: [folder("2")])
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(made, [])
        XCTAssertTrue(accounts.listeners.isEmpty)
    }

    @MainActor func testTheSettingTurnedOffAndOnAgain() async throws {
        let accounts = makeAccounts()
        accounts.listen(to: [folder("2")])
        try await until { accounts.listeners.count == 1 }
        accounts.listen(to: [])
        accounts.listen(to: [folder("2")])
        try await until { made.count == 2 && accounts.listeners.count == 1 }
        XCTAssertEqual(made, ["2", "2"])
        XCTAssertEqual(accounts.listeners.count, 1)
    }
}
