#if BOT_WIDGETS // ALKUGRAM_WIDGETS=1 (docs/widgets.md)
@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUICore
import TDClient
import XCTest

/// Bots' widgets with the Mac's sandbox and a stand-in for the page: what a widget may ask, and what never leaves it.
@MainActor
final class BotWidgetTests: XCTestCase {
    final class Page: BotWidgetPage {
        var onMessage: ((String) -> Void)?
        var onPicture: ((LoomCGImage) -> Void)?
        var onFail: ((String) -> Void)?
        var onPointer: ((CGPoint) -> Void)?
        var touchable = false
        var sent: [String] = [], closed = false, visible = false
        func send(_ json: String) { sent.append(json) }
        func setDark(_ dark: Bool) {}
        func place(_ frame: CGRect) {}
        func setTouchable(_ on: Bool) { touchable = on }
        func setVisible(_ on: Bool) { visible = on }
        func close() { closed = true }
    }

    var server: FakeTDServer!
    var account: Account!
    var widgets: BotWidgets!
    var pages: [Page] = []

    override func setUp() async throws {
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("widgets-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        widgets = BotWidgets(account: account, strings: .shared) { palette }
        widgets.works = { true }
        pages = []
        widgets.makePage = { [unowned self] renderer, _ in
            XCTAssertGreaterThan(renderer.count, 10_000)
            let page = Page()
            pages.append(page)
            DispatchQueue.main.async { page.onMessage?(#"{"type":"ready"}"#) }
            return page
        }
    }

    override func tearDown() async throws {
        widgets.stop()
        LocalSettings.shared.set("alkugram.disableBotWidgets", false)
        try? FileManager.default.removeItem(at: account.config.directory)
    }

    func message(_ html: String, _ more: [String: Any] = [:]) -> HistoryMessage {
        var content: [String: Any] = ["@type": "messageWidget", "width": 0, "height": 0, "html": html, "public_data": "", "chat_data": "gate 4", "widget_id": 0,
                                      "caption": ["@type": "formattedText", "text": "", "entities": []] as [String: Any], "is_copy": false, "can_send_queries": false, "can_send_background_queries": false]
        content.merge(more) { $1 }
        return HistoryMessage(TDObject("message", ["id": 77, "chat_id": 2001, "content": content]))
    }

    func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<400 { if done() { return }; try await Task.sleep(nanoseconds: 25_000_000) }
        XCTFail("no \(what)")
    }

    func start(_ html: String, _ more: [String: Any] = [:]) async throws -> BotWidgetRun {
        let run = try XCTUnwrap(widgets.run(XCTUnwrap(BotWidget(message(html, more)))))
        run.setVisible(true)
        try await wait("page") { !pages.isEmpty }
        try await wait("content") { pages.last?.sent.isEmpty == false }
        return run
    }

    static let asks = "<b>x</b><script>window.said='';TelegramWidget.request('late').then(function(a){said='yes '+a.result},function(e){said='no'})</script>"

    func testTheBotIsAskedOnlyWhenTelegramAllowsIt() async throws {
        server.on("getWidgetQueryAnswer", TDObject("widgetQueryAnswer", ["data": "four"]))
        var run = try await start(Self.asks)
        try await wait("refusal") { run.probe("said")?.contains("no") == true }
        XCTAssertTrue(server.requests.isEmpty)

        run = try await start(Self.asks, ["can_send_queries": true])
        try await wait("refusal without a press") { run.probe("said")?.contains("no") == true }
        XCTAssertTrue(server.requests.isEmpty, "not without a press unless the bot may in the background")

        run = try await start(Self.asks, ["can_send_queries": true, "can_send_background_queries": true])
        try await wait("answer") { run.probe("said")?.contains("yes four") == true }
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(request.string("data"), Data("late".utf8).base64EncodedString())
        XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [])
    }

    func testTheWidgetSeesNoNetworkAndKeepsItsStorage() async throws {
        let html = "<b>x</b><script>localStorage.setItem('n', String(Number(localStorage.getItem('n')||0)+1)); window.out=''; fetch('https://example.com/').then(function(){out+='net '},function(){out+='fetch '}); [function(){new XMLHttpRequest()},function(){new WebSocket('wss://example.com/')},function(){new Worker('x.js')}].forEach(function(f){try{f();out+='net '}catch(e){out+='no '}})</script>"
        var run = try await start(html)
        try await wait("script") { run.probe("window.out")?.contains("fetch") == true }
        XCTAssertTrue(run.probe("window.out")?.contains("no no no ") == true, run.probe("window.out") ?? "")
        XCTAssertFalse(run.probe("window.out")?.contains("net") ?? true)
        XCTAssertTrue(run.probe("TelegramWidget.chatData")?.contains("gate 4") == true)
        XCTAssertFalse(run.probe("JSON.stringify(TelegramWidget)")?.contains("1000") ?? false, "no viewer without the right to ask")
        let file = account.config.directory.appendingPathComponent("widget-storage/2001_77.json")
        try await wait("file") { FileManager.default.fileExists(atPath: file.path) }
        run.stop()
        run.setVisible(false)
        run.setVisible(true)
        run = try XCTUnwrap(widgets.run(at: .message(chat: 2001, id: 77)))
        try await wait("second start") { run.probe("localStorage.getItem('n')")?.contains("2") == true }
        widgets.handle(TDObject("updateDeleteMessages", ["chat_id": 2001, "message_ids": [77], "is_permanent": true, "from_cache": false]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(widgets.run(at: .message(chat: 2001, id: 77)))
        XCTAssertTrue(pages.allSatisfy(\.closed))
    }

    func testPublicDataIsAskedForOnlyWhenSeenAndWanted() async throws {
        server.on("getWidgetPublicData", TDObject("widgetPublicData", ["data": "fresh", "poll_period": 600]))
        let watching = "<b>x</b><script>TelegramWidget.watchPublicData()</script>"
        _ = try await start(watching)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(server.requests.isEmpty, "it is nobody else's")
        let run = try await start(watching, ["widget_id": 9])
        try await wait("data") { run.probe("TelegramWidget.publicData")?.contains("fresh") == true }
        XCTAssertEqual(server.requests.map(\.type), ["getWidgetPublicData"])
        XCTAssertEqual(TDSchema.shared?.problems(server.requests[0]) ?? [], [])
    }

    func testThePointerIsTheirsOnlyWhereNothingCoversThem() async throws {
        let run = try await start("<b>x</b>"), page = try XCTUnwrap(pages.last)
        run.place(CGRect(x: 100, y: 100, width: 200, height: 100))
        run.notice = CGRect(x: 170, y: 70, width: 20, height: 20)
        func at(_ x: CGFloat, _ y: CGFloat, free: Bool = true) -> Bool { run.setTouched(at: CGPoint(x: x, y: y), free: free); return page.touchable }
        XCTAssertTrue(at(150, 150))
        XCTAssertFalse(at(150, 150, free: false), "a bar over it")
        XCTAssertFalse(at(280, 180), "its mark")
        XCTAssertTrue(at(10, 10, free: false), "ready for the pointer")
        run.setTouched(at: nil)
        XCTAssertFalse(page.touchable, "a dialog is open")
    }

    func testTheSwitchEndsThemAll() async throws {
        _ = try await start("<b>x</b>")
        LocalSettings.shared.set("alkugram.disableBotWidgets", true)
        XCTAssertNil(widgets.run(try XCTUnwrap(BotWidget(message("<b>x</b>")))))
        XCTAssertTrue(pages.allSatisfy(\.closed))
        XCTAssertNil(widgets.run(at: .message(chat: 2001, id: 77)))
    }

    func testSizesAndThemes() throws {
        let fixed = try XCTUnwrap(widgets.run(XCTUnwrap(BotWidget(message("<b>x</b>", ["width": 120, "height": 20])))))
        XCTAssertEqual(fixed.size(in: 400), CGSize(width: 200, height: 50))
        XCTAssertEqual(BotWidget.locale("pt_br"), "pt-BR")
        XCTAssertEqual(BotWidget.locale("x"), "en-US")
        XCTAssertNil(BotWidget(message("")))
        let theme = BotWidget.theme(try XCTUnwrap(Palette.builtIn("day")), incoming: true, fontSize: 13), params = try XCTUnwrap(theme["params"] as? [String: String])
        XCTAssertEqual(params["bg_color"], "#f7f7fa")
        XCTAssertEqual(params.count, 15)
        XCTAssertTrue(params.values.allSatisfy { $0.count == 7 })
    }

    // MARK: In place of a bot's profile

    func testTheProfilesWidgetAndItsMenu() async throws {
        var info: [String: Any] = ["@type": "botInfo", "privacy_policy_url": "https://example.com/privacy", "profile_widget": ["@type": "botProfileWidget", "html": Self.asks, "public_data": "", "chat_data": "", "can_send_queries": true, "can_send_background_queries": true] as [String: Any]]
        server.on("getUserFullInfo") { _ in TDObject("userFullInfo", ["bot_info": info]) }
        server.on("getBotProfileWidgetQueryAnswer", TDObject("widgetQueryAnswer", ["data": "four"]))
        account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": 2004, "first_name": "Weather Bot", "last_name": "", "type": ["@type": "userTypeBot"] as [String: Any],
                                                             "usernames": ["@type": "usernames", "active_usernames": ["weatherbot"]] as [String: Any]] as [String: Any]]))
        let palette = try XCTUnwrap(Palette.builtIn("day")), avatars = Avatars(account: account, palette: palette, scale: 1)
        let profile = ProfileLibrary(account: account, avatars: avatars, strings: .shared,
                                     history: ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: .shared), palette: { palette })
        profile.widgets = widgets
        profile.show(2004, fromChat: false)
        try await wait("widget") { profile.shownWidget != nil }
        let widget = try XCTUnwrap(profile.shownWidget), run = try XCTUnwrap(widgets.run(widget))
        XCTAssertEqual(widget.place, .profile(bot: 2004))
        XCTAssertEqual(widget.context(account.store)["surface"] as? String, "profile")
        run.setViewport(584)
        XCTAssertEqual(run.pageHeight, 584)
        run.setVisible(true)
        try await wait("answer") { run.probe("said")?.contains("yes four") == true }
        let request = try XCTUnwrap(server.requests.last { $0.type == "getBotProfileWidgetQueryAnswer" })
        XCTAssertEqual(request.int("bot_user_id"), 2004)
        XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [])

        XCTAssertEqual(profile.widgetMenu.first?.id, "viewInfo")
        XCTAssertEqual(profile.widgetMenu.last?.id, "stopBot")
        XCTAssertTrue(profile.widgetMenu.contains { $0.id == "share" })
        XCTAssertEqual(profile.privacyPolicy, "https://example.com/privacy")
        profile.showBotInfo(true)
        XCTAssertNil(profile.shownWidget)
        XCTAssertEqual(profile.widgetMenu.first?.id, "viewWidget")
        profile.showBotInfo(false)
        LocalSettings.shared.set("alkugram.disableBotWidgets", true)
        XCTAssertNil(profile.shownWidget)
        XCTAssertNil(profile.botWidget)

        info["privacy_policy_url"] = "file:///etc/passwd"
        profile.show(2004, fromChat: false)
        try await wait("info") { profile.fullInfo != nil }
        XCTAssertNil(profile.privacyPolicy)
    }

    func testLockdownModeAndHiddenChatsEndWidgets() throws {
        let before = LocalSettings.shared, file = FileManager.default.temporaryDirectory.appendingPathComponent("widget-lockdown-\(UUID().uuidString).json")
        LocalSettings.shared = LocalSettings(url: file)
        defer { LocalSettings.shared = before; Lockdown.changed(); try? FileManager.default.removeItem(at: file) }
        let widget = try XCTUnwrap(BotWidget(message("<p>hi</p>")))
        guard case let .message(chat, _) = widget.place else { return XCTFail("no message") }
        XCTAssertNotNil(widgets.run(widget))
        Lockdown.setEnabled(true)
        for rule in [Lockdown.Rule.ask, .never] {
            Lockdown.set(.miniApps, rule)
            widgets.stopBarred()
            XCTAssertNil(widgets.run(at: widget.place), "\(rule): it has ended")
            XCTAssertNil(widgets.run(widget), "\(rule): a message's widget runs by itself")
        }
        XCTAssertFalse(BotWidgets.allows(.profile(bot: 1)))
        Lockdown.set(.miniApps, .allow)
        XCTAssertNotNil(widgets.run(widget))
        XCTAssertTrue(BotWidgets.allows(.profile(bot: 1)))
        XCTAssertTrue(account.hidden.hide([chat]))
        widgets.stopBarred()
        XCTAssertNil(widgets.run(at: widget.place), "its chat was hidden")
    }
}
#endif
