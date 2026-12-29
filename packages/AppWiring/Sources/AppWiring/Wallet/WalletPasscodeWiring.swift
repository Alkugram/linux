import BuildConfig
import FeatureScreensUI
import Foundation
#if WALLET
import ApiCredentials
import PasscodeCore
import SwiftSignalKit
import WalletContext

private func kind(of code: String) -> PasscodeKind {
    let digits = PasscodeKind.digits4.normalize(code)
    guard digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return .alphanumeric }
    return [4: .digits4, 6: .digits6][digits.count] ?? .alphanumeric
}

private func adopt(_ code: String) throws {
    let store = PasscodeCredentialStore.shared
    switch try store.managedReference() {
    case .none: _ = try store.migrateLegacy(code: code, kind: kind(of: code))
    case .some(.none): _ = try store.setPasscode(code, kind: kind(of: code), session: nil)
    case .some(.some): break
    }
}

private func operation(_ completion: @escaping PasscodeCredentialSyncCompletion, _ body: @escaping () throws -> Void) {
    passcodeCredentialOperation(completion) {
        do { try body() }
        catch PasscodeError.invalidCode { throw PasscodeCredentialSyncError.invalidCode }
        catch let PasscodeError.cooldown(seconds) { throw PasscodeCredentialSyncError.cooldown(seconds) }
    }
}

private struct DatabasePasscode {
    let path: () -> String?

    func encryption(accepting code: String) -> AppEncryptionParameters? {
        guard let path = path(), code != AppEncryptionParameters.defaultKey() else { return nil }
        let encryption = AppEncryptionParameters(path: path)
        guard encryption.hasPasscode() else { return nil }
        encryption.applyPasscode(code)
        return encryption.decrypt() == nil ? nil : encryption
    }

    func settingsSession(_ code: String) throws -> PasscodeSession {
        let database = encryption(accepting: code)
        if database != nil { try? adopt(code) }
        do { return try PasscodeCredentialStore.shared.verify(code, scope: .settings) }
        catch PasscodeError.invalidCode where database != nil {
            throw database?.hasPendingChange() == true ? PasscodeCredentialSyncError.recoveryRequired : .walletPasscodeMismatch
        }
    }

    func resetWallet(_ code: String?) throws {
        guard let path = path() else { throw PasscodeCredentialSyncError.failed }
        if let code {
            guard let database = encryption(accepting: code) else { throw PasscodeCredentialSyncError.invalidCode }
            guard !database.hasPendingChange() else { throw PasscodeCredentialSyncError.recoveryRequired }
            do { return try PasscodeCredentialStore.shared.verify(code, scope: .settings).invalidate() }
            catch PasscodeError.invalidCode, PasscodeError.cooldown {}
            catch { throw PasscodeCredentialSyncError.failed }
        } else {
            let database = AppEncryptionParameters(path: path), isProtected = database.hasPasscode()
            guard !database.hasPendingChange() else { throw PasscodeCredentialSyncError.recoveryRequired }
            guard !isProtected, database.decrypt() != nil else { throw PasscodeCredentialSyncError.failed }
        }
        if try PasscodeCredentialStore.shared.protectionSettings().passcode != nil { try resetWalletLocalSecrets() }
    }
}

public extension AppHooks {
    static func prepareWallet(in folder: URL, scope: String) {
        let store = PasscodeCredentialStore.shared
        try? PasscodeEnvironment.shared.configure(PasscodeConfiguration(appGroupIdentifier: "group." + ApiEnvironment.group, processRole: .mainApp, biometricKeychainService: nil, keychainScope: scope), privateAccessGroup: { "telegram." + ApiEnvironment.group })
        store.configureLock(directory: folder.path)
        AppEncryptionParameters.setTransactionResolver {
            do { return try store.committedDatabaseTransactionId() ?? "" } catch { return nil }
        }
        try? store.resumeCleanup()
    }

    static func syncWalletPasscode(_ code: String, verified encryption: AppEncryptionParameters) {
        Queue.concurrentDefaultQueue().async {
            if encryption.hasPasscode(), encryption.decrypt() != nil { try? adopt(code) }
        }
    }

    internal static func syncWalletPasscode(_ code: String, rootPath: String) {
        if DatabasePasscode(path: { rootPath }).encryption(accepting: code) != nil { try? adopt(code) }
    }

    static func passcodes(rootPath: @escaping () -> String?, encryption: @escaping () -> AppEncryptionParameters?) -> PasscodeCredentialHooks {
        var hooks = PasscodeCredentialHooks.database(rootPath: rootPath, encryption: encryption)
        let database = DatabasePasscode(path: rootPath), store = PasscodeCredentialStore.shared, unlocked = hooks.passcodeUnlocked
        hooks.passcodeInstalled = { code, completion in
            operation(completion) {
                guard code != AppEncryptionParameters.defaultKey() else { throw PasscodeCredentialSyncError.invalidCode }
                try updateDatabasePasscode(rootPath: rootPath(), current: nil, code: code, requestingRotation: true) { transaction in
                    do { _ = try store.setPasscode(code, kind: kind(of: code), session: nil, databaseTransactionId: transaction) }
                    catch PasscodeError.authenticationRequired { throw PasscodeCredentialSyncError.walletPasscodeWithoutDatabasePasscode }
                }
            }
        }
        hooks.passcodeChanged = { current, code, completion in
            operation(completion) {
                guard code != AppEncryptionParameters.defaultKey() else { throw PasscodeCredentialSyncError.invalidCode }
                let session = try database.settingsSession(current)
                defer { session.invalidate() }
                try updateDatabasePasscode(rootPath: rootPath(), current: current, code: code, requestingRotation: true) {
                    _ = try store.setPasscode(code, kind: kind(of: code), session: session, databaseTransactionId: $0)
                }
            }
        }
        hooks.passcodeDisabled = { current, completion in
            operation(completion) {
                let session = try database.settingsSession(current)
                defer { session.invalidate() }
                try updateDatabasePasscode(rootPath: rootPath(), current: current, code: AppEncryptionParameters.defaultKey()) { try store.disablePasscode(session: session, databaseTransactionId: $0) }
            }
        }
        hooks.resetWalletProtection = { current, completion in operation(completion) { try database.resetWallet(current) } }
        hooks.passcodeMigrated = { syncWalletPasscode($0, verified: $1) }
        hooks.passcodeUnlocked = { code, verified in
            unlocked(code, verified)
            syncWalletPasscode(code, verified: verified)
        }
        hooks.walletProtection = {
            (Signal<Void, NoError>.single(()) |> then(store.changes)) |> mapToSignal {
                deferred { .single((try? walletProtectionSettings()).map { PasscodeWalletProtection(enabled: $0.enabled, biometricsEnabled: $0.biometricsEnabled) }) } |> runOn(.concurrentDefaultQueue())
            }
        }
        hooks.setWalletProtection = { isEnabled, code, completion in
            operation(completion) {
                let session = try database.settingsSession(code)
                defer { session.invalidate() }
                try setWalletProtectionEnabled(isEnabled, session: session)
            }
        }
        return hooks
    }
}
#else

public extension AppHooks {
    static func prepareWallet(in folder: URL, scope: String) {}

    static func syncWalletPasscode(_ code: String, verified encryption: AppEncryptionParameters) {}

    static func passcodes(rootPath: @escaping () -> String?, encryption: @escaping () -> AppEncryptionParameters?) -> PasscodeCredentialHooks {
        .database(rootPath: rootPath, encryption: encryption)
    }
}
#endif
