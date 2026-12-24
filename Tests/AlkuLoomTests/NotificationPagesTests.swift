@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
import TDClient
import XCTest

@MainActor
final class NotificationPagesTests: SecurityTestCase {
    override func setUp() async throws {
        try await super.setUp()
        let demo = DemoSettings(server, account: account)
        demoSettings = demo
        demo.begin()
        account.onRawUpdate = { [unowned self] update in settings.take(update) }
    }
    var demoSettings: DemoSettings!

    func testScopesReallyMute() async throws {
        let view = try page("settings.notifications")
        await settle("the scopes") { settings.server["notify.groupChats"] != nil && !view.runtime.root.children.isEmpty }
        settings.changeChat(3001) { $0["use_default_mute_for"] = true; $0["mute_for"] = 0 }
        XCTAssertEqual(account.store.chats[3001]?.muted, false)
        settings.perform("notifications.openCategory", [.string("groupChats")])
        XCTAssertEqual(pushed.last?.document, "settings.notificationcategory")
        let category = try page("settings.notificationcategory")
        await settle("the category") { text(category).count > 40 }
        settings.perform("notifications.toggleCategory")
        await settle("the request") { server.requests("setScopeNotificationSettings").last?.object("scope")?.type == "notificationSettingsScopeGroupChats" }
        XCTAssertGreaterThan(server.requests("setScopeNotificationSettings").last?.object("notification_settings")?.int("mute_for") ?? 0, 0)
        await settle("the chat is muted with its kind") { account.store.chats[3001]?.muted == true }
    }

    func testRefusedChangeIsTakenBack() async throws {
        _ = try page("settings.notifications")
        await settle("the scopes") { settings.server["notify.privateChats"] != nil }
        server.fail("setScopeNotificationSettings", "FLOOD_WAIT_3")
        settings.notifyCategory = "privateChats"
        settings.perform("notifications.toggleCategoryPreviews")
        XCTAssertEqual(settings.server["notify.privateChats"]?.bool("show_preview"), false)
        await settle("the old value") { settings.server["notify.privateChats"]?.bool("show_preview") == true }
    }

    func testExceptions() async throws {
        _ = try page("settings.notifications")
        await settle("the scopes") { settings.server["notify.privateChats"] != nil }
        settings.notifyCategory = "privateChats"
        settings.perform("notifications.editException", [.string("2001"), .bool(false)])
        let window = try XCTUnwrap(modals.top)
        await settle("the tones") { text(window.view).contains("Harbor") }
        window.view.runtime.set("mute", .string("off"))
        window.view.runtime.set("sound", .string("classic.2"))
        window.view.handle("primary")
        await settle("the request") { !server.requests("setChatNotificationSettings").isEmpty }
        let sent = try XCTUnwrap(server.requests("setChatNotificationSettings").last?.object("notification_settings"))
        XCTAssertFalse(sent.bool("use_default_mute_for"))
        XCTAssertGreaterThan(sent.int("mute_for") ?? 0, 0)
        XCTAssertTrue(sent.bool("use_default_sound"), "the app's own tones stay on this device")
        let chat = try XCTUnwrap(account.store.chats[2001])
        XCTAssertTrue(chat.muted)
        XCTAssertEqual(NotificationTone.effective(chat.raw, store: account.store) { settings.settings.string($0) }, "classic.2")
        XCTAssertTrue(settings.notificationExceptions("privateChats").contains { $0.chat.id == 2001 })
        settings.perform("notifications.removeExceptions", [.list([.string("2001")])])
        XCTAssertFalse(settings.notificationExceptions("privateChats").contains { $0.chat.id == 2001 })
        XCTAssertNil(settings.settings.string(NotificationTone.key(chat: 2001)))
    }

    func testTonesAndReset() async throws {
        _ = try page("settings.notifications")
        await settle("the sounds") { settings.savedSounds.count == 2 && settings.server["notify.reactions"] != nil }
        settings.perform("notifications.reactionSound")
        XCTAssertEqual(pushed.last?.document, "settings.notificationsound")
        settings.perform("notifications.setTone", [.string("cloud.2")])
        await settle("the reactions' sound") { server.requests("setReactionNotificationSettings").last?.object("notification_settings")?.int("sound_id") == 2 }
        settings.perform("notifications.tone")
        settings.perform("notifications.setTone", [.string("modern.3")])
        XCTAssertEqual(settings.settings.string("notifications.tone"), "modern.3")
        for id in ["default", "modern.11", "classic.0", "classic.7"] {
            XCTAssertNotNil(NotificationTone.file(id).flatMap { TonePlayer.bundled($0) }, id)
        }
        XCTAssertNotNil(TonePlayer.bundled("sent", "mp3"))
        settings.settings.set(NotificationTone.key(category: "channels"), "modern.1")
        settings.perform("notifications.resetAll")
        await settle("the reset") { settings.settings.string(NotificationTone.key(category: "channels")) == nil }
        await settle("no exceptions") { settings.notificationExceptions("groupChats").isEmpty }
    }

    func testContactsJoined() async throws {
        settings.perform("notifications.toggle", [.string("contactsJoined")])
        await settle("the option") { server.requests("setOption").first?.string("name") == "disable_contact_registered_notifications" }
        XCTAssertEqual(account.store.options["disable_contact_registered_notifications"] as? Bool, true)
    }
}
