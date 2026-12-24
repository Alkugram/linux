@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Bots on demo mode's stand-in for TDLib: what each button does, and that nothing which gives a bot the user's account,
/// phone, location or chats, or opens an address, happens before the click on its confirmation.
@MainActor
final class BotTests: XCTestCase {
    var demo: DemoServer!
    var account: Account!
    var modals: ModalHost!
    var pickers: PeerPicker!
    var pane: ChatPaneLibrary!
    var bots: BotActions!
    var done: [String] = []

    override func setUp() async throws {
        demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("bots-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        DemoSearch.install(demo, account: account)
        DemoBots.install(demo, account: account)
        DemoBots.fill(account)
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
        pane = ChatPaneLibrary(account: account, avatars: avatars, strings: strings)
        pickers = PeerPicker(account: account, avatars: avatars, pane: pane, strings: strings, modals: modals)
        bots = BotActions(account: account, strings: strings, modals: modals, pickers: pickers)
        done = []
        bots.openLink = { [weak self] in self?.done.append("link \($0)") }
        bots.openOutside = { [weak self] in self?.done.append("outside \($0)") }
        bots.openProfile = { [weak self] in self?.done.append("profile \($0)") }
        bots.copy = { [weak self] in self?.done.append("copy \($0)") }
        bots.setField = { [weak self] in self?.done.append("field \($0)") }
        bots.openChat = { [weak self] in self?.done.append("chat \($0) \($1)") }
        bots.openWebApp = { [weak self] in self?.done.append("app \($0.url)") }
    }

    override func tearDown() async throws {
        for request in demo.server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [], request.type) }
    }

    var asked: [String] { demo.server.requests.map(\.type) }

    func settle(_ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// Lets everything that could still be sent go out.
    func pause() async { try? await Task.sleep(nanoseconds: 150_000_000) }

    /// Presses a button of the demo message without waiting for it to finish.
    func press(_ row: Int, _ column: Int) {
        Task { @MainActor in await bots.press("markup:\(DemoBots.buttonsMessage):\(row):\(column)", chat: DemoBots.bot) }
    }

    func alert() async -> Modal? {
        await settle { modals.isOpen }
        return modals.top
    }

    // MARK: Reading the markup

    func testReadsEveryButton() throws {
        let message = try XCTUnwrap(account.history.messages(DemoBots.bot).first { $0.id == DemoBots.buttonsMessage })
        let markup = try XCTUnwrap(message.inlineMarkup)
        XCTAssertEqual(markup.kind, .inline)
        XCTAssertEqual(markup.rows.map(\.count), DemoBots.rows.map(\.count))
        XCTAssertEqual(markup.button(1, 0)?.action, .url("https://weather.example.org/today"))
        XCTAssertEqual(markup.button(2, 0)?.action, .login(url: "https://weather.example.org/login", id: 7))
        XCTAssertEqual(markup.button(3, 1)?.action, .switchInline(query: "Moscow", .chosen(users: true, bots: false, groups: true, channels: false)))
        XCTAssertEqual(markup.button(5, 1)?.style, .danger)
        XCTAssertNil(markup.button(9, 0))
        // The JSON a message is kept in goes through Codable, and messages from before still decode.
        let kept = try JSONDecoder().decode(HistoryMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(kept, message)
    }

    func testAnEditReplacesTheButtons() {
        func edit(_ markup: Any) { account.history.apply(TDObject("updateMessageEdited", ["chat_id": DemoBots.bot, "message_id": DemoBots.buttonsMessage, "edit_date": 5, "reply_markup": markup])) }
        func now() -> ReplyMarkup? { account.history.messages(DemoBots.bot).first { $0.id == DemoBots.buttonsMessage }?.inlineMarkup }
        edit(["@type": "replyMarkupInlineKeyboard", "rows": [[DemoBots.button("One", "Disabled")]]])
        XCTAssertEqual(now()?.rows.first?.first?.action, .disabled)
        edit(NSNull())
        XCTAssertNil(now())
    }

    func testButtonsFillTheBubble() {
        let frames = HistoryMarkup.frames([3, 1], width: 100, x: 10, y: 2, scale: 1)
        XCTAssertEqual(frames[0].map(\.width), [32, 32, 32])
        XCTAssertEqual(frames[0].last?.maxX, 110)
        XCTAssertEqual(frames[1], [CGRect(x: 10, y: 38, width: 100, height: 34)])
        XCTAssertEqual(HistoryMarkup.height(2), 70)
    }

    // MARK: Callbacks

    func testCallbackAnswers() async {
        press(0, 1)
        let alert = await alert()
        XCTAssertEqual(alert?.view.runtime.value(of: "text")?.asString, "Strong wind tonight. Take care outside.")
        let request = demo.server.requests("getCallbackQueryAnswer").first
        XCTAssertEqual(request?.object("payload")?.string("data"), DemoBots.data("alert"))
        XCTAssertEqual(request?.int("message_id"), DemoBots.buttonsMessage)
        alert?.finish(nil)
        XCTAssertEqual(done, [])
    }

    func testCallbackAddressWaitsForAClick() async {
        press(0, 2)
        let alert = await alert()
        await pause()
        XCTAssertEqual(done, [])
        alert?.press()
        await settle { !done.isEmpty }
        XCTAssertEqual(done, ["outside https://weather.example.org/map"])
    }

    func testACallbackIsAskedOnce() async {
        // Two presses before the answer: the bot hears one.
        press(5, 2)
        press(5, 2)
        await settle { !demo.server.requests("getCallbackQueryAnswer").isEmpty }
        await pause()
        XCTAssertEqual(demo.server.requests("getCallbackQueryAnswer").count, 1)
    }

    func testPasswordCallback() async {
        let data = DemoBots.data("transfer")
        account.history.insert([DemoBots.message(800_100, "Hand over?", markup: ["@type": "replyMarkupInlineKeyboard", "rows": [[DemoBots.button("Yes", "CallbackWithPassword", ["data": data])]]])])
        demo.server.on("canTransferOwnership", TDObject("canTransferOwnershipResultOk"))
        demo.server.on("getCallbackQueryAnswer") { request in
            request.object("payload")?.string("password") == "right" ? TDObject("callbackQueryAnswer", ["text": "", "show_alert": false, "url": ""]) : TDObject("error", ["code": 400, "message": "PASSWORD_HASH_INVALID"])
        }
        Task { @MainActor in await bots.press("markup:800100:0:0", chat: DemoBots.bot) }
        let form = await alert()
        await pause()
        XCTAssertEqual(demo.server.requests("getCallbackQueryAnswer").count, 0)
        form?.finish(nil)
        await pause()
        XCTAssertEqual(demo.server.requests("getCallbackQueryAnswer").count, 0)
    }

    // MARK: Addresses and signing in

    func testAddressesAreConfirmed() async {
        press(1, 0)
        let first = await alert()
        XCTAssertTrue(first?.view.runtime.value(of: "text")?.asString?.contains("https://weather.example.org/today") == true)
        first?.finish(nil) // Escape
        await pause()
        XCTAssertEqual(done, [])
        press(1, 0)
        await alert()?.press()
        await settle { !done.isEmpty }
        press(1, 1) // Telegram's own links stay in the app
        await settle { done.count > 1 }
        XCTAssertEqual(done, ["outside https://weather.example.org/today", "link https://t.me/alkugram"])
        await bots.openAddress("file:///etc/passwd")
        await bots.openAddress("javascript:alert(1)")
        XCTAssertEqual(done.count, 2)
    }

    func testDeceptiveAddressesAreNamed() {
        XCTAssertTrue(bots.question("https://\u{0430}pple.com/x").contains("xn--"))
        XCTAssertFalse(bots.question("https://apple.com/x").contains("xn--"))
        XCTAssertEqual(BotActions.host("https://user@a.example.com/b@c"), "a.example.com")
    }

    func testLoginWaitsForAClick() async throws {
        press(2, 0)
        let modal = await alert()
        await pause()
        XCTAssertEqual(asked.filter { $0 == "getLoginUrl" }, [])
        XCTAssertEqual(done, [])
        modal?.finish(nil)
        await pause()
        XCTAssertEqual(asked.filter { $0 == "getLoginUrl" }, [])
        XCTAssertEqual(done, [])

        press(2, 0)
        await alert()?.press()
        await settle { !done.isEmpty }
        let login = try XCTUnwrap(demo.server.requests("getLoginUrl").first)
        XCTAssertEqual(login.int("button_id"), 7)
        XCTAssertFalse(login.bool("allow_write_access")) // messages from the bot are off until ticked
        XCTAssertEqual(done, ["outside https://weather.example.org/login?hash=demo"])
    }

    func testLoginWithoutTheAccount() async {
        press(2, 0)
        let modal = await alert()
        modal?.view.handle("toggle", [.num(0)])
        modal?.press()
        await settle { !done.isEmpty }
        XCTAssertEqual(asked.filter { $0 == "getLoginUrl" }, [])
        XCTAssertEqual(done, ["outside https://weather.example.org/login"])
    }

    func testLoginNeverSkipsItsConfirmation() async {
        demo.server.on("getLoginUrlInfo", TDObject("loginUrlInfoOpen", ["url": "https://weather.example.org/in?hash=1", "skip_confirmation": true]))
        press(2, 0)
        let modal = await alert()
        await pause()
        XCTAssertEqual(done, [])
        modal?.press()
        await settle { !done.isEmpty }
        XCTAssertEqual(done, ["outside https://weather.example.org/in?hash=1"])
    }

    // MARK: The rest

    func testLocalButtons() async {
        press(3, 0)
        await settle { done.count == 1 }
        press(4, 0)
        await settle { done.count == 2 }
        demo.server.on("createPrivateChat", TDObject("chat", ["id": 2001]))
        press(4, 1)
        await settle { done.count == 3 }
        press(6, 1)
        await settle { done.count == 4 }
        XCTAssertEqual(done, ["field @weatherbot Moscow", "copy 55.7558, 37.6173", "profile 2001", "app https://weather.example.org/app"])
        XCTAssertFalse(modals.isOpen)
    }

    func testSwitchInlineAsksForAChat() async {
        press(3, 1)
        let picker = await alert()
        XCTAssertEqual(picker?.document, "app.peer_picker")
        XCTAssertEqual(pickers.session?.request.kinds, [.users, .me, .groups])
        picker?.finish(.list([.string("2002")]))
        await settle { !done.isEmpty }
        XCTAssertEqual(done, ["chat 2002 @weatherbot Moscow"])
        XCTAssertEqual(asked.filter { $0.hasPrefix("send") }, [])
    }

    func testPayingShowsANotice() async {
        press(6, 0)
        let notice = await alert()
        notice?.press()
        await pause()
        XCTAssertEqual(asked.filter { $0.contains("ayment") || $0.contains("nvoice") }, [])
        XCTAssertEqual(done, [])
    }

    func testNothingIsPressedInShotsOfARealAccount() async {
        bots.active = false
        press(0, 0)
        press(2, 0)
        await pause()
        XCTAssertEqual(asked, [])
    }

    // MARK: The keyboard

    /// Opens the bot's chat with a keyboard under the composer, wired as Bots+Host does.
    func openKeyboard(_ rows: [[[String: Any]]] = DemoBots.keys, oneTime: Bool = false, persistent: Bool = false, force: Bool = false) -> BotKeyboard {
        pane.show(DemoBots.bot)
        bots.sendContent = { [pane] content, reply in pane!.send([[content]]) { if let reply { $0.reply = reply } } }
        account.store.apply(DemoBots.keyboard(rows, oneTime: oneTime, persistent: persistent, placeholder: "City", force: force))
        let keyboard = BotKeyboard(account: account, pane: pane)
        keyboard.update()
        return keyboard
    }

    func pressKey(_ row: Int, _ column: Int) -> Task<Bool, Never> {
        let button = account.store.chats[DemoBots.bot]!.replyKeyboard!.markup.button(row, column)!
        return Task { @MainActor in await bots.pressKey(button, message: DemoBots.keyboardMessage, chat: DemoBots.bot) }
    }

    /// Everything that would tell the bot something.
    var told: [String] { asked.filter { $0.hasPrefix("send") || $0.hasPrefix("share") } }

    func testKeyboardShowsAndHides() {
        let keyboard = openKeyboard()
        XCTAssertTrue(keyboard.isShown)
        XCTAssertTrue(keyboard.canToggle)
        XCTAssertEqual(keyboard.glassHeight, BotKeyboard.maxHeight, "six rows scroll")
        XCTAssertEqual(pane.keyboardHeight, BotKeyboard.maxHeight + 12)
        XCTAssertEqual(pane.botPlaceholder, "City")
        keyboard.toggle()
        XCTAssertFalse(keyboard.isShown)
        XCTAssertEqual(pane.keyboardHeight, 0)
        // A new keyboard shows again; one that is taken away leaves nothing.
        account.store.apply(DemoBots.keyboard([[DemoBots.key("One")]], id: 800_009))
        keyboard.update()
        XCTAssertEqual(keyboard.glassHeight, 40)
        account.store.apply(DemoBots.keyboard(nil))
        keyboard.update()
        XCTAssertEqual(pane.keyboardHeight, 0)
        XCTAssertEqual(pane.botPlaceholder, "")
    }

    func testPersistentKeyboardCannotBeHidden() {
        let keyboard = openKeyboard(persistent: true)
        XCTAssertTrue(keyboard.isShown)
        XCTAssertFalse(keyboard.canToggle)
    }

    func testForcedReplyIsSetOnceAndUsedUp() async {
        let keyboard = openKeyboard([], force: true)
        XCTAssertEqual(pane.replyTo, DemoBots.keyboardMessage)
        XCTAssertFalse(keyboard.isShown)
        pane.setReply(nil)
        keyboard.update()
        XCTAssertNil(pane.replyTo, "a cancelled reply does not come back")
        var options = SendOptions()
        keyboard.sent(options, chat: DemoBots.bot)
        await pause()
        XCTAssertEqual(demo.server.requests("deleteChatReplyMarkup").count, 0)
        options.reply = .message(DemoBots.keyboardMessage)
        keyboard.sent(options, chat: DemoBots.bot)
        await settle { !demo.server.requests("deleteChatReplyMarkup").isEmpty }
        XCTAssertEqual(demo.server.requests("deleteChatReplyMarkup").count, 1)
    }

    func testTextKeySendsItsText() async {
        _ = openKeyboard()
        let used = await pressKey(0, 1).value
        XCTAssertTrue(used)
        await settle { !told.isEmpty }
        XCTAssertEqual(demo.server.requests("sendMessage").first?.object("input_message_content")?.object("text")?.string("text"), "Tomorrow")
    }

    func testPhoneIsSharedOnlyAfterTheClick() async {
        _ = openKeyboard()
        account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": account.store.myId ?? 0, "first_name": "Me", "last_name": "", "phone_number": "10000000000", "type": ["@type": "userTypeRegular"]] as [String: Any]]))
        var press = pressKey(1, 0)
        var dialog = await alert()
        XCTAssertTrue(dialog?.view.runtime.value(of: "text")?.asString?.contains("Weather Bot") == true, "it names the bot")
        await pause()
        XCTAssertEqual(told, [])
        dialog?.finish(.null)
        var used = await press.value
        XCTAssertFalse(used)
        XCTAssertEqual(told, [])
        press = pressKey(1, 0)
        dialog = await alert()
        dialog?.press()
        used = await press.value
        XCTAssertTrue(used)
        await settle { !told.isEmpty }
        XCTAssertEqual(demo.server.requests("sendMessage").first?.object("input_message_content")?.object("contact")?.string("phone_number"), "10000000000")
    }

    func testLocationIsSharedOnlyAfterTheClick() async {
        _ = openKeyboard()
        bots.openPlace = { $0(PickedPlace(latitude: 55.75, longitude: 37.61)) }
        var press = pressKey(1, 1)
        var dialog = await alert()
        XCTAssertTrue(dialog?.view.runtime.value(of: "text")?.asString?.contains("Weather Bot") == true)
        await pause()
        XCTAssertEqual(told, [])
        dialog?.finish(.null)
        var used = await press.value
        XCTAssertFalse(used)
        XCTAssertEqual(told, [])
        press = pressKey(1, 1)
        dialog = await alert()
        dialog?.press()
        used = await press.value
        XCTAssertTrue(used)
        await settle { !told.isEmpty }
        XCTAssertEqual(demo.server.requests("sendMessage").first?.object("input_message_content")?.object("location")?.fields["latitude"] as? Double, 55.75)
        // Closing the picker shares nothing.
        bots.openPlace = { $0(nil) }
        used = await pressKey(1, 1).value
        XCTAssertFalse(used)
        XCTAssertEqual(told.count, 1)
    }

    func testPollKeyOpensTheEditor() async {
        _ = openKeyboard()
        var opened: [Bool?] = []
        bots.openPoll = { opened.append($0) }
        _ = await pressKey(2, 0).value
        XCTAssertEqual(opened, [nil])
        XCTAssertEqual(told, [])
    }

    func testPeopleAreSharedOnlyAfterTheClick() async {
        _ = openKeyboard()
        let press = pressKey(3, 0)
        let picker = await alert()
        XCTAssertEqual(pickers.session?.request.kinds, [.users])
        XCTAssertEqual(pickers.session?.request.limit, 3)
        XCTAssertEqual(pickers.session?.request.allows?(DemoBots.bot), true, "kinds leave the bots out, not this")
        picker?.finish(.list([.string("2001"), .string("2002")]))
        await settle { modals.isOpen && modals.top !== picker }
        await pause()
        XCTAssertEqual(told, [])
        modals.top?.press()
        let used = await press.value
        XCTAssertTrue(used)
        let request = demo.server.requests("shareUsersWithBot").first
        XCTAssertEqual(request?.fields["shared_user_ids"] as? [Int64], [2001, 2002])
        XCTAssertEqual(request?.object("source")?.int("message_id"), DemoBots.keyboardMessage)
    }

    func testAGroupIsSharedOnlyAfterTheClickThatSaysTheBotJoins() async {
        _ = openKeyboard()
        let group = account.store.chats.values.first { $0.raw.object("type")?.int("supergroup_id") == 1 }!
        account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 1, "is_channel": false, "status": ["@type": "chatMemberStatusCreator"]] as [String: Any]]))
        let press = pressKey(3, 1)
        let picker = await alert()
        XCTAssertEqual(pickers.session?.request.allows?(group.id), true)
        picker?.finish(.list([.string(String(group.id))]))
        await settle { modals.isOpen && modals.top !== picker }
        await pause()
        XCTAssertEqual(told, [])
        XCTAssertTrue(modals.top?.view.runtime.value(of: "text")?.asString?.contains(Strings.shared("AlkuGram.Bot.ShareChat.Member")) == true)
        modals.top?.press()
        let used = await press.value
        XCTAssertTrue(used)
        XCTAssertEqual(demo.server.requests("shareChatWithBot").first?.int("shared_chat_id"), group.id)
    }

    // MARK: Making what a bot asks for

    func testABotIsMadeOnlyFromItsWindow() async {
        _ = openKeyboard()
        account.store.apply(TDObject("updateAllowedBotUsernamePremiumSuffixes", ["suffixes": ["Bot", "AI"]]))
        let press = pressKey(5, 1)
        let window = await alert()
        XCTAssertEqual(window?.document, "compose.createbot")
        await settle { demo.server.requests("checkBotUsername").count > 0 }
        XCTAssertEqual(demo.server.requests("checkBotUsername").first?.string("username"), "rain_alertsbot")
        await pause()
        XCTAssertEqual(demo.server.requests("createBot").count, 0)
        XCTAssertEqual(told, [])
        window?.press()
        let used = await press.value
        XCTAssertTrue(used)
        let made = demo.server.requests("createBot").first
        XCTAssertEqual(made?.int("manager_bot_user_id"), DemoBots.bot)
        XCTAssertEqual(made?.string("name"), "Rain Alerts")
        XCTAssertEqual(demo.server.requests("shareUsersWithBot").first?.fields["shared_user_ids"] as? [Int64], [2090])
    }

    func testBotUsernames() {
        func name(_ text: String) -> BotUsername { BotUsername(text, premium: ["ai"]) }
        XCTAssertEqual(name("tetris").name, "tetrisbot")
        XCTAssertEqual(name("TetrisBot").suffix, "")
        XCTAssertTrue(name("rain_ai").needsPremium)
        XCTAssertEqual(name("1rain").problem, .startsWithNumber)
        XCTAssertEqual(name("a").problem, .tooShort)
        XCTAssertEqual(name("bot").name, "botbot")
        XCTAssertEqual(name(String(repeating: "a", count: 31)).problem, .tooLong)
        XCTAssertEqual(name("дождь").problem, .invalid)
        XCTAssertNil(name("rain").problem)
    }

    func testAGroupIsMadeForARequest() async {
        let compose = DemoCompose(account: account, server: demo.server)
        defer { withExtendedLifetime(compose) {} }
        _ = openKeyboard()
        let press = pressKey(3, 1)
        let picker = await alert()
        XCTAssertEqual(pickers.session?.request.actions.count, 1)
        pickers.session?.request.actions.first?.run()
        picker?.finish(nil)
        await settle { modals.isOpen && modals.top !== picker }
        await pause()
        XCTAssertEqual(told, [])
        let form = modals.top
        form?.view.runtime.set("t0", .string("Rain club"))
        form?.press()
        let used = await press.value
        XCTAssertTrue(used)
        XCTAssertEqual(demo.server.requests("createNewSupergroupChat").first?.string("title"), "Rain club")
        XCTAssertNotNil(demo.server.requests("shareChatWithBot").first?.int("shared_chat_id"))
    }

    func testChatsThatDoNotSuitAreLeftOut() {
        let group = account.store.chats.values.first { $0.raw.object("type")?.int("supergroup_id") == 1 }!
        func status(_ type: String, _ rights: [String: Any]? = nil) {
            var status: [String: Any] = ["@type": type]
            if let rights { status["rights"] = rights }
            account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 1, "is_channel": false, "status": status] as [String: Any]]))
        }
        var request = ReplyMarkup.ChatRequest(id: 1, channel: false, forum: nil, username: nil, created: false, botIsMember: false, userRights: [], botRights: ["can_delete_messages"])
        status("chatMemberStatusMember")
        XCTAssertFalse(BotActions.suits(group, request, pane))
        status("chatMemberStatusAdministrator", ["can_promote_members": true])
        XCTAssertTrue(BotActions.suits(group, request, pane))
        request.created = true
        XCTAssertFalse(BotActions.suits(group, request, pane))
        status("chatMemberStatusCreator")
        XCTAssertTrue(BotActions.suits(group, request, pane))
        request.forum = true
        XCTAssertFalse(BotActions.suits(group, request, pane))
        status("chatMemberStatusLeft")
        request = .init(id: 1, channel: false, forum: nil, username: nil, created: false, botIsMember: false, userRights: [], botRights: [])
        XCTAssertFalse(BotActions.suits(group, request, pane))
    }

    // MARK: Commands and the menu button

    func infos(_ chat: Int64 = DemoBots.bot) async -> BotInfos {
        let infos = BotInfos(account: account)
        infos.load(chat)
        await settle { !infos.commands(chat).isEmpty }
        return infos
    }

    func testCommandsAndMenuComeFromTheBot() async {
        let infos = await infos()
        XCTAssertEqual(infos.commands(DemoBots.bot).map(\.name), ["today", "tomorrow", "week", "city", "settings", "help"])
        XCTAssertEqual(infos.menu(DemoBots.bot), .commands)
        XCTAssertNil(infos.menu(3001))
        // Asked once; reading a bot's info is all that goes out.
        infos.load(DemoBots.bot)
        await pause()
        XCTAssertEqual(asked, ["getUserFullInfo"])
        // An update changes the button to a mini app.
        let info: [String: Any] = ["@type": "botInfo", "commands": [Any](), "menu_button": ["@type": "botMenuButton", "text": "Map", "url": "https://a.example"]]
        infos.apply(TDObject("updateUserFullInfo", ["user_id": DemoBots.bot, "user_full_info": ["@type": "userFullInfo", "bot_info": info] as [String: Any]]))
        XCTAssertEqual(infos.menu(DemoBots.bot), .webApp(title: "Map", url: "https://a.example"))
    }

    func testCommandQuery() {
        XCTAssertEqual(BotInfos.query("/"), "")
        XCTAssertEqual(BotInfos.query("/To"), "to")
        XCTAssertNil(BotInfos.query("/to day"))
        XCTAssertNil(BotInfos.query("/today@weatherbot"))
        XCTAssertNil(BotInfos.query("a /today"))
        XCTAssertNil(BotInfos.query(""))
    }

    func testCommandsNameTheBotInGroups() async {
        let infos = await infos()
        let command = infos.commands(DemoBots.bot)[0]
        XCTAssertEqual(infos.text(command, in: DemoBots.bot), "/today")
        XCTAssertEqual(infos.text(command, in: 3001), "/today@weatherbot")
    }

    func testSuggestionKeys() {
        let context = InputContext()
        var text = "/t"
        context.inputText = { text }
        XCTAssertFalse(context.key(125, plain: true), "nothing shown: the field keeps its keys")
        context.show([InputContext.Row("a", kind: "command", height: 40) { _ in }], kind: "commands")
        XCTAssertFalse(context.key(125, plain: false))
        XCTAssertTrue(context.key(53, plain: true))
        XCTAssertFalse(context.isShown)
        XCTAssertTrue(context.isEscaped(text))
        text = "/to"
        XCTAssertFalse(context.isEscaped(text))
    }

    // MARK: Start and the description

    func testStartIsSentOnlyByItsClick() async {
        pane.show(DemoBots.bot)
        XCTAssertFalse(pane.isEmptyBotChat)
        XCTAssertEqual(pane.composerMode(), .send)
        // A link's parameter brings Start back, and it waits for the click.
        pane.prepareStart(DemoBots.bot, parameter: "hello")
        XCTAssertEqual(pane.composerMode(), .start)
        await pause()
        XCTAssertTrue(demo.server.requests("sendBotStartMessage").isEmpty)
        pane.composerAction()
        await settle { !demo.server.requests("sendBotStartMessage").isEmpty }
        XCTAssertEqual(demo.server.requests("sendBotStartMessage").first?.string("parameter"), "hello")
        XCTAssertEqual(pane.composerMode(), .send)
        // Another chat forgets it.
        pane.prepareStart(DemoBots.bot, parameter: "later")
        pane.show(3001)
        pane.show(DemoBots.bot)
        XCTAssertEqual(pane.composerMode(), .send)
    }

    func testEmptyChatShowsStartAndTheDescription() async {
        DemoBots.empty(account)
        pane.show(DemoBots.bot)
        XCTAssertTrue(pane.isEmptyBotChat)
        XCTAssertEqual(pane.composerMode(), .start)
        let infos = await infos()
        XCTAssertEqual(infos.info(DemoBots.bot).map { BotDescriptionText.text($0, user: nil, strings: .shared) }, DemoBots.description)
        let scam = TDObject("user", ["verification_status": ["@type": "verificationStatus", "is_scam": true] as [String: Any]])
        XCTAssertNotEqual(infos.info(DemoBots.bot).map { BotDescriptionText.text($0, user: scam, strings: .shared) }, DemoBots.description)
    }

    func testDescriptionLinksShowWhereTheyLead() {
        func entity(_ from: Int, _ length: Int, _ type: String) -> TDObject {
            TDObject("textEntity", ["offset": from, "length": length, "type": ["@type": type, "url": "https://evil.example"]])
        }
        let spans = BotDescriptionText.spans("see a.example @bob b", [entity(4, 9, "textEntityTypeUrl"), entity(14, 4, "textEntityTypeMention"), entity(19, 1, "textEntityTypeTextUrl")])
        func field(_ value: Value, _ name: String) -> String? { if case let .record(record) = value { record[name]?.asString } else { nil } }
        XCTAssertEqual(spans.map { field($0, "text") }, ["see ", "a.example", " ", "@bob", " b"])
        XCTAssertEqual(spans.compactMap { field($0, "link") }, ["https://a.example", "https://t.me/bob"])
    }

    // MARK: Inline mode

    func testInlineQueryIsAnAtNameAndASpace() {
        XCTAssertEqual(InlineBots.parse("@WeatherBot  mos cow "), InlineBots.Query(username: "weatherbot", text: "mos cow"))
        XCTAssertEqual(InlineBots.parse("@gif ")?.text, "")
        for text in ["@weatherbot", "hi @weatherbot mos", "@ab x", "@бот x", "@a-bcd x", ""] { XCTAssertNil(InlineBots.parse(text), text) }
    }

    func inline(_ text: String, chat: Int64 = 3001) async -> InlineBots {
        let inline = InlineBots(account: account)
        inline.delay = 0.05
        inline.update(text, chat: chat)
        await settle { inline.results != nil }
        return inline
    }

    /// What the bot asks for stands after "@bot " until something is typed.
    func testInlineBotSaysWhatItNeeds() {
        let inline = InlineBots(account: account)
        XCTAssertEqual(inline.placeholder("@weatherbot "), "City")
        for text in ["@weatherbot", "@weatherbot m", "@weatherbot  ", "@nobody_here "] { XCTAssertNil(inline.placeholder(text), text) }
    }

    func testInlineResultsPageAndSend() async {
        let inline = await inline("@weatherbot mos")
        XCTAssertEqual(inline.results?.items.count, 10)
        XCTAssertEqual(inline.results?.button?.string("text"), "Choose a city")
        // The place of the user is never sent.
        XCTAssertNil(demo.server.requests("getInlineQueryResults").first?.fields["user_location"])
        inline.more()
        inline.more()
        await settle { inline.results?.items.count == 20 }
        XCTAssertEqual(demo.server.requests("getInlineQueryResults").map { $0.string("offset") }, ["", "1"])
        inline.more()
        await settle { inline.results?.items.count == 30 }
        // The third page is the last.
        inline.more()
        await pause()
        XCTAssertEqual(demo.server.requests("getInlineQueryResults").count, 3)

        pane.show(3001)
        pane.setReply(nil)
        XCTAssertTrue(pane.sendInline(inline.results?.id ?? 0, "a2-1"))
        await settle { !demo.server.requests("sendInlineQueryResultMessage").isEmpty }
        let request = demo.server.requests("sendInlineQueryResultMessage").first
        XCTAssertEqual(request?.int("chat_id"), 3001)
        XCTAssertEqual(request?.string("result_id"), "a2-1")
        XCTAssertEqual(request?.bool("hide_via_bot"), false)
    }

    func testInlineAsksOnceTheTextRests() async {
        let inline = InlineBots(account: account)
        inline.delay = 0.1
        for text in ["@weatherbot m", "@weatherbot mo", "@weatherbot mos"] { inline.update(text, chat: 3001) }
        await settle { inline.results != nil }
        XCTAssertEqual(demo.server.requests("getInlineQueryResults").map { $0.string("query") }, ["mos"])
        inline.update("hello", chat: 3001)
        XCTAssertNil(inline.results)
        // Not an inline bot, a person, a shot of a real account: nothing is asked.
        inline.update("@nobody_here x", chat: 3001)
        inline.active = false
        inline.update("@weatherbot x", chat: 3001)
        await pause()
        XCTAssertEqual(demo.server.requests("getInlineQueryResults").count, 1)
    }

    func testPicturesArePackedIntoFullRows() {
        let sizes = (0..<7).map { CGSize(width: [320, 200, 240][$0 % 3], height: 200) }
        let rows = InlineResultRows.pack(sizes, width: 400)
        XCTAssertEqual(rows.flatMap(\.cells).map(\.index), Array(0..<7))
        for row in rows {
            XCTAssertLessThanOrEqual(row.height, 121)
            XCTAssertLessThanOrEqual(row.cells.last.map { $0.x + $0.width } ?? 0, 400)
        }
        for row in rows.dropLast() { XCTAssertEqual(row.cells.last.map { $0.x + $0.width }, 400) }
        XCTAssertTrue(InlineResultRows.pack([], width: 400).isEmpty)
    }

    // MARK: Mini apps

    func testALargeWindowStaysOnItsMonitor() {
        XCTAssertEqual(WebAppWindowSize.large(screen: CGSize(width: 2560, height: 1440)), CGSize(width: 1280, height: 900))
        XCTAssertEqual(WebAppWindowSize.large(screen: CGSize(width: 1280, height: 800)), CGSize(width: 1088, height: 720))
        XCTAssertEqual(WebAppWindowSize.large(screen: .zero), CGSize(width: 1280, height: 900))
    }

    @MainActor
    final class FakeWindow: WebAppWindow {
        var onMessage: ((String, String, String, String?) -> Void)?
        var onEvent: ((String) -> Void)?
        var onOutside: ((String) -> Void)?
        var size = (width: 400.0, height: 600.0)
        var loaded: [String] = [], scripts: [String] = [], asked: [String] = [], buttons: [String] = []
        var closed = false
        /// Answers the open dialog.
        var answer: ((Int?) -> Void)?
        func load(_ url: String) { loaded.append(url) }
        func run(_ script: String) { scripts.append(script) }
        func setButton(_ name: String, visible: Bool, active: Bool, busy: Bool, text: String, color: String?, textColor: String?) { buttons.append("\(name) \(visible) \(text) \(color ?? "-")") }
        func setBackground(_ color: String) {}
        func ask(_ title: String, _ text: String, _ buttons: [String]) async -> Int? {
            asked.append(title + "|" + text)
            return await withCheckedContinuation { continuation in answer = { [weak self] in self?.answer = nil; continuation.resume(returning: $0) } }
        }
        var full = false, downloads: [String] = []
        func setFullscreen(_ on: Bool) { full = on }
        func download(_ url: String) async -> String? { downloads.append(url); return nil }
        var hidden = false
        func setHidden(_ hidden: Bool) { self.hidden = hidden; if hidden { answer?(nil) } }
        func close() { closed = true }
        func page(_ event: String, _ json: String = "{}", from origin: String = "https://weather.example.org", at current: String? = "https://weather.example.org") { onMessage?(origin, event, json, current) }
    }

    /// A session lives as long as its WebApps.
    static var kept: [WebApps] = []
    var openApps: [WebApps] { get { Self.kept } set { Self.kept = newValue } }

    /// Opens the demo's app and agrees to it.
    func openApp(_ source: WebAppRequest.Source = .inlineButton, agree: Bool = true) async -> (WebApps, FakeWindow) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("webapps-\(UUID().uuidString)")
        let apps = WebApps(account: account, strings: .shared, modals: modals, bots: bots, palette: Palette.builtIn("day")!, folder: folder)
        openApps.append(apps)
        let window = FakeWindow()
        apps.makeWindow = { _, _ in window }
        apps.openOutside = { [weak self] in self?.done.append("outside \($0)") }
        apps.openTelegramLink = { [weak self] in self?.done.append("telegram \($0)") }
        let request = WebAppRequest(bot: DemoBots.bot, chat: DemoBots.bot, url: "https://weather.example.org/app", title: "Map", source: source)
        let open = Task { @MainActor in await apps.open(request) }
        let dialog = await alert()
        await pause()
        // Before the click neither Telegram nor the bot hears of it.
        XCTAssertEqual(asked, [])
        XCTAssertEqual(window.loaded, [])
        if agree { dialog?.press() } else { dialog?.finish(.null) }
        await open.value
        return (apps, window)
    }

    func testAnAppOpensOnlyAfterTheFirstClick() async {
        var (apps, window) = await openApp(agree: false)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(window.loaded, [])
        (apps, window) = await openApp()
        XCTAssertEqual(asked, ["openWebApp"])
        XCTAssertEqual(window.loaded.count, 1)
        // Asked once for each bot.
        await apps.open(WebAppRequest(bot: DemoBots.bot, chat: DemoBots.bot, url: "", title: "", source: .menuButton))
        XCTAssertEqual(asked, ["openWebApp", "openWebApp"])
        apps.closeAll()
        await settle { demo.server.requests("closeWebApp").count == 2 }
        XCTAssertEqual(demo.server.requests("closeWebApp").first?.int("web_app_launch_id"), 42)
    }

    func testAGuardBotDecidesAboutAJoin() async {
        let (apps, first) = await openApp()
        var joined: [Int64] = []
        apps.onJoined = { joined.append($0) }
        let window = FakeWindow()
        apps.makeWindow = { _, _ in window }
        await apps.openGuard(bot: DemoBots.bot, query: 77)
        XCTAssertEqual(demo.server.requests("getGuardBotWebAppUrl").first?.int("query_id"), 77)
        XCTAssertEqual(window.loaded.count, 1)
        func decided(_ query: Int64, _ result: String, chat: Int64 = 3003) -> TDObject {
            TDObject("updateChatJoinResult", ["query_id": String(query), "chat_id": chat, "result": ["@type": "chatJoinRequestResult" + result] as [String: Any]])
        }
        apps.handle(decided(78, "Approved"))
        XCTAssertFalse(window.closed, "another join")
        apps.handle(decided(77, "Approved"))
        apps.handle(decided(77, "Approved"))
        XCTAssertTrue(window.closed)
        XCTAssertFalse(first.closed)
        XCTAssertEqual(joined, [3003], "once")
        await apps.openGuard(bot: DemoBots.bot, query: 79)
        apps.handle(decided(79, "Declined", chat: 0))
        await settle { modals.isOpen }
        XCTAssertTrue(modals.isOpen, "says that it failed")
        XCTAssertEqual(joined, [3003])
    }

    func testAppPhoneNeedsTheClick() async {
        let (_, window) = await openApp()
        window.page("web_app_request_phone")
        await settle { window.answer != nil }
        await pause()
        XCTAssertEqual(demo.server.requests("sendMessage").count, 0)
        window.answer?(nil)
        await settle { !window.scripts.isEmpty }
        XCTAssertTrue(window.scripts.last?.contains("cancelled") == true)
        XCTAssertEqual(demo.server.requests("sendMessage").count, 0)
        window.page("web_app_request_phone")
        await settle { window.answer != nil }
        // A second dialog is refused while one is open.
        window.page("web_app_request_write_access")
        await settle { window.scripts.contains { $0.contains("write_access_requested") } }
        XCTAssertTrue(demo.server.requests("allowBotToSendMessages").isEmpty)
        window.answer?(1)
        await settle { !demo.server.requests("sendMessage").isEmpty }
        XCTAssertEqual(demo.server.requests("sendMessage").first?.object("input_message_content")?.type, "inputMessageContact")
        XCTAssertEqual(demo.server.requests("sendMessage").first?.int("chat_id"), DemoBots.bot)
    }

    func testOtherSitesCannotAskForTheUser() async {
        let (_, window) = await openApp(.keyboardButton)
        for event in WebAppBridge.sensitive {
            // A page the app went on to, and one that is not in the window.
            window.page(event, #"{"req_id":"1","method":"m","data":"x","path_full":"/x"}"#, from: "https://evil.example", at: "https://evil.example")
            window.page(event, #"{"req_id":"1","method":"m","data":"x","path_full":"/x"}"#, from: "https://weather.example.org", at: "https://evil.example")
        }
        await pause()
        XCTAssertEqual(asked, ["getWebAppUrl"])
        XCTAssertEqual(window.asked, [])
        XCTAssertEqual(done, [])
        XCTAssertFalse(window.closed)
        // Answers go only to the site that asked.
        XCTAssertTrue(window.scripts.allSatisfy { $0.hasPrefix(#"if (window.location.origin === "https:\/\/evil.example""#) }, window.scripts.first ?? "")
    }

    func testUnlistedEventsAreRefused() async {
        let (_, window) = await openApp()
        for event in ["web_app_biometry_get_info", "web_app_biometry_request_auth", "web_app_start_gyroscope", "web_app_start_accelerometer", "share_score", "nonsense"] {
            window.page(event, #"{"req_id":"7","slug":"s"}"#)
        }
        await pause()
        XCTAssertEqual(asked, ["openWebApp"])
        XCTAssertEqual(window.asked, [])
        XCTAssertEqual(window.scripts.count, 4)
        XCTAssertTrue(window.scripts[0].contains(#""available":false"#))
    }

    /// Every request that gives something away waits for the dialog, and a refusal gives nothing.
    func testRequestsWaitForTheirDialog() async {
        bots.openPlace = { [weak self] _ in self?.done.append("place") }
        demo.server.on("checkWebAppFileDownload", TDObject("ok", [:]))
        demo.server.on("getCustomEmojiStickers", TDObject("stickers", ["stickers": [["@type": "sticker", "id": "5", "emoji": "⭐️"] as [String: Any]]]))
        demo.server.on("getPreparedInlineMessage", TDObject("preparedInlineMessage", ["inline_query_id": "9", "result": ["@type": "inlineQueryResultArticle", "id": "a", "title": "Forecast", "description": "", "url": ""] as [String: Any],
                                                                                      "chat_types": ["@type": "targetChatTypes", "allow_user_chats": true, "allow_bot_chats": false, "allow_group_chats": true, "allow_channel_chats": false] as [String: Any]]))
        let (apps, window) = await openApp()
        apps.readClipboard = { [weak self] in self?.done.append("clipboard"); $0("secret") }
        apps.composeStory = { [weak self] path, _ in self?.done.append("story") }
        let data = #"{"req_id":"1","url":"https://files.example/a.pdf","media_url":"https://files.example/a.jpg","file_name":"a.pdf","slug":"s","id":"m","custom_emoji_id":"5"}"#
        for event in ["web_app_request_location", "web_app_read_text_from_clipboard", "web_app_request_file_download", "web_app_request_fullscreen", "web_app_share_to_story", "web_app_set_emoji_status",
                      "web_app_request_emoji_status_access", "web_app_send_prepared_message"] {
            let before = window.asked.count
            window.page(event, data)
            await settle { window.answer != nil }
            XCTAssertEqual(window.asked.count, before + 1, event)
            // A page cannot put a second one on top.
            window.page("web_app_request_location", data)
            await pause()
            XCTAssertEqual(window.asked.count, before + 1, event)
            window.answer?(nil)
            await pause()
        }
        XCTAssertEqual(done, [])
        XCTAssertEqual(window.downloads, [])
        XCTAssertFalse(window.full)
        let sent: Set<String> = ["setEmojiStatus", "toggleBotCanManageEmojiStatus", "sendInlineQueryResultMessage", "sendMessage", "openInvoice", "sendPaymentForm"]
        XCTAssertTrue(sent.isDisjoint(with: asked))
        XCTAssertFalse(window.scripts.contains { $0.contains("secret") })
    }

    /// openInvoice: one at a time, in the main window; the page learns its end in the platform's words, once.
    func testAnInvoiceOfAMiniApp() async {
        let (apps, window) = await openApp()
        var opened: [String] = [], ends: [(Invoices.Status) -> Void] = [], shown = 0
        apps.showMain = { shown += 1 }
        func closed() -> [String] { window.scripts.filter { $0.contains("invoice_closed") } }
        // Nothing to pay with: cancelled at once.
        window.page("web_app_open_invoice", #"{"slug":"a"}"#)
        XCTAssertEqual(closed().count, 1)
        XCTAssertTrue(closed()[0].contains("cancelled"))
        apps.openInvoice = { opened.append($0); ends.append($1) }
        for (index, status) in [Invoices.Status.paid, .cancelled, .failed, .pending].enumerated() {
            let before = closed().count
            window.page("web_app_open_invoice", #"{"slug":"s\#(index)"}"#)
            XCTAssertEqual(closed().count, before, "it waits for the end")
            // Another one meanwhile is refused and changes nothing.
            window.page("web_app_open_invoice", #"{"slug":"other"}"#)
            XCTAssertEqual(opened.count, index + 1)
            XCTAssertTrue(closed().last?.contains("other") == true)
            ends[index](status)
            XCTAssertEqual(closed().count, before + 2)
            XCTAssertTrue(closed().last?.contains("s\(index)") == true && closed().last?.contains(status.rawValue) == true)
        }
        XCTAssertEqual(opened, ["s0", "s1", "s2", "s3"])
        XCTAssertEqual(shown, 4)
        // The app was closed before the payment ended.
        window.page("web_app_open_invoice", #"{"slug":"last"}"#)
        let count = window.scripts.count
        apps.closeAll()
        ends.last?(.paid)
        XCTAssertEqual(window.scripts.count, count)
        window.page("web_app_open_invoice", #"{"slug":""}"#)
        XCTAssertEqual(opened.count, 5)
    }

    func testRequestsAnswerAfterTheClick() async throws {
        demo.server.on("checkWebAppFileDownload", TDObject("ok", [:]))
        demo.server.on("getPreparedKeyboardButton", TDObject("keyboardButton", ["text": "Pick", "type": ["@type": "keyboardButtonTypeRequestUsers", "id": 4, "max_quantity": 1] as [String: Any]]))
        let (apps, window) = await openApp()
        bots.openPlace = { $0(PickedPlace(latitude: 55.75, longitude: 37.5)) }
        apps.readClipboard = { $0("copied") }
        func press(_ event: String, _ data: String) async {
            window.page(event, data)
            await settle { window.answer != nil }
            window.answer?(1)
        }
        func answered(_ text: String) async { await settle { window.scripts.contains { $0.contains(text) } }; XCTAssertTrue(window.scripts.contains { $0.contains(text) }, text) }
        await press("web_app_read_text_from_clipboard", #"{"req_id":"1"}"#)
        await answered("copied")
        await press("web_app_request_fullscreen", "{}")
        await settle { window.full }
        window.onEvent?("fullscreen")
        await answered("fullscreen_changed")
        await press("web_app_request_location", "{}")
        // The bot is named once more, with the place.
        await alert()?.press()
        await answered("55.75")
        await settle { !modals.isOpen }
        await press("web_app_request_file_download", #"{"url":"https://files.example/a.pdf","file_name":"../../a.pdf"}"#)
        await answered("downloading")
        await settle { !window.downloads.isEmpty }
        XCTAssertEqual(window.downloads, ["https://files.example/a.pdf"])
        await settle { !modals.isOpen }
        await pause()
        window.page("web_app_request_chat", #"{"req_id":"c"}"#)
        let picker = await alert()
        picker?.finish(.list([.string("2001")]))
        await settle { modals.isOpen && modals.top !== picker }
        XCTAssertTrue(demo.server.requests("shareUsersWithBot").isEmpty)
        modals.top?.press()
        await answered("requested_chat_sent")
        XCTAssertEqual(demo.server.requests("shareUsersWithBot").first?.object("source")?.string("prepared_button_id"), "c")
    }

    func testSecretsLieInTheKeyringPerBotAndAccount() async throws {
        let (apps, window) = await openApp()
        func answers(_ word: String) -> [String] { window.scripts.filter { $0.contains(word) } }
        window.page("web_app_secure_storage_save_key", #"{"req_id":"1","key":"token","value":"tulip"}"#)
        XCTAssertTrue(answers("secure_storage_failed").first?.contains("UNSUPPORTED") == true, "no keyring")
        let keyring = MemoryKeyring(), me = try XCTUnwrap(account.store.myId)
        var user = me
        apps.secrets = WebAppSecrets(keyring: keyring, folder: apps.folder) { user }
        window.scripts = []
        window.page("web_app_secure_storage_get_key", #"{"req_id":"2","key":"token"}"#)
        await settle { !answers("key_received").isEmpty }
        XCTAssertEqual(keyring.prompts, 0)
        for i in 0..<10 { window.page("web_app_secure_storage_save_key", #"{"req_id":"s\#(i)","key":"k\#(i)","value":"tulip"}"#) }
        await settle { answers("key_saved").count == 10 }
        XCTAssertEqual(Array(keyring.items.keys), ["webapp-\(me)-\(DemoBots.bot)"])
        XCTAssertFalse(String(decoding: keyring.items.values.first ?? Data(), as: UTF8.self).isEmpty)
        window.page("web_app_secure_storage_save_key", #"{"req_id":"3","key":"eleventh","value":"x"}"#)
        window.page("web_app_secure_storage_restore_key", #"{"req_id":"4","key":"k1"}"#)
        window.page("web_app_secure_storage_get_key", #"{"req_id":"5","key":"k9"}"#)
        await settle { answers("tulip").count == 1 && answers("QUOTA_EXCEEDED").count == 1 }
        XCTAssertEqual(answers("QUOTA_EXCEEDED").count, 1)
        XCTAssertEqual(answers("RESTORE_UNAVAILABLE").count, 1)
        XCTAssertEqual(answers("tulip").count, 1)
        // Another account's app of the same bot has its own.
        user = 5
        let other = try await apps.secrets?.get(DemoBots.bot, "k9")
        XCTAssertNil(other)
        user = me
        // Signing out takes them from the keyring.
        apps.secrets?.forget()
        await settle { keyring.items.isEmpty }
        XCTAssertTrue(keyring.items.isEmpty)
        // A keyring that stays locked is asked about once.
        (keyring.isLocked, keyring.unlocks) = (true, false)
        for i in 0..<3 { window.page("web_app_secure_storage_save_key", #"{"req_id":"l\#(i)","key":"a","value":"b"}"#) }
        await settle { answers("UNKNOWN_ERROR").count == 3 }
        XCTAssertEqual(answers("UNKNOWN_ERROR").count, 3)
        XCTAssertEqual(keyring.prompts, 1)
    }

    func testACodeIsScannedOnlyAfterTheClick() async {
        let (apps, window) = await openApp()
        var found: ((String) -> Void)?, end: CheckedContinuation<Void, Never>?
        apps.scanCode = { text in found = text; await withCheckedContinuation { end = $0 } }
        apps.stopScan = { end?.resume(); end = nil }
        window.scripts = []
        window.page("web_app_open_scan_qr_popup", #"{"text":"The code on the ticket"}"#)
        await settle { window.answer != nil }
        XCTAssertNil(found, "the camera waits for the click")
        XCTAssertTrue(window.asked.last?.contains("The code on the ticket") == true)
        window.answer?(1)
        await settle { end != nil }
        found?("https://t.me/ticket")
        XCTAssertTrue(window.scripts.last?.contains("qr_text_received") == true)
        window.page("web_app_close_scan_qr_popup")
        await pause()
        XCTAssertNil(end)
        XCTAssertFalse(window.scripts.contains { $0.contains("scan_qr_popup_closed") }, "the page closed it itself")
        found?("https://t.me/late")
        XCTAssertFalse(window.scripts.last?.contains("late") == true)
        window.page("web_app_open_scan_qr_popup")
        await settle { window.answer != nil }
        window.answer?(0)
        await settle { window.scripts.last?.contains("scan_qr_popup_closed") == true }
        XCTAssertTrue(window.scripts.last?.contains("scan_qr_popup_closed") == true)
    }

    func testTheScannerReadsTheCamerasPicture() async {
        let device = ScriptedCapture(), camera = CameraPhoto(devices: device)
        device.code = QRCode.encode("https://t.me/ticket")
        var read: [String] = []
        camera.open()
        let scanner = QRScanner(camera) { read.append($0) }
        await settle { !read.isEmpty }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(read, ["https://t.me/ticket"], "once")
        scanner.stop()
        camera.close()
        XCTAssertEqual(device.openCameras, 0)
    }

    func testDeviceStorageStaysWithItsBot() async {
        let (apps, window) = await openApp()
        window.page("web_app_device_storage_save_key", #"{"req_id":"1","key":"city","value":"Moscow"}"#)
        window.page("web_app_device_storage_get_key", #"{"req_id":"2","key":"city"}"#)
        window.page("web_app_device_storage_save_key", #"{"req_id":"3","key":"big","value":"\#(String(repeating: "a", count: 1 << 19))"}"#)
        XCTAssertTrue(window.scripts[0].contains("device_storage_key_saved"))
        XCTAssertTrue(window.scripts[1].contains("Moscow"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: apps.folder.path + "/\(DemoBots.bot)/storage.json"))
        window.page("web_app_device_storage_clear", #"{"req_id":"4"}"#)
        window.page("web_app_device_storage_get_key", #"{"req_id":"5","key":"city"}"#)
        XCTAssertTrue(window.scripts.last?.contains("null") == true)
    }

    func testAGamesScoreGoesOnAfterTheChoice() async {
        let (apps, _) = await openApp()
        let window = FakeWindow()
        apps.makeWindow = { _, _ in window }
        var game = WebAppRequest(bot: DemoBots.bot, chat: DemoBots.bot, url: "https://games.example.org/2048", title: "2048", source: .game)
        (game.app, game.message) = ("g2048", 77)
        await apps.open(game)
        func page(_ event: String) { window.page(event, "", from: "https://games.example.org", at: "https://games.example.org") }
        page("web_app_request_phone") // a game has no bridge
        page("share_score")
        await settle { window.answer != nil }
        XCTAssertEqual(window.asked.count, 1)
        window.answer?(1)
        let picker = await alert()
        await pause()
        XCTAssertTrue(demo.server.requests("sendMessage").isEmpty)
        picker?.finish(.list([.string("2001"), .string("3001")]))
        await settle { demo.server.requests("sendMessage").count == 2 }
        let content = demo.server.requests("sendMessage").first?.object("input_message_content")
        XCTAssertEqual(content?.bool("in_game_share"), true)
        XCTAssertEqual(content?.int("message_id"), 77)
        await settle { !modals.isOpen }
        await pause()
        page("share_game")
        await alert()?.finish(.list([.string("2001")]))
        await settle { !done.isEmpty }
        XCTAssertEqual(done, ["chat 2001 https://t.me/weatherbot?game=g2048"])
    }

    func testFileNamesFromPages() {
        XCTAssertEqual(WebAppBridge.fileName("../../.bashrc"), "bashrc")
        XCTAssertEqual(WebAppBridge.fileName("C:\\x\\report.pdf"), "report.pdf")
        XCTAssertEqual(WebAppBridge.fileName("a\u{202E}fdp.exe"), "afdp.exe")
        XCTAssertNil(WebAppBridge.fileName("/.."))
        XCTAssertEqual(WebAppBridge.fileName(String(repeating: "x", count: 300) + ".pdf"), String(repeating: "x", count: 40) + ".pdf")
    }

    func testAppAddressesNeedTheClick() async {
        let (_, window) = await openApp()
        window.page("web_app_open_link", #"{"url":"https://example.org/map"}"#)
        await settle { window.answer != nil }
        XCTAssertEqual(done, [])
        XCTAssertTrue(window.asked.last?.contains("https://example.org/map") == true)
        window.answer?(1)
        await settle { !done.isEmpty }
        XCTAssertEqual(done, ["outside https://example.org/map"])
        for url in ["file:///etc/passwd", "javascript:alert(1)"] { window.page("web_app_open_link", #"{"url":"\#(url)"}"#) }
        window.page("web_app_open_tg_link", #"{"path_full":"//evil.example"}"#)
        window.page("web_app_open_tg_link", #"{"path_full":"@evil.example"}"#)
        await pause()
        XCTAssertNil(window.answer)
        XCTAssertEqual(done.count, 1)
    }

    func testDataComesOnceFromAKeyboardApp() async {
        var (_, window) = await openApp()
        window.page("web_app_data_send", #"{"data":"x"}"#)
        await pause()
        XCTAssertEqual(asked, ["openWebApp"])
        demo.server.reset()
        (_, window) = await openApp(.keyboardButton)
        window.page("web_app_data_send", #"{"data":"x"}"#)
        window.page("web_app_data_send", #"{"data":"y"}"#)
        await settle { !demo.server.requests("sendWebAppData").isEmpty }
        await pause()
        XCTAssertEqual(demo.server.requests("sendWebAppData").map { $0.string("data") }, ["x"])
        XCTAssertTrue(window.closed)
    }

    func testAppChromeAndStorage() async {
        let (_, window) = await openApp()
        window.page("web_app_setup_main_button", ##"{"is_visible":true,"text":"Go","color":"red;} * {","text_color":"#ffffff"}"##)
        XCTAssertEqual(window.buttons, ["main true Go -"])
        window.onEvent?("main")
        XCTAssertTrue(window.scripts.last?.contains("main_button_pressed") == true)
        window.page("web_app_invoke_custom_method", #"{"req_id":"9","method":"getStorageValues","params":{"keys":["units"]}}"#)
        await settle { window.scripts.last?.contains("custom_method_invoked") == true }
        XCTAssertTrue(window.scripts.last?.contains(#""units":"c""#) == true)
        // Closing asks when the app wants it.
        window.page("web_app_setup_closing_behavior", #"{"need_confirmation":true}"#)
        window.onEvent?("close")
        await settle { window.answer != nil }
        XCTAssertFalse(window.closed)
        window.answer?(1)
        await settle { window.closed }
        XCTAssertTrue(window.closed)
    }

    func testOnlyHttpsHasAnOrigin() {
        XCTAssertEqual(WebAppBridge.origin("https://A.example:443/x?y#z"), "https://a.example")
        XCTAssertEqual(WebAppBridge.origin("https://a.example:8443/"), "https://a.example:8443")
        XCTAssertEqual(WebAppBridge.origin("https://a.example@evil.example/"), "https://evil.example")
        for url in ["http://a.example", "file:///x", "data:text/html,x", "null", ""] { XCTAssertNil(WebAppBridge.origin(url), url) }
        XCTAssertTrue(WebAppBridge.isSame("https://a.example", "https://www.a.example"))
        XCTAssertFalse(WebAppBridge.isSame("https://a.example", "https://b.a.example"))
        XCTAssertFalse(WebAppBridge.script("e", ["x": "</script>\u{2028}"], origin: "https://a").contains("\u{2028}"))
    }

    func testWithoutAnEngineNothingIsAskedOrSent() async {
        let apps = WebApps(account: account, strings: .shared, modals: modals, bots: bots, palette: Palette.builtIn("day")!, folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        apps.makeWindow = { _, _ in FakeWindow() }
        apps.checkEngine = { throw WebAppNoSandbox() }
        await apps.open(WebAppRequest(bot: DemoBots.bot, chat: DemoBots.bot, url: "", title: "", source: .menuButton))
        XCTAssertEqual(asked, [])
        XCTAssertTrue(apps.sessions.isEmpty)
    }

    func testThePasscodeHidesAppsAndEndsTheirDialogs() async {
        let (apps, window) = await openApp()
        window.page("web_app_request_phone")
        await settle { window.answer != nil }
        apps.isLocked = true
        XCTAssertTrue(window.hidden)
        XCTAssertNil(window.answer)
        window.page("web_app_open_link", #"{"url":"https://example.org"}"#)
        window.onOutside?("https://example.org")
        await apps.open(WebAppRequest(bot: DemoBots.bot, chat: DemoBots.bot, url: "", title: "", source: .menuButton))
        await pause()
        XCTAssertEqual(window.asked.count, 1)
        XCTAssertEqual(asked, ["openWebApp"])
        XCTAssertTrue(demo.server.requests("sendMessage").isEmpty)
        apps.isLocked = false
        XCTAssertFalse(window.hidden)
    }

    func testAnInlineResultGoesToTheTopicOfTheComposer() async {
        pane.show(3001)
        pane.setPlace(.topic(.forum(7)))
        XCTAssertTrue(pane.sendInline(5, "a"))
        await settle { !demo.server.requests("sendInlineQueryResultMessage").isEmpty }
        XCTAssertEqual(demo.server.requests("sendInlineQueryResultMessage").first?.object("topic_id")?.type, "messageTopicForum")
        demo.server.reset()
        pane.setPlace(.comments(chat: 3002, thread: 9))
        XCTAssertTrue(pane.sendInline(5, "a"))
        await settle { !demo.server.requests("sendInlineQueryResultMessage").isEmpty }
        XCTAssertEqual(demo.server.requests("sendInlineQueryResultMessage").first?.int("chat_id"), 3002)
    }

    func testAConfirmedPhoneDoesNotFollowTheUserElsewhere() async {
        _ = openKeyboard()
        account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": account.store.myId ?? 0, "first_name": "Me", "last_name": "", "phone_number": "10000000000", "type": ["@type": "userTypeRegular"]] as [String: Any]]))
        let press = pressKey(1, 0)
        let dialog = await alert()
        pane.setPlace(.topic(.forum(7)))
        dialog?.press()
        let sent = await press.value
        XCTAssertFalse(sent)
        await pause()
        XCTAssertTrue(demo.server.requests("sendMessage").isEmpty)
    }
}
