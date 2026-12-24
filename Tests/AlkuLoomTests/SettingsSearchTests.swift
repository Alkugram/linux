@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
import TDClient
import XCTest

final class SettingsSearchTests: SecurityTestCase {
    var search: SettingsSearch!
    var opened: [String] = []
    var was = ""

    override func setUp() async throws {
        try await super.setUp()
        was = Strings.shared.language
        Strings.shared.setLanguage("en")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("search-\(UUID().uuidString)")
        search = SettingsSearch(account: account, strings: .shared, local: LocalSettings(url: folder.appendingPathComponent("settings.json")), settings: settings)
        search.onOpen = { [unowned self] row, state in opened.append(row + (state["focus"]?.asString.map { " " + $0 } ?? "")); return true }
        search.onOpenURL = { [unowned self] in opened.append($0) }
        search.onOpenChat = { [unowned self] in opened.append("chat \($0)") }
        server.on("getWebPageInstantView") { _ in
            func paragraph(_ text: [String: Any]) -> [String: Any] { ["@type": "pageBlockParagraph", "text": text] }
            let plain: (String) -> [String: Any] = { ["@type": "richTextPlain", "text": $0] }
            func item(_ title: String, _ url: String) -> [String: Any] {
                ["@type": "pageBlockListItem", "label": "•", "blocks": [paragraph(["@type": "richTextUrl", "text": plain(title), "url": url, "is_cached": true])]]
            }
            return TDObject("webPageInstantView", ["blocks": [
                ["@type": "pageBlockBlockQuote", "blocks": [paragraph(plain("Contents"))], "credit": plain("")] as [String: Any],
                paragraph(["@type": "richTextBold", "text": plain("Security")]),
                ["@type": "pageBlockList", "items": [item("How secure is it?", "https://telegram.org/faq#q-secure"), item("How do I delete my account?", "https://telegram.org/faq#q-how-do-i-delete-my-account")]] as [String: Any],
            ]])
        }
    }

    override func tearDown() async throws {
        Strings.shared.setLanguage(was)
        try await super.tearDown()
    }

    private func ids(_ key: String) -> [String] {
        guard case let .record(result) = search.results() else { return [] }
        return (result[key]?.asList ?? []).compactMap { if case let .record(row) = $0 { return row["id"]?.asString } else { return $0.asString } }
    }
    private func id(_ space: Int64, _ number: Int64) -> String { String(space << 32 | number) }

    func testEveryItemHasItsWords() {
        let items = search.items()
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        for item in items { XCTAssertFalse(item.title.isEmpty || item.title.contains("Settings.") || item.title.contains("Storage."), "\(item.id): \(item.title)") }
    }

    func testFindsOpensAndRemembers() async throws {
        guard case .null = search.results() else { return XCTFail("nothing without the field") }
        search.search(focused: true, "")
        XCTAssertEqual(ids("recentIds"), [])
        search.search(focused: true, "wallp")
        XCTAssertEqual(ids("items"), [id(9, 2)], "by its other name")
        search.search(focused: true, "auto gif")
        XCTAssertEqual(ids("items"), [id(8, 8)])
        search.open(8 << 32 | 8)
        XCTAssertEqual(opened, ["data autoplayGifs"])
        search.search(focused: true, "two-step")
        search.open(7 << 32 | 8)
        XCTAssertEqual(pushed.last?.document, "settings.twostep")
        search.search(focused: true, "")
        XCTAssertEqual(ids("recentIds"), [id(7, 8), id(8, 8)])
    }

    func testTheFAQAndSupport() async throws {
        search.search(focused: true, "account")
        await settle("the questions") { !ids("faq").isEmpty }
        XCTAssertEqual(ids("faq"), [id(15, 1)])
        search.open(15 << 32 | 1)
        XCTAssertEqual(opened, ["https://telegram.org/faq#q-how-do-i-delete-my-account"])
        server.on("getSupportUser") { _ in TDObject("user", ["id": 2001]) }
        server.on("createPrivateChat") { _ in TDObject("chat", ["id": 2001]) }
        let asking = Task { @MainActor in await search.askQuestion(modals) }
        await settle("asked") { modals.isOpen }
        XCTAssertTrue(server.requests("getSupportUser").isEmpty)
        await answer("ok")
        await asking.value
        XCTAssertEqual(opened.last, "chat 2001")
    }
}
