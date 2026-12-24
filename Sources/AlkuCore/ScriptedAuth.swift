import Foundation
import TDClient

/// A stand-in for TDLib's sign-in, for tests and for screenshots of every sign-in step without a real account
/// (Telegram's test servers have refused their documented test codes). It answers the authorization requests the way
/// TDLib does — `ok` or an `error`, then `updateAuthorizationState` objects — following a fixed script:
///
/// - a number of fewer than 7 digits is `PHONE_NUMBER_INVALID`; one ending in 0000 is flood-limited;
/// - the code is 12345 (or `ScriptedAuthServer.code`); anything else is `PHONE_CODE_INVALID`;
/// - after the code, a number ending in 2 asks for the password `secret` (hint "pet's name", recovery code 123456),
///   one ending in 3 is a new account that signs up, any other is signed in;
/// - a QR request shows a `tg://login?token=…` link (`approveQr()` signs in as if a phone scanned it).
///
/// Other requests go to `forward` (a real TDLib client, for the countries list) or fail.
public final class ScriptedAuthServer {
    public static let code = "12345"
    public static let password = "secret"
    public static let recoveryCode = "123456"

    public var onState: ((TDObject) -> Void)?
    public var forward: ((TDObject, @escaping (TDObject) -> Void) -> Void)?
    public private(set) var state = TDObject("authorizationStateWaitTdlibParameters")
    public private(set) var phone = ""
    public private(set) var registered: (first: String, last: String)?
    private var recoveryRequested = false
    private var qrRound = 0

    public init() {}

    public func start() {
        set(TDObject("authorizationStateWaitPhoneNumber"))
    }

    private func set(_ state: TDObject) {
        self.state = state
        onState?(state)
    }

    static func error(_ code: Int, _ message: String) -> TDObject {
        TDObject("error", ["code": code, "message": message])
    }

    private func codeState(type: String, length: Int, next: String?) -> TDObject {
        var info: [String: Any] = ["@type": "authenticationCodeInfo", "phone_number": phone,
                                   "type": ["@type": type, "length": length], "timeout": 60]
        if let next { info["next_type"] = ["@type": next, "length": length] }
        return TDObject("authorizationStateWaitCode", ["code_info": info])
    }

    private var passwordState: TDObject {
        TDObject("authorizationStateWaitPassword", ["password_hint": "pet's name", "has_recovery_email_address": true,
                                                    "has_passport_data": false, "recovery_email_address_pattern": "a***@example.com"])
    }

    /// Answers one request as TDLib would; state changes follow the answer.
    public func send(_ request: TDObject, completion: ((TDObject) -> Void)? = nil) {
        let ok = TDObject("ok")
        func reply(_ answer: TDObject, then next: TDObject? = nil) {
            completion?(answer)
            if let next { set(next) }
        }
        switch request.type {
        case "setAuthenticationPhoneNumber":
            let digits = (request.string("phone_number") ?? "").filter(\.isNumber)
            guard ["authorizationStateWaitPhoneNumber", "authorizationStateWaitCode", "authorizationStateWaitPassword",
                   "authorizationStateWaitRegistration"].contains(state.type) else {
                return reply(Self.error(400, "Call to setAuthenticationPhoneNumber unexpected"))
            }
            if digits.count < 7 { return reply(Self.error(400, "PHONE_NUMBER_INVALID")) }
            if digits.hasSuffix("0000") { return reply(Self.error(429, "Too Many Requests: retry after 300")) }
            phone = digits
            recoveryRequested = false
            reply(ok, then: codeState(type: digits.hasSuffix("1") ? "authenticationCodeTypeTelegramMessage" : "authenticationCodeTypeSms",
                                      length: 5, next: "authenticationCodeTypeCall"))
        case "resendAuthenticationCode":
            guard state.type == "authorizationStateWaitCode" else { return reply(Self.error(400, "Call to resendAuthenticationCode unexpected")) }
            reply(ok, then: codeState(type: "authenticationCodeTypeSms", length: 5, next: nil))
        case "checkAuthenticationCode":
            guard state.type == "authorizationStateWaitCode" else { return reply(Self.error(400, "Call to checkAuthenticationCode unexpected")) }
            guard request.string("code") == Self.code else { return reply(Self.error(400, "PHONE_CODE_INVALID")) }
            if phone.hasSuffix("2") {
                reply(ok, then: passwordState)
            } else if phone.hasSuffix("3") {
                reply(ok, then: TDObject("authorizationStateWaitRegistration", ["terms_of_service": ["@type": "termsOfService",
                    "text": ["@type": "formattedText", "text": "Terms"], "min_user_age": 0, "show_popup": false]]))
            } else {
                reply(ok, then: TDObject("authorizationStateReady"))
            }
        case "checkAuthenticationPassword":
            guard state.type == "authorizationStateWaitPassword" else { return reply(Self.error(400, "Call to checkAuthenticationPassword unexpected")) }
            guard request.string("password") == Self.password else { return reply(Self.error(400, "PASSWORD_HASH_INVALID")) }
            reply(ok, then: TDObject("authorizationStateReady"))
        case "requestAuthenticationPasswordRecovery":
            guard state.type == "authorizationStateWaitPassword" else { return reply(Self.error(400, "Call to requestAuthenticationPasswordRecovery unexpected")) }
            recoveryRequested = true
            reply(TDObject("emailAddressAuthenticationCodeInfo", ["email_address_pattern": "a***@example.com", "length": 6]))
        case "recoverAuthenticationPassword":
            guard recoveryRequested else { return reply(Self.error(400, "PASSWORD_RECOVERY_NA")) }
            guard request.string("recovery_code") == Self.recoveryCode else { return reply(Self.error(400, "CODE_INVALID")) }
            reply(ok, then: TDObject("authorizationStateReady"))
        case "registerUser":
            guard state.type == "authorizationStateWaitRegistration" else { return reply(Self.error(400, "Call to registerUser unexpected")) }
            let first = (request.string("first_name") ?? "").trimmingCharacters(in: .whitespaces)
            if first.isEmpty { return reply(Self.error(400, "FIRSTNAME_INVALID")) }
            registered = (first, request.string("last_name") ?? "")
            reply(ok, then: TDObject("authorizationStateReady"))
        case "requestQrCodeAuthentication":
            guard ["authorizationStateWaitPhoneNumber", "authorizationStateWaitOtherDeviceConfirmation"].contains(state.type) else {
                return reply(Self.error(400, "Call to requestQrCodeAuthentication unexpected"))
            }
            qrRound += 1
            var bytes = [UInt8](repeating: 0, count: 32)
            for i in bytes.indices { bytes[i] = UInt8((i * 37 + qrRound * 101) & 0xff) }
            let token = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            reply(ok, then: TDObject("authorizationStateWaitOtherDeviceConfirmation", ["link": "tg://login?token=" + token]))
        case "logOut":
            reply(ok, then: TDObject("authorizationStateLoggingOut"))
            set(TDObject("authorizationStateClosed"))
        default:
            if let forward { forward(request) { completion?($0) } } else { reply(Self.error(400, "Unsupported by the scripted sign-in")) }
        }
    }

    /// The phone scanned the QR code.
    public func approveQr() {
        guard state.type == "authorizationStateWaitOtherDeviceConfirmation" else { return }
        set(TDObject("authorizationStateReady"))
    }
}
