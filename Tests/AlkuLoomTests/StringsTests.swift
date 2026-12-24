@testable import AlkuLoom
import TDClient
import XCTest

final class StringsTests: XCTestCase {
    func testRussianPluralForms() {
        let cases: [(Int, String)] = [(0, "many"), (1, "one"), (2, "few"), (4, "few"), (5, "many"), (11, "many"), (12, "many"),
                                      (14, "many"), (21, "one"), (22, "few"), (25, "many"), (101, "one"), (111, "many"), (4567, "many"), (1461, "one")]
        for (count, form) in cases {
            XCTAssertEqual(Strings.pluralForm(count, language: "ru"), form, "\(count)")
        }
    }

    func testEnglishPluralForms() {
        XCTAssertEqual(Strings.pluralForm(1, language: "en"), "one")
        XCTAssertEqual(Strings.pluralForm(0, language: "en"), "other")
        XCTAssertEqual(Strings.pluralForm(21, language: "en"), "other")
    }

    func testSystemLanguage() {
        XCTAssertEqual(Strings.systemLanguage([:]), "en")
        XCTAssertEqual(Strings.systemLanguage(["LANG": "ru_RU.UTF-8"]), "ru")
        XCTAssertEqual(Strings.systemLanguage(["LANG": "C.UTF-8"]), "en")
        XCTAssertEqual(Strings.systemLanguage(["LANG": "en_US.UTF-8", "LC_MESSAGES": "ru_RU.UTF-8"]), "ru")
        XCTAssertEqual(Strings.systemLanguage(["LC_ALL": "de_DE", "LANG": "ru_RU"]), "de")
        XCTAssertEqual(Strings.systemLanguage(["LANGUAGE": "uk:en"]), "uk")
        XCTAssertEqual(Strings.systemLanguage(["ALKUGRAM_LANG": "ru", "LANG": "en_US"]), "ru")
        // The order of gettext: LANGUAGE, LC_ALL, LC_MESSAGES, LANG; one set to C hides those after it.
        XCTAssertEqual(Strings.systemLanguage(["LANGUAGE": "ru:en", "LC_ALL": "de_DE.UTF-8", "LANG": "en_US.UTF-8"]), "ru")
        XCTAssertEqual(Strings.systemLanguage(["LC_ALL": "", "LC_MESSAGES": "", "LANG": "ru_RU.UTF-8"]), "ru")
        XCTAssertNil(Strings.namedLanguage(["LC_ALL": "C", "LANG": "ru_RU.UTF-8"]))
        XCTAssertNil(Strings.namedLanguage(["LANG": "POSIX"]))
    }

    /// Started by a service, the program has no locale: the system's own file names it.
    func testSystemLanguageFromFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("locale-\(UUID().uuidString).conf")
        try "# a note\nLANG=\"ru_RU.UTF-8\"\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(Strings.systemLanguage(Strings.systemEnvironment([:], files: ["/nonexistent", file.path])), "ru")
        XCTAssertEqual(Strings.systemLanguage(Strings.systemEnvironment(["LANG": "de_DE"], files: [file.path])), "de")
    }

    func testRussianMemberStatus() {
        let ru = Strings(language: "ru")
        XCTAssertEqual(ru.plural("Peer.Status.Member", 4567, separated: true), "\(Strings.separated(4567)) участников")
        XCTAssertEqual(ru.plural("Peer.Status.Member", 1), "1 участник")
        XCTAssertEqual(ru.plural("Peer.Status.Member", 3), "3 участника")
        XCTAssertEqual(ru.plural("Peer.Status.Member.Online", 1461), "1461 в сети")
        XCTAssertEqual(ru("Chat.Header.PinnedMessage"), "Закреплённое сообщение")
        XCTAssertEqual(ru("Chat.GroupCall.Title"), "Видеочат")
    }

    func testEnglishFallback() {
        let en = Strings(language: "en")
        XCTAssertEqual(en.plural("Peer.Status.Member", 4567, separated: true), "\(Strings.separated(4567)) members")
    }
}

final class HeaderLayoutTests: XCTestCase {
    func testPinnedBesideTitleWhenWide() {
        let layout = ChatHeaderPanels.layout(width: 870, clusterCount: 2, titleContent: 230, hasPinned: true, hasCall: true)
        XCTAssertTrue(layout.pinnedInline)
        XCTAssertEqual(layout.titleWidth, 230)
        XCTAssertEqual(layout.pinnedX, 12 + 230 + 10)
        XCTAssertEqual(layout.pinnedX + layout.pinnedWidth, 870 - 12 - 88 - 10)
        XCTAssertEqual(layout.slots, ["groupcall"])
    }

    func testPinnedUnderTitleWhenNarrow() {
        let layout = ChatHeaderPanels.layout(width: 590, clusterCount: 2, titleContent: 230, hasPinned: true, hasCall: true)
        XCTAssertFalse(layout.pinnedInline)
        XCTAssertEqual(layout.slots, ["groupcall", "pinned"])
        XCTAssertEqual(layout.stackHeight, 80)
        // With panels under it the title fills the bar up to the cluster.
        XCTAssertEqual(layout.titleWidth, 590 - 12 - 88 - 10 - 12)
    }

    /// Saved Messages' search is 35 higher for its tags, and never beside the title (ChatHeaderState.primaryHeight).
    func testSearchWithTags() {
        let layout = ChatHeaderPanels.layout(width: 870, clusterCount: 2, titleContent: 230, hasPinned: false, hasCall: false, hasSearch: true, searchHasTags: true)
        XCTAssertEqual(layout.slots, ["search"])
        XCTAssertEqual(layout.stackHeight, 75)
        XCTAssertEqual(ChatHeaderPanels.layout(width: 590, clusterCount: 2, titleContent: 230, hasPinned: false, hasCall: false, hasSearch: true).stackHeight, 40)
    }

    /// The order under the bar (ChatHeaderController): tabs, video chat, live locations, the chat's own panel, translation, advert.
    func testPanelsUnderTheBar() {
        let all = ChatHeaderPanels.layout(width: 500, clusterCount: 2, titleContent: 230, hasPinned: true, hasCall: true, hasTranslate: true, hasLive: true, hasBot: true, hasTabs: true)
        XCTAssertEqual(all.slots, ["tabs", "groupcall", "live", "pinned", "translate", "bot"])
        // Requests stand before the pinned message, a fee before everything.
        XCTAssertEqual(ChatHeaderPanels.layout(width: 1200, clusterCount: 2, titleContent: 230, hasPinned: true, hasCall: false, hasRequests: true).slots, ["requests"])
        XCTAssertEqual(ChatHeaderPanels.layout(width: 1200, clusterCount: 2, titleContent: 230, hasPinned: true, hasCall: false, hasRequests: true, hasFee: true).slots, ["fee"])
        // 550 points between the edge and the buttons put the pinned message beside the title.
        let edge = 550.0 + 12 + 88 + 10 + 12
        XCTAssertTrue(ChatHeaderPanels.layout(width: edge, clusterCount: 2, titleContent: 230, hasPinned: true, hasCall: false).pinnedInline)
        XCTAssertFalse(ChatHeaderPanels.layout(width: edge - 1, clusterCount: 2, titleContent: 230, hasPinned: true, hasCall: false).pinnedInline)
        // Beside a strip of topics the panels leave it its 92 points.
        let strip = ChatHeaderPanels.layout(width: 500, clusterCount: 2, titleContent: 230, hasPinned: true, hasCall: false, strip: true)
        XCTAssertEqual(strip.stackX, 104)
        XCTAssertEqual(strip.stackWidth, 500 - 104 - 12)
    }

    func testWhereAForumsTopicsAre() {
        func place(_ flags: [String: Any], narrow: Bool = false, saved: String? = nil) -> TopicsPlace {
            .resolve(forum: TDObject("supergroup", flags), narrowList: narrow, saved: saved)
        }
        XCTAssertEqual(place(["is_forum": true, "has_forum_tabs": true]), .strip)
        XCTAssertEqual(place(["is_forum": true, "has_forum_tabs": true], saved: "horizontal"), .tabs)
        XCTAssertEqual(place(["is_forum": true]), .none)
        XCTAssertEqual(place(["is_forum": true], narrow: true), .strip)
        XCTAssertEqual(place(["is_forum": true, "has_forum_sidebar": true], narrow: true), .none)
        XCTAssertEqual(place([:], narrow: true), .none)
    }

    func testCompactTitleWithoutPanels() {
        let layout = ChatHeaderPanels.layout(width: 870, clusterCount: 3, titleContent: 230, hasPinned: false, hasCall: false)
        XCTAssertEqual(layout.titleWidth, 230)
        XCTAssertTrue(layout.slots.isEmpty)
    }

    /// No text the app shows names the Mac's keys, Finder or "this Mac" (MacWords.swift).
    func testWordsOfThisComputer() {
        for language in ["en", "ru"] {
            let strings = Strings(language: language)
            XCTAssertTrue(strings("Widget.Recent.Desc").contains("Ctrl+K"), strings("Widget.Recent.Desc"))
            XCTAssertTrue(strings("ChatList.Search.Placeholder").contains("Ctrl+K"))
            for (key, text) in Strings.read(language) where !key.hasPrefix("AlkuGram.") {
                XCTAssertNil(text.range(of: "[⌘⌥⇧]|(this|your|another) Mac(?![\\p{L}])|этом Mac(?![\\p{L}])", options: .regularExpression), "\(key): \(text)")
            }
        }
        let ru = Strings(language: "ru")
        XCTAssertEqual(ru("Context.ShowInFinder"), "Показать в папке")
        XCTAssertEqual(ru("Appearance.Settings.Font"), "Шрифт")
        XCTAssertNotEqual(ru("Appearance.Settings.MonochromeInfo"), Strings(language: "en")("Appearance.Settings.MonochromeInfo"))
        XCTAssertEqual(Strings.linuxWords("On this MacBook, ⌥⌘S"), "On this MacBook, Alt+Ctrl+S")
    }
}
