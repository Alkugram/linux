@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Settings' security pages: the Mac's documents over SettingsLibrary and a scripted TDLib (DemoSecurity). Each test drives the
/// page's own events and looks at the requests; `tearDown` checks every request against TDLib's schema.
@MainActor
class SecurityTestCase: XCTestCase {
    var server: FakeTDServer!
    var demo: DemoSecurity!
    var account: Account!
    var modals: ModalHost!
    var settings: SettingsLibrary!
    var libraries: LoomLibraries!
    var pushed: [(document: String, state: [String: Value])] = []
    var makeView: ((String, LoomLibraries) throws -> LoomView)!

    override func setUp() async throws {
        server = FakeTDServer()
        demo = DemoSecurity(server)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("security-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        let strings = Strings.shared, palette = try XCTUnwrap(Palette.builtIn("day"))
        let theme = AppTheme(palette: palette, scale: 1).loomTheme
        let avatars = Avatars(account: account, palette: palette, scale: 1)
        makeView = { name, libraries in
            var context = LoomUIContext(theme: theme, localize: { strings($0) })
            context.libraries = libraries
            let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: theme, environment: AppEnvironment(strings: strings),
                                frame: CGRect(x: 0, y: 0, width: 600, height: 800), native: context, trust: .app)
            view.install(libraries: libraries)
            return view
        }
        modals = ModalHost(strings: strings, compile: makeView)
        modals.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        settings = SettingsLibrary(account: account, avatars: avatars, strings: strings, settings: LocalSettings(url: folder.appendingPathComponent("settings.json")))
        settings.loadsFromServer = false
        settings.modals = modals
        let pickers = PeerPicker(account: account, avatars: avatars, pane: ChatPaneLibrary(account: account, avatars: avatars, strings: strings), strings: strings, modals: modals)
        settings.pickers = pickers
        self.pickers = pickers
        settings.onPush = { [unowned self] document, _, state in pushed.append((document, state)) }
        libraries = Screens.declarations(SettingsPages.libraries)
        settings.install(into: libraries)
        let ui = SettingsUILibrary()
        modals.connect(ui)
        ui.install(into: libraries)
    }
    var pickers: PeerPicker!

    override func tearDown() async throws {
        for request in server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [], request.type) }
    }

    func page(_ document: String, _ state: [String: Value] = [:]) throws -> LoomView {
        let view = try makeView(document, libraries)
        for (name, value) in state { view.runtime.set(name, value) }
        view.handle("appear")
        return view
    }

    func settle(_ what: String = "", _ done: () -> Bool = { false }) async {
        let tries = what.isEmpty ? 5 : 1500  // scrypt is slow on a busy computer; ends as soon as it is done
        for _ in 0..<tries where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        if !what.isEmpty, !done() { XCTFail("never: \(what)") }
    }

    /// Presses a button of the open alert.
    func answer(_ button: String) async {
        await settle("an alert") { modals.top?.document == "alkugram.modal.alert" }
        modals.top?.view.handle("pick", [.string(button)])
        await settle()
    }

    func text(_ view: LoomView) -> String {
        func visit(_ element: Element) -> String { element.style.text + "\n" + element.children.map(visit).joined() }
        return visit(view.runtime.root)
    }
}

final class SessionsPageTests: SecurityTestCase {
    func testEndingSessionsAsksFirst() async throws {
        let view = try page("settings.sessions")
        await settle("the list") { text(view).contains("Pixel 9") }
        view.handle("open", [.string("terminateOthers")])
        await answer("cancel")
        XCTAssertTrue(server.requests("terminateAllOtherSessions").isEmpty, "cancelled")
        view.handle("open", [.string("terminateOthers")])
        await answer("ok")
        await settle("they end") { demo.sessions.count == 1 }
        await settle("the list again") { !text(view).contains("Pixel 9") }
    }

    func testOneSession() async throws {
        let view = try page("settings.sessions")
        await settle("the list") { text(view).contains("Pixel 9") }
        view.handle("preview", [.string("4")])
        let session = try XCTUnwrap(modals.top?.view)
        session.handle("toggle", [.string("calls")])
        await settle("calls are on") { demo.sessions.first { $0["id"] as? String == "4" }?["can_accept_calls"] as? Bool == true }
        session.handle("primary")
        await answer("cancel")
        XCTAssertTrue(server.requests("terminateSession").isEmpty, "cancelled")
        session.handle("primary")
        await answer("ok")
        XCTAssertEqual(server.requests("terminateSession").map { $0.int("session_id") }, [4])
        await settle("its window closes") { !modals.isOpen }
        XCTAssertFalse(text(view).contains("Pixel 9"))
    }

    func testAFreshSessionMayNotEndOthers() async throws {
        server.fail("terminateSession", "FRESH_RESET_AUTHORISATION_FORBIDDEN", code: 406)
        let view = try page("settings.sessions")
        await settle("the list") { text(view).contains("Pixel 9") }
        view.handle("preview", [.string("4")])
        modals.top?.view.handle("primary")
        await answer("ok")
        XCTAssertEqual(modals.top?.document, "alkugram.modal.alert", "says why")
        XCTAssertEqual(demo.sessions.count, 5)
    }

    func testLifetimeAndName() async throws {
        let view = try page("settings.sessions")
        await settle("the list") { text(view).contains("Pixel 9") }
        view.handle("ttlPicked", [.int(30)])
        await settle("the lifetime") { demo.sessionTtl == 30 }
        settings.renameDevice()
        let rename = try XCTUnwrap(modals.top?.view)
        rename.runtime.set("name", .string("Desk"))
        rename.handle("primary")
        await settle("the name") { text(view).contains("Desk") }
        XCTAssertEqual(settings.settings.string(AccountConfig.deviceNameKey), "Desk")
    }

    func testLinkingADevice() async throws {
        settings.linkDevice("https://t.me/durov")
        XCTAssertFalse(modals.isOpen, "not a sign-in link")
        settings.linkDevice("tg://login?token=abc")
        await answer("cancel")
        XCTAssertTrue(server.requests("confirmQrCodeAuthentication").isEmpty)
        settings.linkDevice("tg://login?token=abc")
        await answer("ok")
        XCTAssertEqual(server.requests("confirmQrCodeAuthentication").first?.string("link"), "tg://login?token=abc")
        XCTAssertFalse("\(server.requests)".contains("token=abc"), "the token is never printed")
    }

    func testWebsites() async throws {
        let view = try page("sessions.websites")
        await settle("the list") { text(view).contains("shop.example.com") }
        view.handle("logout", [.string("2")])
        await answer("cancel")
        XCTAssertEqual(demo.websites.count, 2)
        view.handle("logout", [.string("2")])
        await answer("ok")
        XCTAssertEqual(server.requests("disconnectWebsite").map { $0.int("website_id") }, [2])
        XCTAssertFalse(text(view).contains("shop.example.com"))
        XCTAssertTrue(text(view).contains("comments.example.org"))
    }
}

final class PrivacyPagesTests: SecurityTestCase {
    private func rules(_ setting: String) -> PrivacyRules { demo.rules["userPrivacySetting" + setting].map(PrivacyRules.init) ?? PrivacyRules() }
    private func sent() -> [String] { server.requests.map(\.type).filter { $0.hasPrefix("set") } }

    /// Opens Privacy and a rule's page as a click does.
    private func open(_ kind: String) async throws -> LoomView {
        let list = try page("settings.privacy")
        await settle("the rules") { settings.server["privacy.phoneNumber"] != nil && settings.server["privacy.newChats"] != nil && settings.server["privacy.savedMusic"] != nil }
        XCTAssertFalse(text(list).isEmpty)
        settings.openPrivacy(kind)
        let view = try page(try XCTUnwrap(pushed.last?.document))
        await settle("the page") { kind == "messages" ? view.runtime.value(of: "selection") != .null : view.runtime.value(of: "setting") != .null }
        return view
    }

    func testRulesRoundTrip() {
        var rules = PrivacyRules(mode: .contacts)
        rules.setAllowed([5, -100])
        rules.setDenied([6, 5])
        rules.allowsPremium = true
        XCTAssertEqual(rules.allowed, [-100], "who is denied is no longer allowed")
        XCTAssertEqual(PrivacyRules(rules.td), rules)
        rules.mode = .everybody
        XCTAssertEqual(rules.td.objects("rules").map(\.type), ["userPrivacySettingRuleRestrictUsers", "userPrivacySettingRuleAllowAll"], "all are allowed anyway")
        rules.mode = .nobody
        XCTAssertEqual(rules.td.objects("rules").map(\.type), ["userPrivacySettingRuleAllowChatMembers", "userPrivacySettingRuleAllowPremiumUsers", "userPrivacySettingRuleRestrictAll"])
    }

    func testEveryRuleOpensAndSendsNothingUnchanged() async throws {
        for (kind, _) in SettingsLibrary.privacyKeys {
            let view = try await open(kind)
            view.handle("removed")
        }
        let view = try await open("messages")
        view.handle("removed")
        await settle()
        XCTAssertEqual(sent(), [])
    }

    func testARuleWithExceptions() async throws {
        let view = try await open("presence")
        view.handle("open", [.string("contacts")])
        settings.openExceptions("enable")
        settings.privacyEditor?.ids = [2001, 2005]
        let list = try page("settings.privacy.exceptions")
        await settle("the list") { text(list).contains("Marina Sokolova") }
        list.handle("remove", [.string("2001")])
        await settle("removed") { !text(list).contains("Marina Sokolova") }
        view.handle("open", [.string("hideReadTime")])
        view.handle("removed")
        await settle("saved") { !demo.readDates && rules("ShowStatus").mode == .contacts }
        XCTAssertEqual(rules("ShowStatus").allowed, [2005])
        XCTAssertEqual(rules("ShowStatus").denied, [2006], "Igor moved from never to always")
    }

    func testCallsPhoneNumberAndGroups() async throws {
        let calls = try await open("voiceCalls")
        calls.handle("open", [.string("p2p.nobody")])
        calls.handle("removed")
        await settle("p2p") { rules("AllowPeerToPeerCalls").mode == .nobody }
        XCTAssertEqual(sent().count, 1, "only what changed")

        let phone = try await open("phoneNumber")
        phone.handle("open", [.string("nobody")])
        phone.handle("open", [.string("discovery.contacts")])
        phone.handle("removed")
        await settle("discovery") { rules("AllowFindingByPhoneNumber").mode == .contacts && rules("ShowPhoneNumber").mode == .nobody }

        let groups = try await open("groupInvitations")
        settings.openExceptions("enable")
        settings.privacyEditor?.hasExtra = true
        groups.handle("removed")
        await settle("premium") { rules("AllowChatInvites").allowsPremium }
    }

    func testPaidMessages() async throws {
        let view = try await open("messages")
        view.handle("open", [.string("charge")])
        view.handle("priceEdited", [.int(250)])
        view.handle("open", [.string("exceptions")])
        await settle("the exceptions") { pushed.last?.document == "settings.privacy.exceptions" }
        settings.privacyEditor?.ids = [2001]
        settings.privacyEditor?.changed?()
        await settle("the count") { view.runtime.value(of: "exceptionCount") == .int(1) }
        view.handle("removed")
        await settle("saved") { rules("AllowUnpaidMessages").allowed == [2001] }
        XCTAssertEqual(server.requests("setNewChatPrivacySettings").first?.object("settings")?.int("incoming_paid_message_star_count"), 250)
    }

    func testARefusedRuleGoesBack() async throws {
        server.fail("setUserPrivacySettingRules", "PRIVACY_TOO_LONG")
        var shown = false
        settings.onError = { _ in shown = true }
        let view = try await open("bio")
        view.handle("open", [.string("nobody")])
        view.handle("removed")
        await settle("the error") { shown }
        XCTAssertEqual(settings.server["privacy.bio"].map(PrivacyRules.init)?.mode, .everybody)
    }

    func testBlockedUsers() async throws {
        let view = try page("settings.blocked")
        await settle("the list") { text(view).contains("Weather Bot") }
        view.handle("remove", [.string("2004")])
        await settle("unblocked") { demo.blocked == [2006] }
        XCTAssertFalse(text(view).contains("Weather Bot"))
        XCTAssertTrue(server.requests("setMessageSenderBlockList").allSatisfy { $0.object("block_list") == nil })
    }

    func testAutoDeleteAsksOnceWhenTurnedOn() async throws {
        let view = try page("settings.autoremove")
        await settle("the timer") { settings.server["privacy.autoDelete"] != nil }
        view.handle("open", [.string("86400")])
        await answer("cancel")
        XCTAssertEqual(demo.autoDelete, 0)
        view.handle("open", [.string("86400")])
        await answer("ok")
        await settle("on") { demo.autoDelete == 86400 }
        view.handle("customPicked", [.string("1209600")])
        await settle("changed without a question") { demo.autoDelete == 1_209_600 }
    }

    func testAccountSwitches() async throws {
        let view = try page("settings.privacy")
        await settle("the page") { settings.server["privacy.ttl"] != nil }
        view.handle("accountTimeoutPicked", [.int(31_536_000)])
        view.handle("suggestionsOff")
        view.handle("clearDraftsConfirmed")
        await settle("the lifetime") { demo.accountTtl == 365 }
        await settle("drafts cleared") { !server.requests("clearAllDraftMessages").isEmpty }
        XCTAssertEqual(server.requests("setOption").first?.string("name"), "disable_top_chats")
        XCTAssertEqual(server.requests("clearAllDraftMessages").count, 1)
    }
}

final class TwoStepPagesTests: SecurityTestCase {
    /// The page `twoStep.show` asked for, once it did.
    private func next(_ count: Int) async throws -> LoomView {
        await settle("page \(count)") { pushed.count >= count }
        let last = try XCTUnwrap(pushed.last)
        return try page(last.document, last.state)
    }
    private func type(_ text: String, _ field: String, _ id: String, in view: LoomView) {
        view.secretField(field).set(text)
        view.handle("input", [.string(id), .int(text.count)])
    }

    func testTheWrongPasswordChangesNothing() async throws {
        let view = try page("settings.twostep")
        await settle("the state") { text(view).contains("the word demo") }
        type("nope", "twoStep.password", "password", in: view)
        view.handle("done")
        await settle("the error") { view.runtime.value(of: "error")?.text.isEmpty == false }
        XCTAssertTrue(pushed.isEmpty)
        XCTAssertEqual(settings.twoStep.password, "")
    }

    func testChangingAndRemovingThePassword() async throws {
        let access = try page("settings.twostep")
        await settle("the state") { text(access).contains("the word demo") }
        type("demo", "twoStep.password", "password", in: access)
        access.handle("done")
        var view = try await next(1)
        view.handle("open", [.string("change")])
        view = try await next(2)
        type("s3cret-new", "twoStep.value", "value", in: view)
        view.handle("done")
        view = try await next(3)
        XCTAssertEqual(view.runtime.value(of: "shown"), .string(""), "every field starts masked")
        type("other", "twoStep.value", "value", in: view)
        view.handle("done")
        await settle("the mismatch") { view.runtime.value(of: "error")?.text.isEmpty == false }
        type("s3cret-new", "twoStep.value", "value", in: view)
        view.handle("done")
        view = try await next(4)
        view.runtime.set("value", .string("a hint"))
        view.handle("done")
        view = try await next(5)
        XCTAssertEqual(demo.password, "s3cret-new")
        XCTAssertEqual(server.requests("setPassword").first?.string("old_password"), "demo")

        view.handle("open", [.string("remove")])
        await answer("cancel")
        XCTAssertEqual(demo.password, "s3cret-new", "cancelled")
        view.handle("open", [.string("remove")])
        await answer("ok")
        await settle("off") { demo.password.isEmpty }
        XCTAssertEqual(settings.twoStep.password, "", "nothing stays in memory")
        for secret in ["s3cret-new", "demo\"", "a hint"] { XCTAssertFalse("\(server.requests)".contains(secret), "printed requests hide what was typed") }
        for state in pushed.map(\.state) { XCTAssertFalse("\(state)".contains("s3cret"), "the documents never see it") }
    }

    func testSettingUpWithARecoveryEmail() async throws {
        demo.password = ""; demo.recoveryEmail = ""; demo.passwordHint = ""
        let email = try page("settings.twostep.entry", ["mode": "setup", "stage": "email"])
        settings.twoStep.newPassword = "abc"
        email.runtime.set("value", .string("nonsense"))
        email.handle("done")
        await settle("refused") { email.runtime.value(of: "error")?.text.isEmpty == false }
        email.runtime.set("value", .string("me@example.org"))
        email.handle("done")
        await settle("the code page") { pushed.last?.state["stage"] == .string("code") }
        XCTAssertEqual(demo.password, "", "not before the code")
        let code = try page("settings.twostep.entry", try XCTUnwrap(pushed.last?.state))
        code.handle("input", [.string("value"), .string("12345")])
        await settle("on") { demo.password == "abc" && demo.recoveryEmail == "me@example.org" }
    }

    func testForgottenPassword() async throws {
        let view = try page("settings.twostep")
        await settle("the state") { text(view).contains("the word demo") }
        view.handle("link", [.string("forgot")])
        let reset = try await next(1)
        XCTAssertEqual(pushed.last?.document, "settings.twostep.reset")
        reset.handle("input", [.string("code"), .string("00000")])
        reset.handle("done")
        await settle("refused") { reset.runtime.value(of: "error")?.text.isEmpty == false }
        reset.handle("link", [.string("")])
        await answer("cancel")
        XCTAssertTrue(server.requests("resetPassword").isEmpty, "the reset asks first")
        reset.handle("input", [.string("code"), .string("12345")])
        reset.handle("done")
        await settle("off") { demo.password.isEmpty }
    }

    func testTheEyeShowsOneFieldAndAPageStartsMasked() throws {
        let view = try page("settings.passcode", ["mode": "change", "interactive": true])
        func secure(_ id: String) -> Bool? { view.element(id: id)?.style.secure }
        XCTAssertEqual(secure("new"), true)
        view.handle("reveal", [.string("new")])
        XCTAssertEqual(secure("new"), false)
        XCTAssertEqual(secure("current"), true, "the others stay masked")
        view.handle("reveal", [.string("new")])
        XCTAssertEqual(secure("new"), true)
        view.handle("reveal", [.string("new")])
        view.handle("appear")
        XCTAssertEqual(secure("new"), true, "shown again: masked")
    }

    func testLoginEmail() async throws {
        settings.openLoginEmail()
        let view = try XCTUnwrap(modals.top?.view)
        func send(_ email: String) async {
            view.runtime.set("email", .string(email))
            view.handle("primary")
            await settle()
        }
        await send("nonsense")
        XCTAssertTrue(server.requests("setLoginEmailAddress").isEmpty)
        await send("me@example.invalid")
        XCTAssertEqual(view.runtime.value(of: "stage"), .string("email"), "refused by Telegram")
        await send("me@example.org")
        await settle("the code") { view.runtime.value(of: "stage") == .string("code") }
        view.secretField("loginEmail.code").set("123456")
        view.handle("codeInput", [.record(["kind": .string("submit")])])
        await settle("done") { demo.loginEmail == "me@example.org" && !modals.isOpen }
    }
}

final class UnknownLoginTests: SecurityTestCase {
    private func row(_ login: UnknownLogin) -> LoomRecord? { if case let .record(r)? = login.rows().first { return r }; return nil }

    func testTheCardAsksAndEachAnswerIsSentOnce() async throws {
        let login = UnknownLogin(account: account, strings: Strings(language: "en"), modals: modals)
        XCTAssertTrue(login.rows().isEmpty)
        login.apply(UnknownLogin.demoUpdate())
        let card = try XCTUnwrap(row(login)), id = card["id"]?.text ?? ""
        XCTAssertEqual(card["kind"], .string("session"))
        XCTAssertGreaterThan(card["height"]?.asDouble ?? 0, 110)
        login.answer("session1", mine: false)
        XCTAssertTrue(server.requests("terminateSession").isEmpty, "a card that is gone answers nothing")

        server.fail("terminateSession", "FRESH_RESET_AUTHORISATION_FORBIDDEN")
        login.answer(id, mine: false)
        XCTAssertTrue(login.rows().isEmpty)
        await settle("the card is back") { !login.rows().isEmpty }
        XCTAssertFalse(modals.isOpen, "nothing says that the login was stopped")

        server.on("terminateSession") { _ in TDObject("ok") }
        login.answer(id, mine: false)
        login.answer(id, mine: true)
        await settle("the warning") { modals.top?.document == "passkeys.suspiciousrevoke" }
        XCTAssertEqual(server.requests("terminateSession").last?.string("session_id"), "7205759403792793601")
        XCTAssertTrue(server.requests("confirmSession").isEmpty)
        XCTAssertTrue(modals.top.map { text($0.view).contains("Lisbon") } ?? false)
    }

    func testABotIsConfirmedAsABot() async throws {
        let login = UnknownLogin(account: account, strings: Strings(language: "en"), modals: modals)
        login.apply(TDObject("updateUnconfirmedSession", ["unconfirmed_session_count": 1, "session": [
            "@type": "unconfirmedSession", "type": ["@type": "sessionTypeConnectedBot", "bot_user_id": 2004], "date": 1, "device_model": "a", "location": "b"]]))
        login.answer("bot2004", mine: true)
        await settle("sent") { !server.requests("confirmBusinessConnectedBot").isEmpty }
        login.apply(TDObject("updateUnconfirmedSession", ["unconfirmed_session_count": 0]))
        XCTAssertTrue(login.rows().isEmpty)
    }
}
