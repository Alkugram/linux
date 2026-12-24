@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Links on demo mode's stand-in for TDLib: where each kind leads, and that nothing is joined, started, sent or added
/// before its dialog's button is pressed.
@MainActor
final class LinkTests: XCTestCase {
    var demo: DemoServer!
    var account: Account!
    var modals: ModalHost!
    var pickers: PeerPicker!
    var opener: LinkOpener!
    var opened: [String] = []

    /// What must wait for a click.
    static let changes = ["joinChatByInviteLink", "joinChat", "sendBotStartMessage", "sendMessage", "addProxy", "enableProxy", "addChatFolderByInviteLink"]
    var changed: [String] { demo.server.requests.map(\.type).filter(Self.changes.contains) }

    override func setUp() async throws {
        demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("links-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        DemoSearch.install(demo, account: account)
        let strings = Strings.shared, palette = try XCTUnwrap(Palette.builtIn("day"))
        let theme = AppTheme(palette: palette, scale: 1).loomTheme
        let avatars = Avatars(account: account, palette: palette, scale: 1)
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
        opener = LinkOpener(account: account, avatars: avatars, strings: strings, modals: modals, pickers: pickers)
        opener.folderSharing = FolderSharing(account: account, strings: strings, modals: modals, service: ChatFolderService(account: account))
        opened = []
        opener.openChat = { [weak self] in self?.opened.append("chat \($0)") }
        opener.openProfile = { [weak self] in self?.opened.append("profile \($0)") }
        opener.openMessage = { [weak self] chat, message, _ in self?.opened.append("message \(chat) \(message ?? 0)") }
        opener.setDraft = { [weak self] in self?.opened.append("draft \($0)") }
        opener.openOutside = { [weak self] in self?.opened.append("outside \($0)") }
    }

    override func tearDown() async throws {
        for request in demo.server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [], request.type) }
    }

    func settle(_ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    // MARK: Which links are Telegram's

    func testTelegramLinksNeverLeaveTheApp() {
        for link in ["https://t.me/durov", "http://t.me/durov", "t.me/durov", "T.ME/durov", "https://T.me./x", "https://telegram.me/x", "https://telegram.dog/x", "https://durov.t.me",
                     "tg://resolve?domain=durov", "TG:resolve?domain=durov", " tg://x", "https://t.me:443/x", "https://user@t.me/x", "https:t.me/x", "https:\\\\t.me/x", "//t.me/x",
                     "t.me:443/x", "https://t.me?x", "https://t.me"] {
            XCTAssertTrue(LinkAction.isTelegram(link), link)
            XCTAssertNil(LinkAction.external(link), link)
        }
        for link in ["https://telegram.org", "https://example.com/t.me/x", "https://nott.me/x", "https://t.me.example.com", "example.com", "mailto:a@t.me.org", "https://example.com/?u=https://t.me/x"] {
            XCTAssertFalse(LinkAction.isTelegram(link), link)
            XCTAssertNotNil(LinkAction.external(link), link)
        }
        for link in ["file:///etc/passwd", "javascript:alert(1)", "/etc/passwd", "--help", "", "steam://run/1", "a\nb"] { XCTAssertNil(LinkAction.external(link), link) }
        XCTAssertEqual(LinkAction.external("example.com:8080/x"), "https://example.com:8080/x")
    }

    func testReadsTDLibsLinkTypes() {
        func action(_ type: String, _ fields: [String: Any] = [:]) -> LinkAction { LinkAction(TDObject("internalLinkType" + type, fields), url: "u") }
        XCTAssertEqual(action("VideoChat", ["chat_username": "a", "invite_hash": "h", "is_live_stream": true]), .videoChat(username: "a", hash: "h"))
        XCTAssertEqual(action("PublicChat", ["chat_username": "a", "draft_text": "d", "open_profile": true]), .publicChat(username: "a", draft: "d", profile: true))
        XCTAssertEqual(action("BotStart", ["bot_username": "b", "start_parameter": "p", "autostart": true]), .bot(username: "b", parameter: "p"))
        XCTAssertEqual(action("BotStartInGroup", ["bot_username": "b", "start_parameter": "", "administrator_rights": ["@type": "chatAdministratorRights"]]),
                       .unsupported(type: "internalLinkTypeBotStartInGroup"))
        XCTAssertEqual(action("Settings", ["section": ["@type": "settingsSectionDevices", "subsection": ""]]), .settings("sessions"))
        XCTAssertEqual(action("Settings"), .tab("settings"))
        XCTAssertEqual(action("Proxy"), .proxy(nil))
        XCTAssertEqual(action("PremiumFeaturesPage"), .paid(.premium))
        XCTAssertEqual(action("UpgradedGift", ["name": "LoomShuttle-7"]), .paid(.gift(name: "LoomShuttle-7")))
        XCTAssertEqual(action("Settings", ["section": ["@type": "settingsSectionMyStars", "subsection": ""]]), .paid(.stars))
    }

    // MARK: Opening

    func testChatsMessagesAndPhones() async {
        await opener.route("https://t.me/alkugram")
        await opener.route("https://t.me/+15550100")
        await opener.route("https://t.me/linuxporting/10010")
        XCTAssertEqual(opened.prefix(2), ["chat 4001", "profile 2005"])
        XCTAssertTrue(opened.last?.hasPrefix("message 3001 ") == true)
        await opener.route("https://t.me/nothing")
        await opener.route("https://t.me/premium")
        opener.open("https://example.com")
        XCTAssertEqual(opened.count, 4)
        XCTAssertEqual(opened.last, "outside https://example.com")
        XCTAssertEqual(changed, [])
    }

    func testStickerLinksGoToTheWindow() async {
        var set = ""
        opener.openStickers = { name, _ in set = name }
        await opener.route("https://t.me/addstickers/demo")
        XCTAssertEqual(set, "demo")
    }

    // MARK: Confirmations

    /// Opens a link, waits for its dialog and closes it: nothing may have been sent. Then again with its button.
    func confirm(_ link: String, sends request: String) async throws {
        opener.open(link)
        await settle { modals.isOpen }
        XCTAssertTrue(modals.isOpen, "\(link) asks first")
        XCTAssertEqual(changed, [], "\(link) sent something before a click")
        _ = modals.key(53)
        await settle { !modals.isOpen }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(changed, [], "\(link) sent something after being cancelled")
        opener.open(link)
        await settle { modals.isOpen }
        try await Task.sleep(nanoseconds: 50_000_000)
        try XCTUnwrap(modals.top).press()
        await settle { !changed.isEmpty && !modals.isOpen }
        XCTAssertEqual(changed, [request])
        XCTAssertFalse(modals.isOpen)
    }

    func testInviteJoinsAfterTheButton() async throws {
        try await confirm("https://t.me/+demo", sends: "joinChatByInviteLink")
        await settle { opened.contains("chat 3003") }
        XCTAssertEqual(opened, ["chat 3003"])
    }

    func testInviteWithApprovalSendsARequest() async throws {
        try await confirm("https://t.me/+request", sends: "joinChatByInviteLink")
        XCTAssertEqual(opened, [])
    }

    func testAGuardBotsPageOpensAfterTheButton() async throws {
        opener.openGuard = { [weak self] in self?.opened.append("guard \($0) \($1)") }
        try await confirm("https://t.me/+guard", sends: "joinChatByInviteLink")
        await settle { !opened.isEmpty }
        XCTAssertEqual(opened, ["guard \(DemoBots.bot) 77"])
    }

    func testInviteOfAMemberOpensTheChat() async {
        await opener.route("https://t.me/+member")
        XCTAssertEqual(opened, ["chat 3002"])
        await opener.route("https://t.me/+expired")
        XCTAssertFalse(modals.isOpen)
        XCTAssertEqual(changed, [])
    }

    func testPaidInviteIsNotJoined() async {
        demo.server.on("checkChatInviteLink") { _ in
            TDObject("chatInviteLinkInfo", ["chat_id": 0, "accessible_for": 0, "title": "Paid", "subscription_info": ["@type": "chatInviteLinkSubscriptionInfo", "can_reuse": false]])
        }
        await opener.route("https://t.me/+demo")
        XCTAssertFalse(modals.isOpen)
        XCTAssertEqual(changed, [])
    }

    func testBotStartsAfterTheButton() async throws {
        try await confirm("https://t.me/weatherbot?start=hello", sends: "sendBotStartMessage")
        XCTAssertEqual(demo.server.requests("sendBotStartMessage").first?.string("parameter"), "hello")
    }

    func testProxyIsAddedAfterTheButton() async throws {
        try await confirm("https://t.me/proxy", sends: "addProxy")
        XCTAssertEqual(demo.server.requests("addProxy").first?.object("proxy")?.string("server"), "proxy.example.com")
        XCTAssertTrue(demo.server.requests("pingProxy").isEmpty, "the proxy is not contacted before Check Status")
    }

    func testFolderIsAddedAfterTheButton() async throws {
        try await confirm("https://t.me/addlist/demo", sends: "addChatFolderByInviteLink")
        XCTAssertEqual(ChatSearch.ids(demo.server.requests("addChatFolderByInviteLink").first?["chat_ids"]), [3001, 3003, 4001])
    }

    func testSharePutsTheTextInTheComposer() async {
        opener.open("https://t.me/share")
        await settle { modals.isOpen }
        try? await Task.sleep(nanoseconds: 50_000_000)
        modals.top?.view.handle("togglePeer", [.string("2002")])
        await settle { opened.count == 2 }
        XCTAssertEqual(opened, ["chat 2002", "draft https://example.com\nLook at this"])
        XCTAssertEqual(changed, [])
    }

    /// t.me/bg/<name>: TDLib finds the wallpaper, the preview gets it; nothing is set.
    func testAWallpaperLink() async {
        demo.server.on("getInternalLinkType") { _ in TDObject("internalLinkTypeBackground", ["background_name": "abc"]) }
        demo.server.on("searchBackground") { _ in TDObject("background", ["id": "5", "name": "abc"]) }
        var shown: [String] = []
        opener.openBackground = { shown.append($0.string("name") ?? "") }
        await opener.route("https://t.me/bg/abc")
        XCTAssertEqual(shown, ["abc"])
        XCTAssertEqual(demo.server.requests("searchBackground").first?.string("name"), "abc")
        demo.server.on("searchBackground") { _ in TDObject("error", ["code": 400, "message": "WALLPAPER_INVALID"]) }
        await opener.route("https://t.me/bg/abc")
        XCTAssertEqual(shown, ["abc"])
    }

    func testTheLeastActiveChatsAreLeftOnlyAfterAYes() async throws {
        let day = Date(timeIntervalSince1970: 1_766_448_000)
        func ago(_ days: Double) -> String { let a = InactiveChats.activity(day.addingTimeInterval(-days * 86400), now: day); return "\(a.count) \(a.unit)" }
        XCTAssertEqual([0, 10, 45, 400, 600].map(ago), ["0 week", "1 week", "1 month", "1 year", "2 year"])

        demo.server.on("getPremiumLimit") { _ in TDObject("premiumLimit", ["default_value": 500, "premium_value": 1000]) }
        demo.server.on("getInactiveSupergroupChats") { _ in TDObject("chats", ["total_count": 1, "chat_ids": [4001]]) }
        demo.server.on("leaveChat") { _ in TDObject("ok") }
        let avatars = Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1)
        let page = InactiveChats(account: account, avatars: avatars, strings: .shared, modals: modals)
        page.open()
        let view = try XCTUnwrap(modals.top).view
        for _ in 0..<200 where view.element(id: "_id_peer_4001") == nil { try? await Task.sleep(nanoseconds: 10_000_000); view.updateNow() }
        view.handle("pick", [.string("_id_peer_4001")])
        modals.primary(modals.top!)
        for _ in 0..<200 where modals.top == nil || modals.top?.view === view { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(demo.server.requests("leaveChat").isEmpty)
        modals.top?.view.handle("pick", [.string("ok")])
        for _ in 0..<200 where demo.server.requests("leaveChat").isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(demo.server.requests("leaveChat").first?.int("chat_id"), 4001)
    }
}
