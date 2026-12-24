import AlkuCore
import Foundation
import LoomCore
import LoomUI

/// Settings ▸ Passcode (settings.passcode_settings) and its form (settings.passcode: set, change, turn off), over PasscodeStore.
/// What is typed stays in the form's secret fields.
extension SettingsLibrary {
    private static let titles = ["install": "PasscodeController.Install.Title", "change": "PasscodeController.Change.Title", "disable": "PasscodeController.Disable.Title"]

    func openPasscode() { onPush?("settings.passcode_settings", "Telegram.PasscodeSettingsViewController", [:]) }

    /// The passcode changed (its store tells the host): Privacy and the page show it.
    public func passcodeChanged() { publish(["privacySecurity.state", "passcodeSettings.state"]) }

    func installPasscode(_ libraries: LoomLibraries) {
        // There is no Touch ID and no wallet here: their rows stay hidden.
        source(libraries, "passcodeSettings.state") { [weak self] _ in
            let store = self?.passcode
            return .record(["ready": .bool(true), "hasPasscode": .bool(store?.isSet == true), "timeout": store?.timeout.map { .int($0) } ?? .null,
                            "biometric": .bool(false), "useTouchId": .bool(false), "walletAvailable": .bool(false), "walletProtection": .null,
                            "walletBiometricsAvailable": .bool(false), "encryption": .string(self?.encryption() ?? "")])
        }
        action(libraries, "passcodeSettings.open") { [weak self] args in
            if args.first?.text == "encrypt" { self?.onEncrypt?(); return }
            guard let mode = args.first?.text, let title = Self.titles[mode] else { return }
            self?.onPush?("settings.passcode", title, ["mode": .string(mode), "interactive": .bool(true), "encrypted": .bool(["passcode", "keyring", "file"].contains(self?.encryption() ?? ""))])
        }
        action(libraries, "passcodeSettings.setTimeout") { [weak self] args in
            let seconds = args.first?.asInt ?? -1
            self?.passcode?.timeout = seconds < 0 ? nil : seconds
        }
        action(libraries, "passcodeSettings.setTouchId") { _ in }
        source(libraries, "passcode.walletProtectionEnabled") { _ in .bool(false) }

        func secret(_ call: LoomCall, _ name: String) -> String { (call.origin as? LoomView)?.secretField("passcode." + name).text ?? "" }
        libraries.implementAction("passcode.measure") { _, call in
            call.send("measured", [.int(passcodeStrength(secret(call, "new")))])
            call.reply()
        }
        libraries.implementAction("passcode.checkNew") { args, call in
            let new = secret(call, "new"), again = secret(call, "again")
            call.send(args.first?.text ?? "", [.bool(new.isEmpty), .bool(again.isEmpty), .bool(new != again), .bool(false), .bool(false)])
            call.reply()
        }
        libraries.implementAction("passcode.verifyCurrent") { [weak self] args, call in
            let event = args.first?.text ?? ""
            call.reply()
            guard let store = self?.passcode else { call.send(event, [.bool(false)]); return }
            // While tries wait, `apply` says for how long.
            store.check(secret(call, "current")) { answer in
                if case .wrong = answer { call.send(event, [.bool(false)]) } else { call.send(event, [.bool(true)]) }
            }
        }
        libraries.implementAction("passcode.apply") { [weak self] args, call in
            let event = args.first?.text ?? "", mode = (call.origin as? LoomView)?.runtime.value(of: "mode")?.text ?? ""
            let current = secret(call, "current"), new = secret(call, "new")
            func answer(_ status: String, _ seconds: Int = 0) {
                if status == "saved", let view = call.origin as? LoomView { for name in ["current", "new", "again"] { view.secretField("passcode." + name).clear() } }
                call.send(event, [.string(status), .int(seconds)])
            }
            call.reply()
            guard let store = self?.passcode, mode != "install" || !store.isSet else { answer("failed"); return }
            if mode == "install" { store.set(new) { answer($0 ? "saved" : "failed") }; return }
            // Checked again here: the field may have changed since `verifyCurrent`.
            store.check(current) { result in
                switch result {
                case .wrong: answer("invalidCode")
                case let .wait(seconds): answer("cooldown", seconds)
                case .right:
                    if mode == "change" { store.set(new) { answer($0 ? "saved" : "failed") } } else { store.turnOff { answer($0 ? "saved" : "failed") } }
                }
            }
        }
    }
}
