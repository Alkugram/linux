import AlkuGramBase
import InputDataUI
import PasscodeCore
import SwiftSignalKit
import TelegramContext
import WalletContext

@available(macOS 10.15, *)
private func makeWalletPasscodePrompt(
    rootPath: String,
    namespace: String,
    lifetime: PasscodeSession.Lifetime,
    biometrics: Bool,
    session: Atomic<PasscodeSession?>,
    syncPasscodeCredential: @escaping (String, String) -> Void,
    authenticateBiometricsPrompt: @escaping (String, PasscodeSession.Lifetime, String, @escaping (PasscodeSession?) -> Void) -> Void
) -> WalletUIAuthorizationPrompt {
    let verify: (String, @escaping (WalletUIPasscodeVerification) -> Void) -> Void = { code, completion in
        Queue.concurrentDefaultQueue().async {
            let result: WalletUIPasscodeVerification
            do {
                syncPasscodeCredential(code, rootPath)
                let value = try PasscodeCredentialStore.shared.verify(code, scope: .resource(namespace: namespace), lifetime: lifetime)
                session.swap(value)?.invalidate()
                result = .authorized
            } catch PasscodeError.invalidCode {
                result = .invalidCode
            } catch let PasscodeError.cooldown(seconds) {
                result = .cooldown(seconds)
            } catch {
                result = .unavailable
            }
            Queue.mainQueue().async {
                completion(result)
            }
        }
    }
    let authenticateBiometrics: ((@escaping (WalletUIPasscodeVerification) -> Void) -> Void)?
    if biometrics {
        authenticateBiometrics = { completion in
            authenticateBiometricsPrompt(namespace, lifetime, L.wallet.biometricsConfirmAccess) { value in
                let result: WalletUIPasscodeVerification
                if let value {
                    session.swap(value)?.invalidate()
                    result = .authorized
                } else {
                    result = .cancelled
                }
                Queue.mainQueue().async {
                    completion(result)
                }
            }
        }
    } else {
        authenticateBiometrics = nil
    }
    return WalletUIAuthorizationPrompt(verify: verify, authenticateBiometrics: authenticateBiometrics)
}

@available(macOS 10.15, *)
public func requestWalletPasscodeAuthorization(context: (any AccountContextProtocol)?, request: WalletAuthorizationRequest) async throws -> PasscodeSession {
    guard let context, let hooks = WalletUIHooks.shared else {
        throw PasscodeError.cancelled
    }
    if request.reason == "TON Connect", !WalletConfiguration.with(appConfiguration: context.appConfiguration).isAvailable {
        throw PasscodeError.cancelled
    }
    let settings = try walletProtectionSettings()
    guard settings.passcode != nil else {
        return try await requestWalletProtectionChoice(context: context, request: request)
    }
    let rootPath = context.sharedContext.accountManager.basePath.nsstring.deletingLastPathComponent
    let window = context.window
    let session = Atomic<PasscodeSession?>(value: nil)
    let prompt = makeWalletPasscodePrompt(
        rootPath: rootPath,
        namespace: request.namespace,
        lifetime: request.lifetime,
        biometrics: settings.enabled && settings.biometricsEnabled,
        session: session,
        syncPasscodeCredential: hooks.syncPasscodeCredential,
        authenticateBiometricsPrompt: hooks.authenticateBiometrics
    )
    let presentation = Atomic<(cancelled: Bool, dismiss: (() -> Void)?)>(value: (false, nil))
    return try await withTaskCancellationHandler(operation: {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PasscodeSession, Error>) in
            Queue.mainQueue().async {
                if presentation.with({ $0.cancelled }) {
                    continuation.resume(throwing: PasscodeError.cancelled)
                    return
                }
                let dismiss = presentWalletAuthorization(prompt, window: window, completion: { authorized in
                    _ = presentation.modify { ($0.cancelled, nil) }
                    if authorized, let value = session.swap(nil) {
                        continuation.resume(returning: value)
                    } else {
                        session.swap(nil)?.invalidate()
                        continuation.resume(throwing: PasscodeError.cancelled)
                    }
                })
                _ = presentation.modify { ($0.cancelled, dismiss) }
            }
        }
    }, onCancel: {
        let dismiss = presentation.modify { (true, $0.dismiss) }.dismiss
        Queue.mainQueue().async {
            dismiss?()
        }
    })
}

/// The secrets of a computer without a protected keychain open only after the person has set a passcode or refused one.
@available(macOS 10.15, *)
private func requestWalletProtectionChoice(context: any AccountContextProtocol, request: WalletAuthorizationRequest) async throws -> PasscodeSession {
    let store = PasscodeCredentialStore.shared
    guard try store.needsProtectionChoice() else {
        throw PasscodeError.authenticationRequired
    }
    let refusesPasscode = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        Queue.mainQueue().async {
            let pending = Atomic<CheckedContinuation<Bool, Never>?>(value: continuation)
            LoomAppUI.ask(WalletProtectionWords.text, title: WalletProtectionWords.title, ok: WalletProtectionWords.next, option: WalletProtectionWords.refuse,
                          for: context.window, closed: { pending.swap(nil)?.resume(returning: false) }) { answer in
                pending.swap(nil)?.resume(returning: answer.ok && answer.checked)
                if answer.ok, !answer.checked {
                    openWalletSettingsPage("settings.passcode_settings", context: context, state: ["installsForWallet": .bool(true)])
                }
            }
        }
    }
    guard refusesPasscode else {
        throw PasscodeError.cancelled
    }
    try Task.checkCancellation()
    try store.continueWithoutPasscode()
    return try store.unprotectedSession(namespace: request.namespace, lifetime: request.lifetime)
}

private enum WalletProtectionWords {
    static var title: String { alkuL("Защитите кошелёк", "Protect Your Wallet") }
    static var text: String {
        alkuL("Код-пароль приложения защищает ключ кошелька на этом компьютере и подтверждает переводы. Без него кошельком сможет воспользоваться любой, кто войдёт в вашу учётную запись на компьютере.\n\nПосле установки код-пароля повторите действие.",
              "The app's passcode protects the key of your wallet on this computer and confirms transfers. Without it, anyone who can use your account on this computer can use the wallet.\n\nAfter you set the passcode, repeat what you were doing.")
    }
    static var next: String { alkuL("Продолжить", "Continue") }
    static var refuse: String { alkuL("Не устанавливать код-пароль", "Don't set a passcode") }
}
