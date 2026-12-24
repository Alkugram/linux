@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Every kind of message TDLib knows has words of its own, in Russian and in English, and a row that can be drawn.
@MainActor
final class ContentTextTests: XCTestCase {
    var account: Account!
    var history: ChatHistoryLibrary!
    let saved = (ServiceText.context, MessagePreview.localize)

    func use(_ language: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("content-\(UUID().uuidString)")
        let strings = Strings(language: language)
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        for update in Demo.updates() { account.store.apply(update) }
        MessagePreview.localize = { strings($0, fallback: $1) }
        ServiceText.context.plural = { key, english, count in
            let text = strings.pluralTemplate(key, count)
            return text == key ? english : text
        }
        ServiceText.context.store = account.store
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: strings)
        history.loadsFromServer = false
    }

    override func tearDown() async throws { (ServiceText.context, MessagePreview.localize) = saved }

    func message(_ content: [String: Any], id: Int64 = 1) -> TDObject {
        TDObject("message", ["id": id, "chat_id": 3002, "date": 1_700_000_000, "sender_id": ["@type": "messageSenderUser", "user_id": 2001],
                             "is_outgoing": id % 2 == 0, "content": content])
    }

    /// Names of types ("messageGift"), string keys ("Chat.Service.…") and placeholders nobody filled.
    func leaks(_ text: String) -> Bool {
        text.range(of: #"\b(message|update|input)[A-Z]\w+|\b[A-Z]\w+(\.[A-Z]\w+)+|%(\d\$)?[@d]|\*\*"#, options: .regularExpression) != nil
    }

    func strings(in value: Value, _ found: inout [String]) {
        switch value {
        case let .string(text): if !text.contains(":") && !text.hasPrefix("icon.") && !text.hasPrefix("#") { found.append(text) }
        case let .list(items): items.forEach { strings(in: $0, &found) }
        case let .record(fields): fields.forEach { strings(in: $0.value, &found) }
        default: break
        }
    }

    func testEveryKindOfMessageHasItsWords() throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        let types = schema.constructors(of: "MessageContent")
        XCTAssertGreaterThan(types.count, 100)
        for language in ["en", "ru"] {
            try use(language)
            var id: Int64 = 0, texts = Set<String>()
            for type in types + ["messageHologram"] {
                for content in [["@type": type], schema.sample(type)] {
                    id += 1
                    let object = message(content, id: id)
                    let preview = MessagePreview.text(object)
                    XCTAssertFalse(leaks(preview), "\(language) \(type): \(preview)")
                    if content.count > 1 { XCTAssertFalse(preview.isEmpty, "\(language) \(type)") }
                    if ServiceText.types.contains(type), type != "messageCustomServiceAction", language == "ru", content.count > 1 { // (that one's words are the server's)
                        XCTAssertNotNil(preview.range(of: "[а-яА-Я]", options: .regularExpression), "\(type): \(preview)")
                    }
                    account.history.insert([object])
                    let shown = try XCTUnwrap(account.history.messages(3002).first { $0.id == id }, type)
                    XCTAssertEqual(shown.isService, ServiceText.types.contains(type), type)
                    history.show(3002)
                    var found: [String] = []
                    for row in history.rows(forMessage: id) { if let value = history.presentations[row] { strings(in: value, &found) } }
                    texts.formUnion(found)
                    for text in found where leaks(text) { XCTFail("\(language) \(type) row: \(text)") }
                    account.history.forget(3002, [id])
                }
            }
            XCTAssertGreaterThan(texts.count, 100) // the rows' words are really looked at
        }
    }

    func testNamesInServiceMessagesOpenTheirProfiles() throws {
        try use("en")
        account.history.insert(Demo.contentMessages(now: 1_700_000_000))
        history.show(3002)
        let targets = history.rows(forMessage: 50045).flatMap { history.hits(row: $0) }.map(\.target)
        XCTAssertTrue(targets.contains("peer:2001"), "\(targets)")
    }

    func testCardsAndCoveredMediaAreClickable() throws {
        try use("en")
        account.history.insert(Demo.contentMessages(now: 1_700_000_000))
        history.show(3002)
        func targets(_ id: Int64) -> [String] { history.rows(forMessage: id).flatMap { history.hits(row: $0) }.map(\.target) }
        for (id, kind) in [(50021, "call"), (50025, "giveaway"), (50027, "unlock"), (50028, "media"), (50034, "vcard"), (50035, "peer"), (50036, "map"),
                           (50037, "map"), (50039, "spoiler"), (50042, "secret")] as [(Int64, String)] {
            XCTAssertTrue(targets(id).contains { $0.hasPrefix(kind + ":") }, "\(id): \(targets(id))")
        }
        // A picture under a spoiler or one that destroys itself does not open before it is uncovered.
        for id in [50039, 50042] as [Int64] { XCTAssertFalse(targets(id).contains { $0.hasPrefix("media:") }, "\(id)") }
    }

    func testVCard() {
        let card = VCard("BEGIN:VCARD\r\nVERSION:3.0\r\nN:Holt;Mira;;;\r\nitem1.TEL;TYPE=CELL:+7 900 123\r\n -45-67\r\nEMAIL;TYPE=HOME:mira@example.com\r\n"
            + "ORG:North Bakery;Ovens\r\nTITLE:Baker\r\nBDAY:1990-05-14\r\nADR;TYPE=HOME:;;1 Long\\, Road;Town;;123;\r\nEND:VCARD")
        XCTAssertEqual(card.fields.map(\.value), ["+7 900 123-45-67", "mira@example.com", "1 Long, Road\nTown\n123"])
        XCTAssertEqual(card.fields.map(\.kind), ["phone", "email", "address"])
        XCTAssertEqual(card.organization, "North Bakery, Ovens")
        XCTAssertEqual(card.birthday?.year, 1990)
        XCTAssertTrue(VCard("").isEmpty)
        XCTAssertTrue(VCard("garbage").isEmpty)
    }
}
