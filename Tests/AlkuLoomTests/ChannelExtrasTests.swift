@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// What a channel or group may do besides its Edit page's older rows: automatic translation and the main profile tab.
@MainActor
final class ChannelExtrasTests: AdminTestCase {
    func testAutomaticTranslation() async throws {
        demo = DemoAdmin(account: account, server: server, boostLevel: 2)
        let edit = await open(AdminEditPage(admin, channel))
        func row() -> AdminEditPage.Row? { edit.sections().flatMap(\.rows).first { $0.id == "translate" } }
        XCTAssertNil(row()?.on, "level 2: a badge, no switch")
        XCTAssertNotEqual(row()?.level, "")
        edit.open("translate")
        await wait("the boost window") { modals.isOpen }
        XCTAssertEqual(server.requests("toggleSupergroupHasAutomaticTranslation").count, 0)
        _ = modals.key(53)
        demo = DemoAdmin(account: account, server: server, boostLevel: 3)
        await wait("a switch") { row()?.on == false }
        edit.open("translate")
        await wait("on") { row()?.on == true }
        XCTAssertTrue(try last("toggleSupergroupHasAutomaticTranslation").bool("has_automatic_translation"))
        edit.open("translate")
        await wait("off") { row()?.on == false }
        let ofGroup = await open(AdminEditPage(admin, group))
        XCTAssertNil(ofGroup.sections().flatMap(\.rows).first { $0.id == "translate" }, "channels only")
    }

    func testMainTab() async throws {
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let avatars = admin.avatars
        let profile = ProfileLibrary(account: account, avatars: avatars, strings: .shared, history: ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: .shared), palette: { palette })
        for (i, type) in ["Document", "PhotoAndVideo"].enumerated() {
            server.on("getChatMessageCount", when: { $0.object("filter")?.type == "searchMessagesFilter" + type }) { _ in TDObject("count", ["count": 3 + i]) }
        }
        profile.show(channel, fromChat: false)
        await wait("tabs") { profile.availableTabs.count >= 2 }
        XCTAssertFalse(profile.canSetMainTab(profile.availableTabs[0].id), "it is first already")
        XCTAssertTrue(profile.canSetMainTab("files"))
        XCTAssertFalse(profile.canSetMainTab("members"))
        try await profile.setMainTab("files")
        XCTAssertEqual(try last("setSupergroupMainProfileTab").object("main_profile_tab")?.type, "profileTabFiles")
        await wait("files stand first") { profile.availableTabs.first?.id == "files" }
        demo.setRights(channel, ["postMessages"])
        await pause()
        XCTAssertFalse(profile.canSetMainTab("media"))
    }
}
