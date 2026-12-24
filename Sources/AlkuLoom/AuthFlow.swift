import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The sign-in of Telegram for macOS (AuthUI) over TDLib: the libraries behind the Mac's own documents
/// `auth.root.loom` (auth), `auth.phone` (authPhone), `auth.code` (authCode), `auth.password` (authPassword),
/// `auth.email` (authEmail), `auth.qr` (authQr) and `auth.signup` (authSignup), driven by TDLib's
/// `authorizationState…` objects. The texts typed into the steps' secret fields never pass through the documents: the
/// host reads them (`secrets`) when a step is submitted.
///
/// TDLib has no way back from the code or QR step to the phone step, so the flow keeps a local step that overrides
/// TDLib's until the next state; `setAuthenticationPhoneNumber` is accepted from those states.
public final class AuthFlow {
    /// What the flow needs from the window: the secret fields' text, dialogs and the account switching.
    public struct Host {
        public var secretText: (String) -> String = { _ in "" }
        public var setSecretText: (String, String) -> Void = { _, _ in }
        /// A confirmation with buttons (ids and titles; the first is the primary one); `pick` gets the chosen id, or
        /// nil when it was dismissed.
        public var alert: (_ title: String, _ text: String, _ buttons: [(id: String, title: String, red: Bool)], _ pick: @escaping (String?) -> Void) -> Void = { _, _, _, _ in }
        /// A menu of items (id, title); `pick` gets the chosen id.
        public var menu: (_ items: [(id: String, title: String)], _ pick: @escaping (String) -> Void) -> Void = { _, _ in }
        public var focus: (String) -> Void = { _ in }
        public var shake: (String) -> Void = { _ in }
        /// Gives up adding an account (the close button while other accounts are signed in).
        public var cancelAdding: () -> Void = {}
        public var applyLanguage: (String) -> Void = { _ in }
        /// Opens another signed-in account by its folder name.
        public var switchTo: (String) -> Void = { _ in }
        /// The file panel for the sign-up photo: the picked path, or nil.
        public var pickPhoto: (@escaping (String?) -> Void) -> Void = { $0(nil) }
        public var openURL: (String) -> Void = { _ in }
        /// The password step appears: its field shows dots again, whatever the eye said before.
        public var maskPassword: () -> Void = {}
        /// The proxy page (the shield button; Use Proxy in the connection error).
        public var openProxy: () -> Void = {}
        public init() {}
    }

    /// Set while the phone and code steps serve another purpose than signing in (PhoneChange): the title over the number.
    var change: String?
    var onChangeNumber: (() -> Void)?
    private let send: (TDObject, @escaping (TDObject) -> Void) -> Void
    private let strings: Strings
    public var host = Host()
    /// Other signed-in accounts (Settings ▸ Add Account): shows the close button and finds a number already signed in.
    public var otherAccounts: [AccountFolder] = [] { didSet { publishRoot() } }
    /// The proxies as the shield button shows them (ProxyLibrary); `connection` in the Mac's words.
    public struct Proxy: Equatable {
        public var hasServers = false, isActive = false, connection = "connecting"
        public init(hasServers: Bool = false, isActive: Bool = false, connection: String = "connecting") {
            self.hasServers = hasServers
            self.isActive = isActive
            self.connection = connection
        }
    }
    /// The language the sign-in offers to go on in (nil: none).
    public var language: (title: String, code: String)? { didSet { if language?.code != oldValue?.code || language?.title != oldValue?.title { publishRoot() } } }
    /// nil until the proxies are read. The Mac hides the button without servers on open networks; TDLib does not say
    /// which one this is, so it always shows.
    public var proxy: Proxy? { didSet { if proxy != oldValue { publishRoot() } } }
    /// Looks up a number's country and formatting (TDLib's getPhoneNumberInfoSync).
    public var phoneInfo: (String) -> TDObject? = { digits in
        TDClient.execute(TDObject("getPhoneNumberInfoSync", ["language_code": "en", "phone_number_prefix": digits]))
    }
    /// The photo picked on the sign-up step, set as the profile photo once signed in.
    public private(set) var signupPhoto: String?
    /// The region the user's language names (ru_RU → RU), for the first country.
    public var regionHint: String? = {
        let lang = Strings.systemEnvironment()["LANG"] ?? ""
        let parts = lang.split(separator: ".").first?.split(separator: "_") ?? []
        return parts.count > 1 ? String(parts[1]).uppercased() : nil
    }()

    // TDLib's state and the local overrides.
    public private(set) var tdState = TDObject("authorizationStateWaitTdlibParameters")
    private var localStep: String?
    private var recoveryPattern: String?
    private var promptId = 0
    private var prompt: [String: Value] = ["id": .int(0), "kind": .string(""), "value": .string(""), "secondary": .string("")]
    // Phone step.
    private var phoneLocked = false
    private var phoneError = ""
    private var countries: [TDObject] = []
    private var countriesRequested = false
    private var country: TDObject?
    private var countryResolved = false
    private var codeWidth = 36.0
    private var typed = false
    private var editing = false
    // Code step.
    private var codeLocked = false
    private var codeError: String?
    private var codeErrorRevision = 0
    private var countdownStart = 0.0
    // Password and recovery steps.
    private var passwordLocked = false
    private var passwordError: String?
    private var passwordErrorRevision = 0
    private var recoveryFailed = false
    private var emailLocked = false
    private var emailError: String?
    private var emailErrorRevision = 0
    private var emailLatest: String?
    // QR step.
    private var qrToken: String?
    private var qrCycle = 0
    private var qrStarted = 0.0
    private var qrElapsed: Double?
    // Sign-up step.
    private var signupLocked = false
    private var signupError: String?

    private var emitters: [String: [UUID: (Value) -> Void]] = [:]

    public init(send: @escaping (TDObject, @escaping (TDObject) -> Void) -> Void, strings: Strings) {
        self.send = send
        self.strings = strings
    }

    // MARK: State

    /// The step the window shows: auth.root's `authStep:<step>`.
    public var step: String {
        if let localStep { return localStep }
        switch tdState.type {
        case "authorizationStateWaitPhoneNumber": return "phone"
        case "authorizationStateWaitCode": return "code"
        case "authorizationStateWaitPassword": return recoveryPattern != nil ? "email" : "password"
        case "authorizationStateWaitRegistration": return "signup"
        case "authorizationStateWaitOtherDeviceConfirmation": return "token"
        case "authorizationStateReady": return "ready"
        default: return "loading"
        }
    }

    static let stepIndex = ["loading": 0, "token": 1, "phone": 2, "code": 3, "password": 4, "email": 5, "awaitingReset": 6, "signup": 7]

    /// Called with each `authorizationState…` object from TDLib.
    public func apply(_ state: TDObject) {
        let previous = tdState.type
        tdState = state
        localStep = nil
        switch state.type {
        case "authorizationStateWaitPhoneNumber":
            phoneLocked = false
            loadCountries()
        case "authorizationStateWaitCode":
            phoneLocked = false
            codeLocked = false
            codeError = nil
            countdownStart = Date().timeIntervalSince1970
            if previous != state.type { host.setSecretText("authCode.code", "") }
        case "authorizationStateWaitPassword":
            codeLocked = false
            passwordLocked = false
            emailLocked = false
        case "authorizationStateWaitRegistration":
            codeLocked = false
            signupLocked = false
        case "authorizationStateWaitOtherDeviceConfirmation":
            let link = state.string("link") ?? ""
            let token = link.range(of: "token=").map { String(link[$0.upperBound...]) }
            if qrToken == nil, qrElapsed == nil { qrElapsed = Date().timeIntervalSince1970 - qrStarted }
            qrToken = token
        default:
            break
        }
        if state.type != "authorizationStateWaitPassword" {
            recoveryPattern = nil
            if previous == "authorizationStateWaitPassword" { host.setSecretText("authPassword.password", "") }
        }
        publishAll()
    }

    private func publishAll() {
        publishRoot()
        for name in ["authPhone.state", "authCode.state", "authPassword.state", "authEmail.state", "authQr.state", "authSignup.state"] {
            publish(name)
        }
    }

    private func publishRoot() {
        let step = self.step
        if step != publishedStep {
            publishedStep = step
            if step == "password" { host.maskPassword() }
        }
        publish("auth.state")
    }
    private var publishedStep = ""

    private func publish(_ name: String) {
        guard let list = emitters[name], !list.isEmpty else { return }
        let value = record(name)
        for emit in list.values { emit(value) }
    }

    /// The record a source publishes (also read by the tests).
    public func record(_ name: String) -> Value {
        switch name {
        case "auth.state": return rootRecord()
        case "authPhone.state": return phoneRecord()
        case "authCode.state": return codeRecord()
        case "authPassword.state": return passwordRecord()
        case "authEmail.state": return emailRecord()
        case "authQr.state": return qrRecord()
        case "authSignup.state": return signupRecord()
        default: return .null
        }
    }

    private func rootRecord() -> Value {
        let step = self.step
        let shown = step == "ready" ? "" : step
        return .record([
            "ready": .bool(true), "step": .string(shown), "stepIndex": .int(Self.stepIndex[shown] ?? 0),
            "hasOtherAccounts": .bool(!otherAccounts.isEmpty), "proxyReady": .bool(proxy != nil), "proxyForceHidden": .bool(false),
            "proxyHasServers": .bool(proxy?.hasServers ?? false), "proxyEnabled": .bool(proxy?.isActive ?? false),
            "proxyHasActiveServer": .bool(proxy?.isActive ?? false), "proxyConnection": .string(proxy?.connection ?? "online"), "languageTitle": .string(language?.title ?? ""), "languageCode": .string(language?.code ?? ""), "prompt": .record(prompt),
        ])
    }

    private func phoneRecord() -> Value {
        .record([
            "ready": .bool(true), "locked": .bool(phoneLocked), "error": .string(phoneError), "qrEnabled": .bool(change == nil),
            "passkeyAvailable": .bool(false), "appName": .string(change ?? "AlkuGram"), "separatorHeight": .double(0.5),
            "country": country.map(countryValue) ?? .null, "countryResolved": .bool(countryResolved),
            "countries": .list(countries.map(countryValue)), "codeWidth": .double(codeWidth), "typed": .bool(typed),
        ])
    }

    private func countryValue(_ c: TDObject) -> Value {
        let name = c.string("name") ?? ""
        return .record([
            "id": .string(c.string("country_code") ?? ""), "name": .string(name), "sortName": .string(name),
            "hidden": .bool(c.bool("is_hidden")), "flag": .string(c.string("flag_emoji") ?? ""),
            "dialingCodes": .list(((c["calling_codes"] as? [String]) ?? []).map { .string($0) }),
        ])
    }

    static func codeKind(_ type: String?) -> String {
        switch type {
        case "authenticationCodeTypeTelegramMessage": return "otherSession"
        case "authenticationCodeTypeCall": return "call"
        case "authenticationCodeTypeFlashCall": return "flashCall"
        case "authenticationCodeTypeMissedCall": return "missedCall"
        case "authenticationCodeTypeFragment": return "fragment"
        case "authenticationCodeTypeFirebaseAndroid", "authenticationCodeTypeFirebaseIos": return "firebase"
        default: return "sms"
        }
    }

    private var codeInfo: TDObject? { tdState.type == "authorizationStateWaitCode" ? tdState.object("code_info") : nil }

    private func codeRecord() -> Value {
        guard let info = codeInfo else { return .record(["ready": .bool(false)]) }
        let type = info.object("type")
        let next = info.object("next_type")?.type
        let timeout = Int(info.int("timeout") ?? 0)
        let nextType: Value = next == "authenticationCodeTypeCall" ? .string("call") : next == "authenticationCodeTypeSms" ? .string("sms") : .null
        return .record([
            "ready": .bool(true), "locked": .bool(codeLocked), "error": codeError.map(Value.string) ?? .null,
            "errorRevision": .int(codeErrorRevision), "kind": .string(Self.codeKind(type?.type)),
            "length": .int(Int(type?.int("length") ?? 5)), "number": .string(formatted(info.string("phone_number") ?? "")),
            "emailPattern": .null, "fragmentUrl": type?.string("url").map(Value.string) ?? .null, "nextType": nextType,
            "countdownStart": .double(timeout > 0 ? countdownStart : 0), "timeout": timeout > 0 ? .int(timeout) : .null,
        ])
    }

    private func passwordRecord() -> Value {
        guard tdState.type == "authorizationStateWaitPassword" else { return .record(["ready": .bool(false)]) }
        let hint = tdState.string("password_hint") ?? ""
        return .record([
            "ready": .bool(true), "locked": .bool(passwordLocked), "error": passwordError.map(Value.string) ?? .null,
            "errorRevision": .int(passwordErrorRevision), "hint": hint.isEmpty ? .null : .string(hint), "recoveryFailed": .bool(recoveryFailed),
        ])
    }

    private func emailRecord() -> Value {
        guard let recoveryPattern else { return .record(["ready": .bool(false)]) }
        return .record([
            "ready": .bool(true), "locked": .bool(emailLocked), "error": emailError.map(Value.string) ?? .null,
            "errorRevision": .int(emailErrorRevision), "latestFailure": emailLatest.map(Value.string) ?? .null, "pattern": .string(recoveryPattern),
        ])
    }

    private func qrRecord() -> Value {
        guard step == "token" else { return .record(["ready": .bool(false)]) }
        return .record([
            "ready": .bool(true), "token": qrToken.map(Value.string) ?? .null, "loadingCycle": .int(qrCycle),
            "loadingElapsed": qrElapsed.map(Value.double) ?? .null, "passkeyAvailable": .bool(false),
        ])
    }

    private func signupRecord() -> Value {
        guard tdState.type == "authorizationStateWaitRegistration" else { return .record(["ready": .bool(false)]) }
        return .record(["ready": .bool(true), "locked": .bool(signupLocked), "error": signupError.map(Value.string) ?? .null])
    }

    // MARK: Errors

    static func isFlood(_ error: TDObject) -> Bool {
        let message = error.string("message") ?? ""
        return error.int("code") == 429 || message.hasPrefix("Too Many Requests") || message.hasPrefix("FLOOD_WAIT")
    }

    /// auth.phone's error names for TDLib's answer to setAuthenticationPhoneNumber.
    static func phoneError(_ error: TDObject) -> String {
        if isFlood(error) { return "limitExceeded" }
        switch error.string("message") ?? "" {
        case "PHONE_NUMBER_INVALID": return "invalidPhoneNumber"
        case "PHONE_NUMBER_BANNED": return "phoneBanned"
        case "PHONE_NUMBER_FLOOD": return "phoneLimitExceeded"
        case "PHONE_NUMBER_OCCUPIED": return "" // PhoneChange says it with the number
        case "UPDATE_APP_TO_LOGIN": return "appOutdated"
        default: return "generic"
        }
    }

    static func codeError(_ error: TDObject) -> String {
        if isFlood(error) { return "limitExceeded" }
        switch error.string("message") ?? "" {
        case "PHONE_CODE_INVALID", "PHONE_CODE_EMPTY": return "invalidCode"
        case "PHONE_CODE_EXPIRED": return "codeExpired"
        default: return "generic"
        }
    }

    static func passwordError(_ error: TDObject) -> String {
        if isFlood(error) { return "limitExceeded" }
        return error.string("message") == "PASSWORD_HASH_INVALID" ? "invalidPassword" : "generic"
    }

    static func emailError(_ error: TDObject) -> String {
        if isFlood(error) { return "limitExceeded" }
        switch error.string("message") ?? "" {
        case "CODE_INVALID", "EMAIL_CODE_INVALID", "PASSWORD_RECOVERY_NA": return "invalidCode"
        case "CODE_EXPIRED", "PASSWORD_RECOVERY_EXPIRED", "EMAIL_CODE_EXPIRED": return "expired"
        default: return "generic"
        }
    }

    static func signupError(_ error: TDObject) -> String {
        if isFlood(error) { return "limitExceeded" }
        switch error.string("message") ?? "" {
        case "FIRSTNAME_INVALID": return "invalidFirstName"
        case "LASTNAME_INVALID": return "invalidLastName"
        case "PHONE_CODE_EXPIRED": return "codeExpired"
        default: return "generic"
        }
    }

    // MARK: Phone step

    private func loadCountries() {
        guard !countriesRequested else { return }
        countriesRequested = true
        send(TDObject("getCountries")) { [weak self] result in
            guard let self, result.type == "countries" else { self?.countriesRequested = false; return }
            self.countries = result.objects("countries")
            if self.country == nil, let region = self.regionHint, let match = self.countries.first(where: { $0.string("country_code") == region }) {
                self.select(match, setCode: self.host.secretText("authPhone.code").isEmpty)
            }
            if self.host.secretText("authPhone.code").isEmpty { self.setField("authPhone.code", "+") }
            self.measureCode()
            self.publish("authPhone.state")
        }
    }

    private func digits(_ text: String) -> String { text.filter { $0.isASCII && $0.isNumber } }

    private func callingCodes(_ c: TDObject) -> [String] { (c["calling_codes"] as? [String]) ?? [] }

    private func select(_ c: TDObject, setCode: Bool) {
        country = c
        countryResolved = true
        if setCode, let code = callingCodes(c).first {
            setField("authPhone.code", "+" + code)
        }
        measureCode()
    }

    private func setField(_ name: String, _ text: String) {
        editing = true
        host.setSecretText(name, text)
        editing = false
    }

    private func measureCode() {
        // The Mac sizes the code field to its text (14-point digits are about 8.5 points wide).
        let text = host.secretText("authPhone.code")
        codeWidth = text.isEmpty ? 36 : max(12, Double(text.count) * 8.6 + 2)
    }

    /// The country whose calling code starts the digits, longest code first; nil when none does.
    /// Several countries share a code (+7, +1): TDLib's number info names the one the digits belong to
    /// (`number` is the rest of the number, when typed).
    func country(forCode code: String, number: String = "") -> TDObject? {
        guard !code.isEmpty else { return nil }
        let matches = countries.filter { callingCodes($0).contains(code) }
        if matches.count > 1, let info = phoneInfo(code + number), let id = info.object("country")?.string("country_code"),
           let match = matches.first(where: { $0.string("country_code") == id }) {
            return match
        }
        if let country, callingCodes(country).contains(code) { return country }
        return matches.first(where: { !$0.bool("is_hidden") }) ?? matches.first
    }

    /// A field of the phone step changed (`alkuAuth.edited`).
    public func edited(_ field: String) {
        guard !editing else { return }
        if field == "number" {
            let number = host.secretText("authPhone.number")
            if number.hasPrefix("+") {
                // A whole number pasted into the number field: the code goes to its field.
                let all = digits(number)
                if let split = splitCode(all) {
                    setField("authPhone.code", "+" + split.code)
                    setField("authPhone.number", split.rest)
                    if let c = country(forCode: split.code, number: split.rest) { country = c; countryResolved = true }
                }
            } else if let c = country(forCode: digits(host.secretText("authPhone.code")), number: digits(number)) {
                // +1 then 416…: Canada, not the United States.
                country = c
            }
            typed = !host.secretText("authPhone.number").isEmpty
        } else {
            let code = digits(host.secretText("authPhone.code"))
            if code.count > 4 {
                // Typing on past the code: the rest goes to the number.
                let split = splitCode(code) ?? (String(code.prefix(4)), String(code.dropFirst(4)))
                setField("authPhone.code", "+" + split.code)
                setField("authPhone.number", split.rest + host.secretText("authPhone.number"))
                if let c = country(forCode: split.code, number: split.rest) { country = c }
                countryResolved = true
                host.focus("phoneNumber")
            } else {
                // The Mac's code field always starts with "+".
                if host.secretText("authPhone.code") != "+" + code { setField("authPhone.code", "+" + code) }
                country = country(forCode: code, number: digits(host.secretText("authPhone.number")))
                countryResolved = !code.isEmpty
            }
            typed = !host.secretText("authPhone.number").isEmpty
        }
        measureCode()
        if !phoneError.isEmpty { phoneError = "" }
        publish("authPhone.state")
    }

    /// Splits digits into the longest known calling code and the rest.
    func splitCode(_ all: String) -> (code: String, rest: String)? {
        for length in stride(from: min(4, all.count), through: 1, by: -1) {
            let code = String(all.prefix(length))
            if countries.contains(where: { callingCodes($0).contains(code) }) { return (code, String(all.dropFirst(length))) }
        }
        return nil
    }

    func selectCountry(_ id: String) {
        guard let c = countries.first(where: { $0.string("country_code") == id }) else { return }
        select(c, setCode: true)
        host.focus("phoneNumber")
        publish("authPhone.state")
    }

    /// "+7 999 123 45 67", as TDLib formats the number for its country.
    func formatted(_ digits: String) -> String {
        guard !digits.isEmpty else { return "" }
        if let info = phoneInfo(digits), info.type == "phoneNumberInfo", let code = info.string("country_calling_code"), !code.isEmpty,
           let number = info.string("formatted_phone_number"), !number.isEmpty {
            return "+\(code) \(number)"
        }
        return "+" + digits
    }

    func submitPhone() {
        guard !phoneLocked else { return }
        let number = digits(host.secretText("authPhone.code")) + digits(host.secretText("authPhone.number"))
        guard number.count >= 4 else {
            phoneError = "invalidPhoneNumber"
            host.shake("phoneNumber")
            publish("authPhone.state")
            return
        }
        if let other = otherAccounts.first(where: { digits($0.info?.phone ?? "") == number }) {
            setPrompt("alreadyAuthorized", value: other.name)
            return
        }
        if change != nil { return sendCode(number) }
        setPrompt("confirmPhone", value: formatted(number), secondary: number)
    }

    private func setPrompt(_ kind: String, value: String = "", secondary: String = "") {
        promptId += 1
        prompt = ["id": .int(promptId), "kind": .string(kind), "value": .string(value), "secondary": .string(secondary)]
        publishRoot()
    }

    func sendCode(_ number: String) {
        phoneLocked = true
        phoneError = ""
        publish("authPhone.state")
        let settings: [String: Any] = ["@type": "phoneNumberAuthenticationSettings", "allow_flash_call": false, "allow_missed_call": false,
                                       "is_current_phone_number": false, "has_unknown_phone_number": false, "allow_sms_retriever_api": false,
                                       "authentication_tokens": [String]()]
        send(TDObject("setAuthenticationPhoneNumber", ["phone_number": number, "settings": settings])) { [weak self] result in
            guard let self, result.type == "error" else { return }
            self.phoneLocked = false
            self.phoneError = Self.phoneError(result)
            self.publish("authPhone.state")
        }
    }

    // MARK: Code step

    public func submitCode() {
        guard !codeLocked, let info = codeInfo else { return }
        let code = host.secretText("authCode.code")
        let length = Int(info.object("type")?.int("length") ?? 0)
        guard !code.isEmpty, length == 0 || code.count >= length else {
            host.shake("code")
            return
        }
        codeLocked = true
        publish("authCode.state")
        send(TDObject("checkAuthenticationCode", ["code": code])) { [weak self] result in
            guard let self, result.type == "error" else { return }
            self.codeLocked = false
            self.codeError = Self.codeError(result)
            self.codeErrorRevision += 1
            self.publish("authCode.state")
        }
    }

    func codeEdited() {
        if codeError != nil { codeError = nil; publish("authCode.state") }
        // The Mac submits a code as soon as all its digits are typed.
        let length = Int(codeInfo?.object("type")?.int("length") ?? 0)
        if length > 0, host.secretText("authCode.code").count == length { submitCode() }
    }

    func changeNumber() {
        if let onChangeNumber { return onChangeNumber() }
        localStep = "phone"
        codeLocked = false
        publishAll()
    }

    func resendCode() {
        send(TDObject("resendAuthenticationCode", ["reason": ["@type": "resendCodeReasonUserRequest"]])) { [weak self] result in
            guard let self, result.type == "error" else { return }
            self.codeError = Self.codeError(result)
            self.codeErrorRevision += 1
            self.publish("authCode.state")
        }
    }

    // MARK: Password and recovery

    func submitPassword() {
        let password = host.secretText("authPassword.password")
        guard !passwordLocked, !password.isEmpty else { return }
        passwordLocked = true
        publish("authPassword.state")
        send(TDObject("checkAuthenticationPassword", ["password": password])) { [weak self] result in
            guard let self, result.type == "error" else { return }
            self.passwordLocked = false
            self.passwordError = Self.passwordError(result)
            self.passwordErrorRevision += 1
            self.publish("authPassword.state")
        }
    }

    func passwordEdited() {
        guard passwordError != nil || passwordLocked else { return }
        passwordError = nil
        publish("authPassword.state")
    }

    func forgotPassword() {
        if recoveryFailed || !tdState.bool("has_recovery_email_address") {
            recoveryFailed = true
            publish("authPassword.state")
            setPrompt(tdState.bool("has_recovery_email_address") ? "resetAccount" : "recoveryMailFailed")
            return
        }
        send(TDObject("requestAuthenticationPasswordRecovery")) { [weak self] result in
            guard let self else { return }
            if result.type == "error" {
                self.recoveryFailed = true
                self.publish("authPassword.state")
                self.setPrompt("recoveryMailFailed")
            } else {
                self.recoveryPattern = result.string("email_address_pattern") ?? self.tdState.string("recovery_email_address_pattern") ?? ""
                self.emailError = nil
                self.publishAll()
            }
        }
    }

    func submitRecovery() {
        let code = host.secretText("authEmail.code")
        guard !emailLocked else { return }
        guard code.count >= 6 else { host.shake("code"); return }
        emailLocked = true
        publish("authEmail.state")
        send(TDObject("recoverAuthenticationPassword", ["recovery_code": code, "new_password": "", "new_hint": ""])) { [weak self] result in
            guard let self, result.type == "error" else { return }
            self.emailLocked = false
            self.emailError = Self.emailError(result)
            self.emailLatest = self.emailError
            self.emailErrorRevision += 1
            self.publish("authEmail.state")
        }
    }

    /// Deletes the account on the server (Forgot password ▸ Reset account), as the Mac does after its confirmation.
    func resetAccount() {
        send(TDObject("deleteAccount", ["reason": "Forgot password", "password": ""])) { [weak self] result in
            if result.type == "error" { self?.setPrompt("unknownError") }
        }
    }

    // MARK: QR

    func startQr() {
        localStep = "token"
        qrToken = nil
        qrCycle += 1
        qrStarted = Date().timeIntervalSince1970
        qrElapsed = nil
        publishAll()
        let ids = otherAccounts.compactMap { $0.info?.userId }
        send(TDObject("requestQrCodeAuthentication", ["other_user_ids": ids])) { [weak self] result in
            guard let self, result.type == "error" else { return }
            self.localStep = "phone"
            self.publishAll()
            self.setPrompt(Self.isFlood(result) ? "unknownError" : "unknownError")
        }
    }

    func cancelQr() {
        localStep = "phone"
        publishAll()
    }

    // MARK: Sign-up

    func signUp(first: String, last: String, photo: String) {
        guard !signupLocked else { return }
        signupLocked = true
        signupError = nil
        signupPhoto = photo.isEmpty ? nil : photo
        publish("authSignup.state")
        send(TDObject("registerUser", ["first_name": first, "last_name": last, "disable_notification": false])) { [weak self] result in
            guard let self, result.type == "error" else { return }
            self.signupLocked = false
            self.signupError = Self.signupError(result)
            self.publish("authSignup.state")
        }
    }

    /// Starts over at the phone step (the close button's "Cancel logging in?").
    func cancelLogin() {
        localStep = tdState.type == "authorizationStateWaitTdlibParameters" ? nil : "phone"
        phoneError = ""
        codeError = nil
        passwordError = nil
        qrToken = nil
        recoveryPattern = nil
        publishAll()
    }

    // MARK: Libraries

    private func source(_ libraries: LoomLibraries, _ name: String) {
        libraries.implementSource(name) { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[name, default: [:]][id] = emit
            emit(self.record(name))
            if name == "authPhone.state" { self.loadCountries() }
            return { [weak self] in self?.emitters[name]?.removeValue(forKey: id) }
        }
    }

    private func action(_ libraries: LoomLibraries, _ name: String, _ body: @escaping (AuthFlow, [Value], LoomCall) -> Void) {
        libraries.implementAction(name) { [weak self] args, call in
            if let self { body(self, args, call) }
            call.reply()
        }
    }

    /// The libraries of the sign-in documents, `ui` included (the dialogs the steps ask for).
    public static let libraryNames = ["auth", "authUpdate", "authPhone", "authCode", "authPassword", "authEmail", "authQr", "authSignup",
                                      "alkuAuth", "ui", "time"]

    public func install(into libraries: LoomLibraries) {
        for name in ["auth.state", "authPhone.state", "authCode.state", "authPassword.state", "authEmail.state", "authQr.state", "authSignup.state"] {
            source(libraries, name)
        }
        libraries.implementSource("authUpdate.status") { _, _, emit in emit(.record(["phase": .string("unavailable"), "ages": .bool(false)])); return {} }
        action(libraries, "authUpdate.install") { _, _, _ in }
        // auth.root
        action(libraries, "auth.openProxy") { flow, _, _ in flow.host.openProxy() }
        action(libraries, "auth.activate") { _, _, _ in }
        action(libraries, "auth.applyLanguage") { flow, args, _ in flow.host.applyLanguage(args.first?.text ?? "") }
        action(libraries, "auth.removeAuth") { flow, _, _ in flow.host.cancelAdding() }
        action(libraries, "auth.cancelLogin") { flow, _, _ in flow.cancelLogin() }
        action(libraries, "auth.sendCode") { flow, args, _ in flow.sendCode(args.first?.text ?? "") }
        action(libraries, "auth.switchToAccount") { flow, args, _ in flow.host.switchTo(args.first?.text ?? "") }
        action(libraries, "auth.performAccountReset") { flow, _, _ in flow.resetAccount() }
        action(libraries, "auth.showAlreadyAuthorized") { flow, args, call in
            let event = args.first?.text ?? ""
            flow.host.alert("", flow.strings("Login.PhoneNumberAlreadyAuthorized"),
                            [("ok", flow.strings("Modal.OK"), false), ("switch", flow.strings("Login.PhoneNumberAlreadyAuthorized.Switch"), false)]) { pick in
                if pick == "switch", !event.isEmpty { call.send(event, []) }
            }
        }
        action(libraries, "auth.showConnectionError") { flow, args, call in
            let event = args.first?.text ?? ""
            flow.host.alert(flow.strings("Login.ConnectionError.Header"), flow.strings("Login.ConnectionError.Info"),
                            [("retry", flow.strings("Login.ConnectionError.TryAgain"), false), ("proxy", flow.strings("Login.ConnectionError.UseProxy"), false)]) { pick in
                guard let pick, !event.isEmpty else { return }
                call.send(event, [.int(pick == "retry" ? 0 : 1)])
            }
        }
        action(libraries, "auth.showSmsAppError") { flow, args, call in
            let event = args.first?.text ?? ""
            flow.host.alert("", flow.strings("Login.Sms.AppErr"), [("ok", flow.strings("Modal.OK"), false), ("site", flow.strings("Login.Sms.AppErr.GotoSite"), false)]) { pick in
                if pick == "site", !event.isEmpty { call.send(event, []) }
            }
        }
        action(libraries, "auth.showAlert") { flow, args, _ in
            flow.host.alert(args.first?.text ?? "", args.dropFirst().first?.text ?? "", [("ok", flow.strings("Modal.OK"), false)]) { _ in }
        }
        action(libraries, "auth.openExternal") { flow, args, _ in flow.host.openURL(args.first?.text ?? "") }
        // auth.phone
        action(libraries, "authPhone.selectCountry") { flow, args, _ in flow.selectCountry(args.first?.text ?? "") }
        action(libraries, "authPhone.submit") { flow, _, _ in flow.submitPhone() }
        action(libraries, "authPhone.qr") { flow, _, _ in flow.startQr() }
        action(libraries, "authPhone.passkey") { _, _, _ in }
        action(libraries, "alkuAuth.edited") { flow, args, _ in flow.edited(args.first?.text ?? "") }
        action(libraries, "alkuAuth.submit") { flow, _, _ in flow.submitPhone() }
        // auth.code
        action(libraries, "authCode.submit") { flow, _, _ in flow.submitCode() }
        action(libraries, "authCode.clear") { flow, _, _ in flow.host.setSecretText("authCode.code", "") }
        action(libraries, "authCode.edit") { flow, _, _ in flow.codeEdited() }
        action(libraries, "authCode.changeNumber") { flow, _, _ in flow.changeNumber() }
        action(libraries, "authCode.resend") { flow, _, _ in flow.resendCode() }
        action(libraries, "authCode.openLink") { flow, args, _ in flow.host.openURL(args.first?.text ?? "") }
        // auth.password, auth.email
        action(libraries, "authPassword.submit") { flow, _, _ in flow.submitPassword() }
        action(libraries, "authPassword.edit") { flow, _, _ in flow.passwordEdited() }
        action(libraries, "authPassword.forgot") { flow, _, _ in flow.forgotPassword() }
        action(libraries, "authEmail.submit") { flow, _, _ in flow.submitRecovery() }
        action(libraries, "authEmail.edit") { flow, _, _ in
            if flow.emailError != nil { flow.emailError = nil; flow.publish("authEmail.state") }
        }
        action(libraries, "authEmail.reset") { flow, _, _ in flow.setPrompt("emailReset") }
        // auth.qr
        action(libraries, "authQr.cancel") { flow, _, _ in flow.cancelQr() }
        action(libraries, "authQr.passkey") { _, _, _ in }
        // auth.signup
        action(libraries, "authSignup.submit") { flow, args, _ in
            flow.signUp(first: args.first?.text ?? "", last: args.dropFirst().first?.text ?? "", photo: args.dropFirst(2).first?.text ?? "")
        }
        action(libraries, "authSignup.pickPhoto") { flow, args, call in
            let event = args.first?.text ?? ""
            flow.host.pickPhoto { path in
                guard let path, !event.isEmpty else { return }
                call.send(event, [.string(path), .string("")])
                call.send(event, [.string(path), .string("authPhoto:" + path)])
            }
        }
        action(libraries, "authSignup.removePhoto") { flow, _, _ in flow.signupPhoto = nil }
        installDialogs(libraries)
    }

    /// The `ui` functions the sign-in documents call, shown by the host.
    private func installDialogs(_ libraries: LoomLibraries) {
        action(libraries, "ui.confirm") { flow, args, call in
            // ui.confirm(event, title, text, button, destructive, cancel)
            let event = args.first?.text ?? ""
            let title = args.count > 1 ? (args[1] == .null ? "AlkuGram" : args[1].text) : "AlkuGram"
            let text = args.count > 2 ? args[2].text : ""
            let ok = args.count > 3 ? args[3].text : flow.strings("Modal.OK")
            let red = args.count > 4 ? args[4].isTruthy : false
            let cancel = args.count > 5 && !args[5].text.isEmpty ? args[5].text : flow.strings("Modal.Cancel")
            flow.host.alert(title, text, [("ok", ok, red), ("cancel", cancel, false)]) { pick in
                if pick == "ok", !event.isEmpty { call.send(event, []) }
            }
        }
        action(libraries, "ui.info") { flow, args, _ in
            flow.host.alert("AlkuGram", args.first?.text ?? "", [("ok", flow.strings("Modal.OK"), false)]) { _ in }
        }
        action(libraries, "ui.alert") { flow, args, call in
            let event = args.count > 2 ? args[2].text : ""
            let button = args.count > 1 && !args[1].text.isEmpty ? args[1].text : flow.strings("Modal.OK")
            flow.host.alert("AlkuGram", args.first?.text ?? "", [("ok", button, false)]) { _ in if !event.isEmpty { call.send(event, []) } }
        }
        action(libraries, "ui.menu") { flow, args, call in
            let event = args.first?.text ?? ""
            guard case let .list(items)? = args.dropFirst().first else { return }
            let entries = items.compactMap { item -> (id: String, title: String)? in
                guard case let .record(r) = item, let id = r["id"], let title = r["title"] else { return nil }
                return (id.text, title.text)
            }
            flow.host.menu(entries) { id in if !event.isEmpty { call.send(event, [.string(id)]) } }
        }
        action(libraries, "ui.shake") { flow, args, _ in flow.host.shake(args.first?.text ?? "") }
        action(libraries, "ui.shakeWhole") { flow, args, _ in flow.host.shake(args.first?.text ?? "") }
        action(libraries, "ui.focus") { flow, args, _ in flow.host.focus(args.first?.text ?? "") }
        for name in ["pass", "unfocus", "beep", "toast", "success"] { action(libraries, "ui." + name) { _, _, _ in } }
    }
}
