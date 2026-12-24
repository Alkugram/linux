@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
import TDClient
import XCTest

@MainActor
final class StoragePagesTests: SecurityTestCase {
    var demoSettings: DemoSettings!
    override func setUp() async throws {
        try await super.setUp()
        demoSettings = DemoSettings(server, account: account)
        demoSettings.begin()
        account.onRawUpdate = { [unowned self] update in settings.take(update) }
    }

    func testRules() {
        let chat = account.store.chats[2001], group = account.store.chats[3001], local = settings.settings
        XCTAssertTrue(AutoDownload.allows(.photo, size: 50 << 20, in: chat, local))
        XCTAssertTrue(AutoDownload.allows(.video, size: 9 << 20, in: chat, local))
        XCTAssertFalse(AutoDownload.allows(.video, size: 11 << 20, in: chat, local))
        XCTAssertFalse(AutoDownload.allows(.file, size: 1, in: chat, local))
        settings.perform("dataStorage.openCategory", [.string("file")])
        XCTAssertEqual(pushed.last?.document, "settings.auto_download")
        settings.perform("autoDownload.toggle", [.string("groupChats")])
        settings.perform("autoDownload.setSize", [.int(3)])
        XCTAssertTrue(AutoDownload.allows(.file, size: 49 << 20, in: group, local))
        XCTAssertFalse(AutoDownload.allows(.file, size: 49 << 20, in: chat, local))
        XCTAssertFalse(AutoDownload.isDefault(local))
        XCTAssertFalse(AutoDownload.preloads(size: 20 << 20, in: chat, local))
        settings.perform("autoDownload.setPreload", [.bool(true)])
        XCTAssertTrue(AutoDownload.preloads(size: 20 << 20, in: chat, local))
        settings.perform("dataStorage.setAutoDownload", [.bool(false)])
        XCTAssertFalse(AutoDownload.allows(.photo, size: 1, in: chat, local))
        settings.perform("dataStorage.reset")
        XCTAssertTrue(AutoDownload.isDefault(local))
    }

    func testNetworkUsage() async throws {
        let view = try page("settings.network_usage")
        await settle("the totals") { text(view).contains("890") || text(view).contains("4") && text(view).count > 80 }
        view.handle("resetConfirmed", [])
        await settle("the request") { !server.requests("resetNetworkStatistics").isEmpty }
        XCTAssertEqual(settings.server["data.network"]?.objects("entries").count, 0)
    }

    func testStorageByTypeAndChat() async throws {
        settings.openStorage()
        let view = try page("storage.usage")
        await settle("the statistics") { text(view).contains("GB") }
        await settle("the chats") { text(view).contains(account.store.chats[2001]!.title) }
        XCTAssertTrue(server.requests("optimizeStorage").isEmpty)
        // Photos only.
        view.handle("pickCategory", [.string("photos")])
        view.handle("clearAll", [])
        await answer("ok")
        await settle("the request") { !server.requests("optimizeStorage").isEmpty }
        let sent = try XCTUnwrap(server.requests("optimizeStorage").last)
        XCTAssertEqual(Set(sent.objects("file_types").map(\.type)), ["fileTypePhoto", "fileTypeSelfDestructingPhoto"])
        XCTAssertEqual((sent["chat_ids"] as? [Any])?.count, 0)
        await settle("the photos are gone") { settings.server["storage"]?.objects("by_chat").contains { $0.objects("by_file_type").contains { $0.object("file_type")?.type == "fileTypePhoto" } } == false }
        // One chat's.
        settings.perform("storageUsage.clear", [.string("2001")])
        await settle("the second request") { server.requests("optimizeStorage").count == 2 }
        XCTAssertEqual((server.requests("optimizeStorage").last?["chat_ids"] as? [Any])?.compactMap { ($0 as? NSNumber)?.int64Value }, [2001])
    }

    func testKeepingMediaDeletesOnlyWhatTheUserLimited() async throws {
        settings.enforceStorage()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(server.requests("optimizeStorage").isEmpty, "forever and no limit: nothing is deleted")
        settings.settings.set("storage.exceptions", [[NSNumber(value: 2001), NSNumber(value: 2_147_483_647)]])
        settings.perform("storageUsageScreen.keepMedia", [.string("privateChats"), .int(86400)])
        await settle("the request") { !server.requests("optimizeStorage").isEmpty }
        let sent = try XCTUnwrap(server.requests("optimizeStorage").last)
        XCTAssertEqual(sent.int("ttl"), 86400)
        let chats = (sent["chat_ids"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value }
        XCTAssertFalse(chats.isEmpty)
        XCTAssertFalse(chats.contains(2001), "kept forever")
        XCTAssertFalse(chats.contains(3001), "a group")
        settings.enforcesStorage = false
        settings.perform("storageUsageScreen.limit", [.int(5)])
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(server.requests("optimizeStorage").count, 1)
    }

    func testSensitiveContentAsksFirst() async throws {
        settings.perform("dataStorage.setSensitive", [.bool(true)])
        await answer("ok")
        await settle("the option") { server.requests("setOption").last?.string("name") == "ignore_sensitive_content_restrictions" }
    }
}
