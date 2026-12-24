@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// AlkuGram's additions to profiles and the search, on a stand-in TDLib.
@MainActor
final class AlkuGramProfileTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var settings: LocalSettings!
    var before: LocalSettings!

    override func setUp() async throws {
        before = LocalSettings.shared
        settings = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("profile-\(UUID().uuidString).json"))
        LocalSettings.shared = settings
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("profile-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        account.client.deliver = { $0() }
        for update in Demo.updates() { account.store.apply(update) }
    }
    override func tearDown() async throws { LocalSettings.shared = before }

    // MARK: The id row

    func testDataCenterComesFromTheFileId() {
        // 02 00 00 00 | 04 00 00 00, zeros packed; the same with TDLib's file reference flag in the type.
        XCTAssertEqual(ProfileId.dataCenter("AgADBAADqqqq"), 4)
        XCTAssertEqual(ProfileId.dataCenter(Data([1, 0, 2, 2, 2, 0, 3, 9]).base64EncodedString()), 2)
        XCTAssertNil(ProfileId.dataCenter(Data([2, 0, 3, 99, 0, 3, 9]).base64EncodedString()), "no such data center")
        XCTAssertNil(ProfileId.dataCenter(""))
        XCTAssertNil(ProfileId.dataCenter("not a file"))
        XCTAssertNil(ProfileId.dataCenter(nil))
    }

    func testIdRowPrefersTelegramsMonth() {
        let raw = TDObject("user", ["profile_photo": ["@type": "profilePhoto", "small": ["@type": "file", "remote": ["@type": "remoteFile", "id": "AgADBAADqqqq"] as [String: Any]] as [String: Any]] as [String: Any]])
        let bar = TDObject("chatActionBarReportAddBlock", ["account_info": ["@type": "accountInfo", "registration_month": 3, "registration_year": 2021] as [String: Any]])
        XCTAssertEqual(ProfileId.text(805158066, raw: raw, actionBar: bar, russian: false), "805158066 · DC4 · Mar 2021")
        XCTAssertEqual(ProfileId.text(805158066, raw: raw, actionBar: nil, russian: false), "805158066 · DC4 · ≈ Jul 2019")
        XCTAssertEqual(ProfileId.text(805158066, raw: nil, actionBar: TDObject("chatActionBarAddContact"), russian: false), "805158066 · ≈ Jul 2019")
    }

    // MARK: Find by id

    func testOnlyAnIdAsksForAPerson() async {
        for query in ["1234", "12345a", "@12345", "00000", "12345678901234567890", "", "１２３４５"] {
            let found = await account.person(byId: query)
            XCTAssertNil(found, query)
        }
        XCTAssertTrue(server.requests.isEmpty, "nothing is asked for a text that is no id")
        server.on("getUser") { TDObject("user", ["id": $0.int("user_id") ?? 0, "first_name": "Found", "type": ["@type": "userTypeRegular"] as [String: Any]]) }
        server.on("createPrivateChat") { TDObject("chat", ["id": $0.int("user_id") ?? 0, "title": "Found", "type": ["@type": "chatTypePrivate", "user_id": $0.int("user_id") ?? 0] as [String: Any]]) }
        let found = await account.person(byId: " 777123456 ")
        XCTAssertEqual(found, 777_123_456)
        XCTAssertEqual(account.store.users[777_123_456]?.firstName, "Found")
        XCTAssertEqual(server.requests.map(\.type), ["getUser", "createPrivateChat"], "both only make the person known to this client")
        for request in server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], []) }
    }

    func testAnUnknownIdFindsNobody() async {
        server.on("getUser", TDObject("error", ["code": 400, "message": "User not found"]))
        let found = await account.person(byId: "777123456")
        XCTAssertNil(found)
        XCTAssertTrue(server.requests("createPrivateChat").isEmpty)
    }

    // MARK: Rating

    func testRatingDetails() {
        let now = 1_800_000_000
        let rating = PeerRating(level: 3, stars: 13_500, current: 12_000, next: 19_000)
        let text = PeerRating.details(rating, pending: PeerRating(level: 4, stars: 20_000, current: 19_000, next: 27_000), date: now + 5 * 86_400 + 7_300, now: now)
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 10, text)
        XCTAssertTrue(lines[0].contains("+6\u{2009}500"), lines[0])
        XCTAssertTrue(lines[1].contains("5") && lines[1].contains("2"), lines[1])
        XCTAssertTrue(lines[2].contains("20\u{2009}000"), lines[2])
        XCTAssertTrue(lines[5].contains("4") && lines[5].contains("19\u{2009}000") && lines[5].contains("5\u{2009}500"), lines[5])
        XCTAssertEqual(PeerRating.details(PeerRating(level: 100, stars: 900_000_000, current: 836_885_652, next: nil), pending: nil, date: 0, now: now), "", "the last level has nothing after it")
        XCTAssertEqual(PeerRating.details(PeerRating(level: -1, stars: -50, current: 0, next: nil), pending: nil, date: 0, now: now), "")
        XCTAssertEqual(PeerRating.thresholds.count, 101)
        XCTAssertEqual(PeerRating.format(-1_234_567), "-1\u{2009}234\u{2009}567")
        XCTAssertEqual([0, 1, 10, 11, 19, 20, 90, 100].map(PeerRating.shape), [1, 1, 10, 10, 10, 20, 90, 90])
    }

    // MARK: LARP

    func testLarpChangesOnlyTheOwnProfileOnThisScreen() throws {
        let me = try XCTUnwrap(account.store.myId), raw = try XCTUnwrap(account.store.users[me]?.raw), other = try XCTUnwrap(account.store.users[2001]?.raw)
        XCTAssertEqual(Larp.shown(raw, me: me)?.string("phone_number"), raw.string("phone_number"), "off by default")
        settings.set("alkugram.larpOfficialBadge", true)
        settings.set("alkugram.larpBotBadgeFileId", 5_368_324_170_671_202_286)
        settings.set("alkugram.larpPhoneMode", 2)
        settings.set("alkugram.larpPhone", "+7 999 123-45-67")
        let shown = try XCTUnwrap(Larp.shown(raw, me: me))
        XCTAssertEqual(shown.object("verification_status")?.bool("is_verified"), true)
        XCTAssertEqual(shown.object("verification_status")?.int("bot_verification_icon_custom_emoji_id"), 5_368_324_170_671_202_286)
        XCTAssertEqual(shown.string("phone_number"), "79991234567")
        settings.set("alkugram.larpPhoneMode", 1)
        XCTAssertEqual(Larp.shown(raw, me: me)?.string("phone_number"), "")
        XCTAssertEqual(Larp.shown(other, me: me)?.object("verification_status")?.bool("is_verified") ?? false, other.object("verification_status")?.bool("is_verified") ?? false)
        XCTAssertEqual(Larp.shown(other, me: me)?.string("phone_number"), other.string("phone_number"))
        // The store, which requests are made from, stays as Telegram has it; nothing is sent.
        XCTAssertEqual(account.store.users[me]?.raw.string("phone_number"), raw.string("phone_number"))
        XCTAssertTrue(server.requests.isEmpty)
    }

    // MARK: A bought username

    func testTheCardsColoursComeFromTheName() {
        // Java's hashCode over 19: also of a negative hash, and whatever the case.
        XCTAssertEqual(UsernameCardPalette.all.count, 19)
        for (name, index) in [("durov", 0), ("Penguin", 15), ("telegram_collectible_name", 6), ("a", 2)] {
            XCTAssertEqual(UsernameCardPalette.palette(username: name), UsernameCardPalette.all[index], name)
        }
        XCTAssertEqual(UsernameCardPalette.palette(username: "DUROV"), UsernameCardPalette.palette(username: "durov"))
        XCTAssertEqual(UsernameCardPalette.hex(0x3d95ba), "#3D95BA")
    }

    private func profile() throws -> ProfileLibrary {
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let avatars = Avatars(account: account, palette: palette, scale: 1)
        return ProfileLibrary(account: account, avatars: avatars, strings: .shared, history: ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: .shared), palette: { palette })
    }

    /// The name in the bar is its own text: measuring the full-size one must not draw over it (it was cut off).
    func testTheNameInTheBarIsNotTheHeadersText() throws {
        let profile = try profile()
        profile.show(2001, fromChat: false)
        let bar = profile.shapedName(size: 14), full = profile.shapedName(size: 18)
        XCTAssertLessThan(bar.size.width, full.size.width)
        XCTAssertEqual(profile.shapedName(size: 14).spans, bar.spans, "still registered as it was")
    }

    /// The ring turns only when the stories take longer than 0.2 s, and stops when they are here.
    func testTheRingTurnsWhileStoriesLoad() async throws {
        let profile = try profile()
        profile.show(2001, fromChat: false)
        profile.setRingLoading(2001, true)
        XCTAssertFalse(profile.isRingLoading)
        profile.setRingLoading(2001, false)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(profile.isRingLoading, "they came at once")
        profile.setRingLoading(2002, true)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(profile.isRingLoading, "another's stories")
        profile.setRingLoading(2001, true)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(profile.isRingLoading)
        profile.setRingLoading(2001, false)
        XCTAssertFalse(profile.isRingLoading)
    }

    /// The small photo goes with the header to the large one's middle.
    func testThePhotoMovesWithTheOpening() throws {
        let profile = try profile()
        profile.show(2001, fromChat: false)
        profile.width = 800; profile.viewport = 800
        XCTAssertEqual(profile.openedHeight, 164)
        profile.photoOpening = 0.5
        XCTAssertEqual(profile.openedHeight, (164 + profile.bigPhotoHeight) / 2)
        profile.photoOpening = 1
        XCTAssertEqual(profile.openedHeight, profile.bigPhotoHeight)
    }

    func testAClickOnABoughtNameOpensItsCard() throws {
        var raw = try XCTUnwrap(account.store.users[2001]?.raw.fields)
        raw["usernames"] = ["@type": "usernames", "active_usernames": ["marina_demo", "Marina", "m_2"], "collectible_usernames": ["marina"]] as [String: Any]
        account.store.apply(TDObject("updateUser", ["user": raw]))
        let profile = try profile()
        var copied: [String] = [], opened: [(String, Int64)] = [], otherwise: (() -> Void)?
        profile.onCopy = { copied.append($0) }
        profile.onCollectible = { opened.append(($0, $1)); otherwise = $2 }
        profile.show(2001, fromChat: false)
        let row = try XCTUnwrap(profile.cards().flatMap(\.rows).first { $0.id == "username" })
        XCTAssertTrue(row.value.hasPrefix("@marina_demo\n") && row.value.hasSuffix("@Marina, @m_2"), row.value)
        XCTAssertEqual(row.copy, "@marina_demo")
        let pieces = profile.usernamePieces(row, (.black, .black))
        XCTAssertEqual(pieces.compactMap(\.link), ["username:marina_demo", "username:Marina", "username:m_2"])
        XCTAssertEqual(pieces.map(\.text).joined(), row.value)
        profile.openRowLink("username:marina_demo")
        XCTAssertEqual(copied, ["@marina_demo"])
        profile.openRowLink("username:Marina")
        XCTAssertEqual(opened.map(\.0), ["Marina"]); XCTAssertEqual(opened.map(\.1), [2001])
        otherwise?()
        XCTAssertEqual(copied, ["@marina_demo", "@Marina"], "Telegram knew nothing of it")
    }

    func testTheCardTellsWhatTelegramSays() throws {
        let palette = try XCTUnwrap(Palette.builtIn("day")), emoji = CustomEmoji(account: account, palette: palette)
        var opened: [String] = []
        let modals = ModalHost(strings: .shared) { document, _ in opened.append(document); throw CocoaError(.featureUnsupported) }
        let stars = StarsLibrary(account: account, strings: .shared, modals: modals, avatars: Avatars(account: account, palette: palette, scale: 1), emoji: emoji,
                                 art: GiftArt(emoji: emoji, icons: IconStore(palette: palette, scale: 1), scale: 1), palette: { palette })
        server.on("getCollectibleItemInfo", TDObject("error", ["code": 400, "message": "COLLECTIBLE_NOT_FOUND"]))
        var missed = 0
        stars.openUsername("marina", owner: 2001) { missed += 1 }
        XCTAssertEqual(missed, 1); XCTAssertEqual(opened, [])
        let info = TDObject("collectibleItemInfo", ["purchase_date": 1_735_000_000, "currency": "USD", "amount": 26_350, "cryptocurrency": "TON", "cryptocurrency_amount": "48500000000", "url": "https://fragment.com/username/marina"])
        server.on("getCollectibleItemInfo", info)
        stars.openUsername("marina", owner: 2001) { missed += 1 }
        XCTAssertEqual(opened, ["fragment.collectible"]); XCTAssertEqual(missed, 1)
        guard case let .record(card) = stars.usernameCard("marina", 2001, info), case let .record(colours)? = card["card"] else { return XCTFail() }
        XCTAssertEqual(card["crypto"]?.asString, "48.5")
        XCTAssertTrue(card["fiat"]?.asString?.contains("263") == true, card["fiat"]?.asString ?? "")
        XCTAssertEqual(colours["center"]?.asString, UsernameCardPalette.hex(UsernameCardPalette.palette(username: "marina").center))
        stars.openNumber("88800001234", owner: 2001) { missed += 1 }
        XCTAssertEqual(opened.count, 2); XCTAssertEqual(missed, 1)
        guard case let .record(number) = stars.numberCard("88800001234", 2001, info) else { return XCTFail() }
        XCTAssertEqual(number["kind"]?.asString, "phoneNumber")
        XCTAssertEqual(number["formattedPhone"]?.asString, ChatHistoryLibrary.formatPhone("88800001234"))
        XCTAssertEqual(Set(server.requests.map(\.type)), ["getCollectibleItemInfo"], "nobody else is asked for a price")
        for request in server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], []) }
    }

    func testThePremiumStarStandsAfterTheNameUntilAnEmojiDoes() throws {
        let profile = try profile()
        profile.show(2001, fromChat: false)
        var raw = try XCTUnwrap(account.store.users[2001]?.raw.fields)
        raw["is_premium"] = true; raw["emoji_status"] = nil; raw["verification_status"] = nil
        account.store.apply(TDObject("updateUser", ["user": raw]))
        XCTAssertEqual(profile.badge()?.image, "icon.peerPremium")
        raw["emoji_status"] = ["@type": "emojiStatus", "type": ["@type": "emojiStatusTypeCustomEmoji", "custom_emoji_id": "77"] as [String: Any]] as [String: Any]
        account.store.apply(TDObject("updateUser", ["user": raw]))
        XCTAssertEqual(profile.badge()?.image, "\(CustomEmoji.statusPrefix)77")
    }

    // MARK: Widgets

    func testANumberFromFragmentOpensItsWindow() throws {
        let profile = try profile()
        var copied: [String] = [], opened: [String] = []
        profile.onCopy = { copied.append($0) }
        profile.onCollectibleNumber = { digits, owner, otherwise in opened.append("\(digits) \(owner)"); otherwise() }
        profile.show(2001, fromChat: false)
        profile.openNumber(ProfileLibrary.Row(id: "phone", value: "+1 555", copy: "+1555"))
        XCTAssertEqual(opened, [])
        profile.openNumber(ProfileLibrary.Row(id: "phone", value: "+888 0000 1234", copy: "+88800001234"))
        XCTAssertEqual(opened, ["88800001234 2001"])
        XCTAssertEqual(copied, ["+1555", "+88800001234"], "what Telegram knows nothing of is copied")
        func label() -> String? { profile.cards().flatMap(\.rows).first { $0.id == "phone" }?.label }
        XCTAssertEqual(label(), Strings.shared("PeerInfo.Phone", fallback: "phone"))
        var raw = try XCTUnwrap(account.store.users[2001]?.raw.fields)
        raw["phone_number"] = "88800001234"
        account.store.apply(TDObject("updateUser", ["user": raw]))
        XCTAssertEqual(label(), Strings.shared("PeerInfo.AnonymousPhone", fallback: "anonymous phone"))
    }

    func testBotWidgets() {
        func shown(_ caption: String) -> String? {
            let content: [String: Any] = ["@type": "messageWidget", "html": "<b>x</b>", "caption": ["@type": "formattedText", "text": caption] as [String: Any]]
            return ChatHistoryLibrary.unsupportedText(HistoryMessage(TDObject("message", ["id": 1, "chat_id": 2001, "content": content])), .shared)
        }
        XCTAssertTrue(shown("Departures")?.hasSuffix("\nDepartures") == true)
        XCTAssertFalse(shown("")?.contains("\n") ?? true)
        settings.set("alkugram.disableBotWidgets", true)
        XCTAssertEqual(shown("Departures"), Strings.shared("Chat.Message.UnsupportedNew", fallback: "This message is not supported in your version of Telegram. Please update to the latest version."))
        XCTAssertTrue(AlkuGramPage.all(settings).flatMap(\.rows).contains { $0.id == "botWidgets" })
    }
}
