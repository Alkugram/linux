import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The two-step password typed in Settings, kept in memory only while its pages are open.
final class TwoStepSession {
    var password = ""
    var newPassword = ""
    func clear() { password = ""; newPassword = "" }
}

/// Settings ▸ Two-Step Verification (settings.twostep, .entry, .reset) and the sign-in email (passkeys.setup_email). What is
/// typed stays in the documents' secret fields and in `TwoStepSession`; the documents and the log never see it.
extension SettingsLibrary {
    // MARK: Two-step verification

    /// The pages are gone: nothing typed there stays in memory.
    public func forgetPasswords() { twoStep.clear() }

    private func pendingEmail(_ state: TDObject) -> Value {
        guard let info = state.object("recovery_email_address_code_info") else { return .null }
        let length = Int(info.int("length") ?? 0)
        return .record(["pattern": .string(info.string("email_address_pattern") ?? ""), "codeLength": length > 0 ? .int(length) : .null])
    }

    func twoStepRecord(_ state: TDObject) -> Value {
        guard state.bool("has_password") else { return .record(["set": .bool(false), "pendingEmail": pendingEmail(state), "resetAt": .int(0)]) }
        let reset = Int(state.int("pending_reset_date") ?? 0)
        return .record(["set": .bool(true), "hint": .string(state.string("password_hint") ?? ""), "hasRecoveryEmail": .bool(state.bool("has_recovery_email_address")),
                        "hasSecureValues": .bool(state.bool("has_passport_data")), "resetAt": .int(reset)])
    }

    /// TDLib's refusal in the documents' words.
    private static func problem(_ error: TDObject) -> String {
        let text = error.string("message") ?? ""
        if error.int("code") == 429 || text.contains("FLOOD") { return "limitExceeded" }
        if text.contains("PASSWORD_HASH_INVALID") || text.contains("PASSWORD_INVALID") { return "invalidPassword" }
        if text.contains("NOT_ALLOWED") { return "emailNotAllowed" }
        if text.contains("TOKEN_INVALID") { return "invalidEmailToken" }
        if text.contains("CODE_INVALID") || text.contains("CODE_EMPTY") { return "invalidCode" }
        if text.contains("EXPIRED") { return "expired" }
        if text.contains("EMAIL") && text.contains("INVALID") { return "invalidEmail" }
        if text.contains("TIMEOUT") || text.lowercased().contains("timeout") { return "timeout" }
        return "generic"
    }

    /// Sends a request of these pages: `then` gets the answer, or nil and what went wrong ("limitExceeded", "invalidCode"…).
    private func ask(_ request: TDObject, _ then: @escaping (_ answer: TDObject?, _ problem: String) -> Void) {
        account.client.send(request) { result in
            guard result.type == "error" else { then(result, ""); return }
            FileHandle.standardError.write(Data("alkugram: \(request.type): \(result.string("message") ?? "")\n".utf8))
            then(nil, Self.problem(result))
        }
    }

    /// A page's answer to an event; TDLib's new password state is what Privacy shows.
    private func keepPassword(_ state: TDObject?) {
        guard let state, state.type == "passwordState" else { return }
        server["privacy.password"] = state
        publish(["privacySecurity.state"])
    }

    private func secret(_ call: LoomCall, _ name: String) -> String { (call.origin as? LoomView)?.secretField(name).text ?? "" }

    private func resetReply(_ result: TDObject?) -> Value {
        func reply(_ name: String, _ at: Int64 = 0) -> Value {
            let date = at == 0 ? "" : ChatListLibrary.formatDate(Int(at), now: Date()) + ", " + TimeFormat.messageTime(Int(at))
            return .record(["result": .string(name), "at": .int(Int(at)), "date": .string(date), "fullDate": .string(date)])
        }
        switch result?.type {
        case "resetPasswordResultOk": return reply("done")
        case "resetPasswordResultPending": return reply("waiting", result?.int("pending_reset_date") ?? 0)
        case "resetPasswordResultDeclined": return reply("limit", result?.int("retry_date") ?? 0)
        default: return reply("error")
        }
    }

    private func changeReply(_ state: TDObject?, _ problem: String) -> Value {
        guard let state else { return .record(["error": .string(problem == "invalidEmail" || problem == "emailNotAllowed" ? "invalidEmail" : "generic")]) }
        return .record(["error": .string(""), "result": .string("password"), "pendingEmail": pendingEmail(state)])
    }

    private static func password(_ old: String, _ new: String, hint: String = "", email: String = "") -> TDObject {
        TDObject("setPassword", ["old_password": old, "new_password": new, "new_hint": hint, "set_recovery_email_address": !email.isEmpty,
                                 "new_recovery_email_address": email])
    }

    func installPassword(_ libraries: LoomLibraries) {
        /// An action whose first argument is the event that gets its answer.
        func event(_ name: String, _ body: @escaping (_ args: [Value], _ call: LoomCall, _ answer: @escaping ([Value]) -> Void) -> Void) {
            libraries.implementAction("twoStep." + name) { args, call in
                let name = args.first?.text ?? ""
                body(args, call) { call.send(name, $0) }
                call.reply()
            }
        }
        func configuration(_ answer: @escaping ([Value]) -> Void) {
            ask(TDObject("getPasswordState")) { [weak self] state, _ in
                guard let self, let state else { return }
                self.keepPassword(state)
                answer([self.twoStepRecord(state)])
            }
        }
        event("configuration") { _, _, answer in configuration(answer) }
        event("check") { [weak self] _, call, answer in
            guard let self else { return }
            let password = self.secret(call, "twoStep.password")
            self.ask(TDObject("getRecoveryEmailAddress", ["password": password])) { [weak self] email, problem in
                guard let self, let email else { answer([.record(["error": .string(problem)])]); return }
                self.ask(TDObject("getPasswordState")) { [weak self] state, _ in
                    guard let self else { return }
                    self.twoStep.password = password
                    self.keepPassword(state)
                    answer([.record(["error": .string(""), "email": .string(email.string("recovery_email_address") ?? ""),
                                     "hasSecureValues": .bool(state?.bool("has_passport_data") ?? false), "pendingEmail": state.map(self.pendingEmail) ?? .null])])
                }
            }
        }
        event("confirmEmail") { [weak self] args, _, answer in
            self?.ask(TDObject("checkRecoveryEmailAddressCode", ["code": args[1].text])) { [weak self] state, problem in
                self?.keepPassword(state)
                answer([.string(problem == "limitExceeded" ? "flood" : problem)])
            }
        }
        event("disable") { [weak self] _, _, answer in
            guard let self else { return }
            self.ask(Self.password(self.twoStep.password, "")) { [weak self] state, problem in
                if state != nil { self?.twoStep.clear() }
                self?.keepPassword(state)
                answer([.string(problem)])
            }
        }
        event("abort") { [weak self] _, _, answer in
            self?.ask(TDObject("cancelRecoveryEmailAddressVerification")) { [weak self] state, problem in
                if state != nil { self?.twoStep.clear() }
                self?.keepPassword(state)
                answer([.string(problem)])
            }
        }
        event("recoveryCode") { [weak self] _, _, answer in
            self?.ask(TDObject("requestPasswordRecovery")) { info, problem in
                answer([.string(problem), .string(info?.string("email_address_pattern") ?? "")])
            }
        }
        event("recover") { [weak self] args, _, answer in
            // An empty new password turns two-step verification off, as the page says.
            self?.ask(TDObject("recoverPassword", ["recovery_code": args[1].text, "new_password": "", "new_hint": ""])) { [weak self] state, problem in
                if state != nil { self?.twoStep.clear() }
                self?.keepPassword(state)
                answer([.string(problem)])
            }
        }
        event("reset") { [weak self] _, _, answer in
            self?.ask(TDObject("resetPassword")) { [weak self] result, _ in
                guard let self else { return }
                self.reloadPassword()
                answer([self.resetReply(result)])
            }
        }
        event("declineReset") { [weak self] _, _, answer in
            self?.ask(TDObject("cancelPasswordReset")) { result, _ in if result != nil { configuration(answer) } }
        }
        action(libraries, "twoStep.forgetNew") { [weak self] _ in self?.twoStep.newPassword = "" }
        libraries.implementAction("twoStep.holdPassword") { [weak self] _, call in
            guard let self else { return }
            self.twoStep.newPassword = self.secret(call, "twoStep.value")
            call.reply()
        }
        event("matchPassword") { [weak self] _, call, answer in
            guard let self else { return }
            answer([.bool(self.secret(call, "twoStep.value") == self.twoStep.newPassword)])
        }
        event("setPassword") { [weak self] args, _, answer in
            guard let self else { return }
            let new = self.twoStep.newPassword
            guard !new.isEmpty else { answer([.record(["error": .string("generic")])]); return } // an empty one would turn it off
            self.ask(Self.password(args[1].isTruthy ? self.twoStep.password : "", new, hint: args[2].text, email: args[3].text)) { [weak self] state, problem in
                guard let self else { return }
                if state != nil {
                    self.twoStep.password = new
                    self.twoStep.newPassword = ""
                }
                self.keepPassword(state)
                answer([self.changeReply(state, problem)])
            }
        }
        event("setEmail") { [weak self] args, _, answer in
            guard let self else { return }
            self.ask(TDObject("setRecoveryEmailAddress", ["password": self.twoStep.password, "new_recovery_email_address": args[1].text])) { [weak self] state, problem in
                self?.keepPassword(state)
                answer([self?.changeReply(state, problem) ?? .null])
            }
        }
        action(libraries, "twoStep.show") { [weak self] args in
            guard let document = args.first?.text, document.hasPrefix("settings.twostep"), args.count > 1, case let .record(state) = args[1] else { return }
            let title = args.count > 4 && !args[4].isNull ? args[4].text : nil
            let fields = Dictionary(uniqueKeysWithValues: zip(state.keys, state.values))
            self?.onPush?(document, title ?? (document.hasSuffix(".reset") ? "TwoStepAuth.RecoveryTitle" : "PrivacySettings.TwoStepVerification"), fields)
            if args.count > 2, args[2].isTruthy { self?.onReplaceFlow?("settings.twostep") }
        }
    }

    // MARK: Sign-in email

    /// Settings ▸ Login Email: the address, then the code Telegram sent there.
    func openLoginEmail() {
        let pattern = server["privacy.password"]?.string("login_email_address_pattern") ?? ""
        let modal = modals?.open("passkeys.setup_email", state: ["hasPattern": .bool(!pattern.isEmpty)], libraries: ["loginEmail"], implement: { [weak self] in
            self?.installLoginEmail($0)
        }) { [weak self] _ in self?.reloadPassword() }
        modal?.view.handle("appear")
    }

    static func isEmail(_ text: String) -> Bool {
        text.range(of: "^[A-Z0-9a-z._%+-]+@[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)*\\.[A-Za-z]{2,}$", options: .regularExpression) != nil
    }

    private func installLoginEmail(_ libraries: LoomLibraries) {
        libraries.implement("loginEmail.isValid") { args in .bool(Self.isEmail(args.first?.text ?? "")) }
        libraries.implement("loginEmail.hasURLHostOrScheme") { args in
            let url = URL(string: args.first?.text ?? "")
            return .bool(url?.host != nil || url?.scheme != nil)
        }
        /// A source that sends its request once per attempt and answers {attempt, status, …}.
        func attempt(_ name: String, _ request: @escaping ([Value], LoomCall) -> TDObject?, _ sent: String, _ fields: @escaping (TDObject) -> [String: Value]) {
            libraries.implementSource("loginEmail." + name) { [weak self] args, call, emit in
                guard let self, let number = args.first?.asInt, number > 0, let request = request(args, call) else { emit(.null); return {} }
                var cancelled = false
                self.ask(request) { answer, problem in
                    guard !cancelled else { return }
                    var record: [String: Value] = ["attempt": .int(number), "status": .string(answer == nil ? (problem == "expired" ? "codeExpired" : problem) : sent)]
                    if let answer { record.merge(fields(answer)) { $1 } }
                    emit(.record(record))
                }
                return { cancelled = true }
            }
        }
        attempt("sendCode", { args, _ in
            args.count > 1 && !args[1].text.isEmpty ? TDObject("setLoginEmailAddress", ["new_login_email_address": args[1].text]) : nil
        }, "sent") { ["email": .string($0.string("email_address_pattern") ?? ""), "length": .int(max(1, Int($0.int("length") ?? 6)))] }
        attempt("verifyCode", { [weak self] _, call in
            let code = self?.secret(call, "loginEmail.code") ?? ""
            return code.isEmpty ? nil : TDObject("checkLoginEmailAddressCode", ["code": ["@type": "emailAddressAuthenticationCode", "code": code]])
        }, "verified") { _ in [:] }
        action(libraries, "loginEmail.trackCodeScreen") { _ in }
    }
}
