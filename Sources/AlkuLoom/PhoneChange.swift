import AlkuCore
import Foundation
import TDClient

/// Changing the account's phone number with the sign-in's own two steps (`auth.phone`, `auth.code`): AuthFlow runs them,
/// and its requests become TDLib's for a changed number (sendPhoneNumberCode with phoneNumberCodeTypeChange, …).
/// The Mac only says that a phone can do it; its texts for the answers are there all the same (ChangeNumber.…).
public final class PhoneChange {
    public private(set) var flow: AuthFlow!
    /// The step to show: "phone" or "code".
    public var onStep: ((String) -> Void)?
    /// The number is changed; its text for the user.
    public var onDone: ((String) -> Void)?
    /// Something the steps' own error lines cannot say.
    public var onError: ((String) -> Void)?
    private let send: (TDObject, @escaping (TDObject) -> Void) -> Void
    private let strings: Strings
    private var number = ""

    public init(strings: Strings, send: @escaping (TDObject, @escaping (TDObject) -> Void) -> Void) {
        self.send = send
        self.strings = strings
        flow = AuthFlow(send: { [weak self] in self?.request($0, $1) }, strings: strings)
        flow.change = strings("EditAccount.ChangeNumber", fallback: "Change Number")
        flow.onChangeNumber = { [weak self] in self?.start() }
    }

    public func start() { step("phone", TDObject("authorizationStateWaitPhoneNumber")) }

    private func step(_ name: String, _ state: TDObject) {
        flow.apply(state)
        onStep?(name)
    }

    private func request(_ request: TDObject, _ done: @escaping (TDObject) -> Void) {
        switch request.type {
        case "setAuthenticationPhoneNumber":
            number = request.string("phone_number") ?? ""
            send(TDObject("sendPhoneNumberCode", ["phone_number": number, "settings": request.object("settings")?.fields ?? [:],
                                                  "type": ["@type": "phoneNumberCodeTypeChange"]])) { [weak self] in self?.took($0, done) }
        case "resendAuthenticationCode":
            send(TDObject("resendPhoneNumberCode", ["reason": request.object("reason")?.fields ?? [:]])) { [weak self] in self?.took($0, done) }
        case "checkAuthenticationCode":
            send(TDObject("checkPhoneNumberCode", ["code": request.string("code") ?? ""])) { [weak self] result in
                done(result)
                guard let self, result.type == "ok" else { return }
                self.onDone?(self.strings.filled("ChangeNumber.ConfirmCode.Success", [self.flow.formatted(self.number)], fallback: "You have changed your phone number to %@."))
            }
        case "getCountries": send(request, done)
        default: done(TDObject("error", ["code": 400, "message": "not a step of changing the number"]))
        }
    }

    private func took(_ result: TDObject, _ done: (TDObject) -> Void) {
        if result.type == "authenticationCodeInfo" { return step("code", TDObject("authorizationStateWaitCode", ["code_info": result.fields])) }
        if result.string("message") == "PHONE_NUMBER_OCCUPIED" {
            onError?(strings.filled("ChangeNumber.SendData.Error.PhoneNumberOccupied", [flow.formatted(number)], fallback: "The number %@ is already connected to a Telegram account."))
        }
        done(result)
    }
}
