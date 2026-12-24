@testable import AlkuLoom
import LoomCore
import XCTest

/// Settings ▸ AlkuGram.
final class AlkuGramPagesTests: XCTestCase {
    func settings() -> LocalSettings {
        LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("alku-\(UUID().uuidString)/settings.json"))
    }

    func testRowsAreUniqueAndHaveTexts() {
        let rows = AlkuGramPage.all(settings()).flatMap(\.rows)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertFalse(rows.contains { $0.title.isEmpty })
        XCTAssertFalse(rows.contains { AlkuGramPage.notBuilt.contains($0.id) }, "what is not built is not shown")
    }

    /// The Mac's pages come in its order, whoever makes them; this client's own after them.
    func testPagesHaveTheMacsOrder() {
        func page(_ id: String) -> AlkuGramPage { AlkuGramPage(id: id, title: id, summary: "", footer: nil, rows: []) }
        let pages = AlkuGramPage.ordered(AlkuGramPage.all(settings()) + ["hidden", "alk", "updates", "plugins", "mcp"].map(page))
        XCTAssertEqual(pages.map(\.id), ["privacy", "editsAndDeletes", "chats", "wallet", "hidden", "mcp", "larp", "plugins", "media", "appearance", "alk", "updates"])
        XCTAssertEqual(pages[0].rows.last?.id, "presence")
    }

    /// Each switch starts as on the Mac, and turning it writes the Mac's key.
    func testSwitchesUseTheMacsKeysAndDefaults() {
        let local = settings()
        let on: Set<AlkuGramSwitch> = [.unreadCountOnAvatars, .showSecondsInTime, .showDeletedMark, .showProfileIdRow, .dimDeletedMessages, .showEditedMark,
                                       .showEditHistory, .buttonContextMenu, .hideAds, .tripleTapEnabled, .hideExpiredSubscriptions, .showViewsGain,
                                       .ignoreCopyProtection, .massBlockSkipContacts, .massBlockSkipAdmins, .massBlockSkipBots, .askSpyStories, .checkUpdates, .showAlkuGramPresence, .showAlkBadges, .sendStats, .sendCrashes, .hiddenEnabled, .hiddenMatchCovers, .hideWallet]
        for item in AlkuGramSwitch.allCases { XCTAssertEqual(item.isOn(in: local), on.contains(item), item.rawValue) }
        XCTAssertEqual(AlkuGramNumber.mentionInlineBotsLimit.value(in: local), 3)
        XCTAssertEqual(AlkuGramNumber.repeatSendIntervalMs.value(in: local), 1000)
        XCTAssertEqual(AlkuGramNumber.chatLockInterval.value(in: local), -1)
        guard case let .toggle(get, set)? = AlkuGramPage.all(local).flatMap(\.rows).first(where: { $0.id == "spy" })?.kind else { return XCTFail() }
        XCTAssertFalse(get())
        set(true)
        XCTAssertTrue(get() && local.bool("alkugram.spyMode"))
    }
}
