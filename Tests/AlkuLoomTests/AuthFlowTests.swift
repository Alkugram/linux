@testable import AlkuCore
@testable import AlkuLoom
import LoomCore
import TDClient
import XCTest

/// The Mac's sign-in documents over the scripted sign-in (ScriptedAuthServer): every step's record as the
/// documents read it, the errors they name, and the local steps TDLib has no state for.
final class AuthFlowTests: XCTestCase {
    private var server: ScriptedAuthServer!
    private var flow: AuthFlow!
    private var secrets: [String: String] = [:]
    private var alerts: [String] = []

    override func setUp() {
        server = ScriptedAuthServer()
        server.forward = { request, completion in
            guard request.type == "getCountries" else { return completion(ScriptedAuthServer.error(400, "no")) }
            completion(TDObject("countries", ["countries": [
                ["@type": "countryInfo", "country_code": "RU", "name": "Russia", "english_name": "Russia", "flag_emoji": "🇷🇺", "is_hidden": false, "calling_codes": ["7"]],
                ["@type": "countryInfo", "country_code": "US", "name": "USA", "english_name": "USA", "flag_emoji": "🇺🇸", "is_hidden": false, "calling_codes": ["1"]],
                ["@type": "countryInfo", "country_code": "FT", "name": "Test", "english_name": "Test", "flag_emoji": "", "is_hidden": true, "calling_codes": ["999"]],
            ]]))
        }
        flow = AuthFlow(send: { [unowned self] request, completion in self.server.send(request, completion: completion) }, strings: Strings(language: "en"))
        flow.phoneInfo = { _ in nil }
        flow.regionHint = nil
        flow.host.secretText = { [unowned self] in self.secrets[$0] ?? "" }
        flow.host.setSecretText = { [unowned self] in self.secrets[$0] = $1 }
        flow.host.alert = { [unowned self] _, text, _, _ in self.alerts.append(text) }
        server.onState = { [unowned self] in self.flow.apply($0) }
        server.start()
    }

    private func field(_ source: String, _ key: String) -> Value? {
        guard case let .record(record) = flow.record(source) else { return nil }
        return record[key]
    }

    private var prompt: (kind: String, value: String, secondary: String) {
        guard case let .record(p)? = field("auth.state", "prompt") else { return ("", "", "") }
        return (p["kind"]?.text ?? "", p["value"]?.text ?? "", p["secondary"]?.text ?? "")
    }

    func testDocumentsCompile() throws {
        let libraries = Screens.declarations(AuthFlow.libraryNames)
        for name in ["auth.root", "auth.phone", "auth.code", "auth.password", "auth.email", "auth.qr", "auth.signup", "auth.loading", "alkugram.auth.dialog"] {
            XCTAssertNoThrow(try Screens.compile(name, libraries: libraries), name)
            do { _ = try Screens.compile(name, libraries: libraries) } catch { print("\(name): \(error)") }
        }
    }

    func testPhoneCodePasswordRecovery() {
        XCTAssertEqual(flow.step, "phone")
        XCTAssertEqual(field("auth.state", "stepIndex"), .int(2))
        XCTAssertEqual(field("auth.state", "hasOtherAccounts"), .bool(false))
        // Too short a number is refused here; the server refuses an invalid one.
        secrets["authPhone.number"] = "12"
        flow.submitPhone()
        XCTAssertEqual(field("authPhone.state", "error"), .string("invalidPhoneNumber"))
        flow.sendCode("123456")
        XCTAssertEqual(field("authPhone.state", "error"), .string("invalidPhoneNumber"))
        flow.sendCode("15550000")
        XCTAssertEqual(field("authPhone.state", "error"), .string("limitExceeded"))
        XCTAssertEqual(field("authPhone.state", "locked"), .bool(false))
        // Next asks the Mac's "Is +… your phone number?" first.
        secrets["authPhone.code"] = "+1"
        secrets["authPhone.number"] = "5551234562"
        flow.submitPhone()
        XCTAssertEqual(prompt.kind, "confirmPhone")
        XCTAssertEqual(prompt.secondary, "15551234562")
        flow.sendCode(prompt.secondary)
        XCTAssertEqual(flow.step, "code")
        XCTAssertEqual(field("authCode.state", "kind"), .string("sms"))
        XCTAssertEqual(field("authCode.state", "length"), .int(5))
        XCTAssertEqual(field("authCode.state", "nextType"), .string("call"))
        XCTAssertEqual(field("authCode.state", "timeout"), .int(60))
        // A wrong code: PHONE_CODE_INVALID, a new error revision; a full code is sent as soon as it is typed.
        secrets["authCode.code"] = "1111"
        flow.codeEdited()
        XCTAssertEqual(field("authCode.state", "error"), .null)
        secrets["authCode.code"] = "11111"
        flow.codeEdited()
        XCTAssertEqual(field("authCode.state", "error"), .string("invalidCode"))
        XCTAssertEqual(field("authCode.state", "errorRevision"), .int(1))
        secrets["authCode.code"] = ScriptedAuthServer.code
        flow.codeEdited()
        XCTAssertEqual(flow.step, "password")
        XCTAssertEqual(field("authPassword.state", "hint"), .string("pet's name"))
        secrets["authPassword.password"] = "wrong"
        flow.submitPassword()
        XCTAssertEqual(field("authPassword.state", "error"), .string("invalidPassword"))
        flow.passwordEdited()
        XCTAssertEqual(field("authPassword.state", "error"), .null)
        // Forgot password: the emailed recovery code (auth.email).
        flow.forgotPassword()
        XCTAssertEqual(flow.step, "email")
        XCTAssertEqual(field("authEmail.state", "pattern"), .string("a***@example.com"))
        XCTAssertEqual(field("auth.state", "stepIndex"), .int(5))
        secrets["authEmail.code"] = "000000"
        flow.submitRecovery()
        XCTAssertEqual(field("authEmail.state", "error"), .string("invalidCode"))
        secrets["authEmail.code"] = ScriptedAuthServer.recoveryCode
        flow.submitRecovery()
        XCTAssertEqual(flow.step, "ready")
        XCTAssertEqual(field("auth.state", "step"), .string(""))
    }

    func testThePasswordIsMaskedWheneverItsStepAppears() {
        var masked = 0
        flow.host.maskPassword = { masked += 1 }
        let password = TDObject("authorizationStateWaitPassword", ["password_hint": "", "has_recovery_email_address": true])
        flow.apply(password)
        XCTAssertEqual(masked, 1)
        flow.apply(password)
        XCTAssertEqual(masked, 1, "the same step: the eye stays as it is")
        secrets["authPassword.password"] = "typed"
        flow.apply(TDObject("authorizationStateWaitPhoneNumber"))
        XCTAssertEqual(secrets["authPassword.password"], "", "gone with the step")
        flow.apply(password)
        XCTAssertEqual(masked, 2)
    }

    func testPasswordThenReady() {
        flow.sendCode("15551234562")
        secrets["authCode.code"] = ScriptedAuthServer.code
        flow.submitCode()
        secrets["authPassword.password"] = ScriptedAuthServer.password
        flow.submitPassword()
        XCTAssertEqual(flow.step, "ready")
    }

    func testChangeNumberAndAppCode() {
        flow.sendCode("15551234561")
        XCTAssertEqual(field("authCode.state", "kind"), .string("otherSession"))
        flow.changeNumber()
        XCTAssertEqual(flow.step, "phone")
        flow.sendCode("15551234569")
        XCTAssertEqual(flow.step, "code")
        flow.resendCode()
        XCTAssertEqual(field("authCode.state", "nextType"), .null)
    }

    func testSignUp() {
        flow.sendCode("15551234563")
        secrets["authCode.code"] = ScriptedAuthServer.code
        flow.submitCode()
        XCTAssertEqual(flow.step, "signup")
        XCTAssertEqual(field("auth.state", "stepIndex"), .int(7))
        flow.signUp(first: " ", last: "", photo: "")
        XCTAssertEqual(field("authSignup.state", "error"), .string("invalidFirstName"))
        flow.signUp(first: "Ann", last: "Lee", photo: "/tmp/p.jpg")
        XCTAssertEqual(flow.step, "ready")
        XCTAssertEqual(server.registered?.last, "Lee")
        XCTAssertEqual(flow.signupPhoto, "/tmp/p.jpg")
    }

    func testQr() {
        flow.startQr()
        XCTAssertEqual(flow.step, "token")
        XCTAssertEqual(field("auth.state", "step"), .string("token"))
        guard case let .string(token)? = field("authQr.state", "token") else { return XCTFail("no token") }
        XCTAssertFalse(token.isEmpty)
        XCTAssertEqual(field("authQr.state", "loadingCycle"), .int(1))
        // The image auth.qr names is the QR code of the link.
        XCTAssertNotNil(AuthScreen.qrImage("tg://login?token=" + token, scale: 1))
        flow.cancelQr()
        XCTAssertEqual(flow.step, "phone")
        flow.startQr()
        server.approveQr()
        XCTAssertEqual(flow.step, "ready")
    }

    func testCountriesAndPastedNumber() {
        XCTAssertEqual(field("authPhone.state", "countryResolved"), .bool(false))
        // A whole number pasted into the number field: the code moves to its field and the country follows.
        secrets["authPhone.number"] = "+7 999 123-45-67"
        flow.edited("number")
        XCTAssertEqual(secrets["authPhone.code"], "+7")
        XCTAssertEqual(secrets["authPhone.number"], "9991234567")
        guard case let .record(country)? = field("authPhone.state", "country") else { return XCTFail("no country") }
        XCTAssertEqual(country["id"], .string("RU"))
        XCTAssertEqual(country["flag"], .string("🇷🇺"))
        XCTAssertEqual(field("authPhone.state", "typed"), .bool(true))
        // Typing a code picks its country; the hidden test country is found too.
        secrets["authPhone.code"] = "1"
        flow.edited("code")
        XCTAssertEqual(secrets["authPhone.code"], "+1")
        guard case let .record(us)? = field("authPhone.state", "country") else { return XCTFail() }
        XCTAssertEqual(us["id"], .string("US"))
        secrets["authPhone.code"] = "+999"
        flow.edited("code")
        guard case let .record(test)? = field("authPhone.state", "country") else { return XCTFail() }
        XCTAssertEqual(test["id"], .string("FT"))
        // The country menu's pick fills in the code.
        flow.selectCountry("RU")
        XCTAssertEqual(secrets["authPhone.code"], "+7")
        guard case let .list(countries)? = field("authPhone.state", "countries") else { return XCTFail() }
        XCTAssertEqual(countries.count, 3)
    }

    func testSharedCallingCodeFollowsTheNumber() {
        server.forward = { _, completion in
            completion(TDObject("countries", ["countries": [
                ["@type": "countryInfo", "country_code": "KZ", "name": "Kazakhstan", "english_name": "Kazakhstan", "flag_emoji": "", "is_hidden": false, "calling_codes": ["7"]],
                ["@type": "countryInfo", "country_code": "RU", "name": "Russia", "english_name": "Russia", "flag_emoji": "", "is_hidden": false, "calling_codes": ["7"]],
            ]]))
        }
        flow = AuthFlow(send: { [unowned self] request, completion in self.server.send(request, completion: completion) }, strings: Strings(language: "en"))
        flow.host.secretText = { [unowned self] in self.secrets[$0] ?? "" }
        flow.host.setSecretText = { [unowned self] in self.secrets[$0] = $1 }
        flow.phoneInfo = { digits in
            TDObject("phoneNumberInfo", ["country": ["@type": "countryInfo", "country_code": digits.hasPrefix("77") ? "KZ" : "RU"], "country_calling_code": "7",
                                         "formatted_phone_number": String(digits.dropFirst())])
        }
        flow.regionHint = nil
        server.onState = { [unowned self] in self.flow.apply($0) }
        server.start()
        secrets["authPhone.number"] = "+7 999 123 45 67"
        flow.edited("number")
        guard case let .record(ru)? = field("authPhone.state", "country") else { return XCTFail() }
        XCTAssertEqual(ru["id"], .string("RU"))
        secrets["authPhone.number"] = "7012345678"
        flow.edited("number")
        guard case let .record(kz)? = field("authPhone.state", "country") else { return XCTFail() }
        XCTAssertEqual(kz["id"], .string("KZ"))
    }

    func testAlreadySignedInAndOtherAccounts() {
        flow.otherAccounts = [AccountFolder(name: "2", url: URL(fileURLWithPath: "/tmp/2"),
                                            info: AccountInfo(userId: 5, firstName: "B", lastName: "", phone: "15551234567", testDC: true))]
        XCTAssertEqual(field("auth.state", "hasOtherAccounts"), .bool(true))
        secrets["authPhone.code"] = "+1"
        secrets["authPhone.number"] = "555 123 4567"
        flow.submitPhone()
        XCTAssertEqual(prompt.kind, "alreadyAuthorized")
        XCTAssertEqual(prompt.value, "2")
    }

    func testErrorNames() {
        func error(_ code: Int, _ message: String) -> TDObject { ScriptedAuthServer.error(code, message) }
        XCTAssertEqual(AuthFlow.phoneError(error(400, "PHONE_NUMBER_BANNED")), "phoneBanned")
        XCTAssertEqual(AuthFlow.phoneError(error(420, "FLOOD_WAIT_30")), "limitExceeded")
        XCTAssertEqual(AuthFlow.codeError(error(400, "PHONE_CODE_EXPIRED")), "codeExpired")
        XCTAssertEqual(AuthFlow.passwordError(error(429, "Too Many Requests: retry after 10")), "limitExceeded")
        XCTAssertEqual(AuthFlow.signupError(error(400, "LASTNAME_INVALID")), "invalidLastName")
        XCTAssertEqual(AuthFlow.emailError(error(400, "PASSWORD_RECOVERY_EXPIRED")), "expired")
        XCTAssertEqual(AuthFlow.codeKind("authenticationCodeTypeFragment"), "fragment")
    }
}

final class FormattedStringTests: XCTestCase {
    /// "Telegram will call you in %d:%@": the arguments fill the placeholders in the order they appear.
    func testPlaceholdersInTextOrder() {
        let environment = AppEnvironment(strings: Strings(language: "en"))
        XCTAssertEqual(environment.formatted("Login.willCall", [.int(0), .string("56")]), "Telegram will call you in 0:56")
    }
}
