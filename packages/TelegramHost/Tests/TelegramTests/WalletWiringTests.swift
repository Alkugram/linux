#if WALLET
import AppWiring
import BuildConfig
import FeatureScreensUI
import Foundation
import PasscodeCore
import PlatformServices
import SwiftSignalKit
import TelegramContext
@testable import TelegramStart
import XCTest

final class WalletWiringTests: XCTestCase {
    private final class Keyring: PlatformSecrets {
        var kept: [String: [String: Data]] = [:], failure: PlatformSecretsError?

        func services(prefix: String) throws -> [String] { try check(kept.keys.filter { $0.hasPrefix(prefix) }.sorted()) }
        func accounts(service: String) throws -> [String] { try check(kept[service]?.keys.sorted() ?? []) }
        func read(service: String, account: String) throws -> Data? { try check(kept[service]?[account]) }
        func add(_ secret: Data, service: String, account: String) throws { kept[service, default: [:]][account] = try check(secret) }
        func replace(_ secret: Data, service: String, account: String) throws -> Bool { try check(kept[service, default: [:]].updateValue(secret, forKey: account) != nil) }
        func remove(service: String, account: String) throws {
            _ = try check(0)
            kept[service]?[account] = nil
            if kept[service]?.isEmpty == true { kept[service] = nil }
        }

        private func check<Result>(_ result: Result) throws -> Result {
            if let failure { throw failure }
            return result
        }
    }

    private var folder: URL!
    private let keyring = Keyring()

    override func setUpWithError() throws { folder = try newFolder() }

    override func tearDown() {
        AppEncryptionParameters.setDeviceKeyProvider(nil, owner: false)
        AppEncryptionParameters.setTransactionResolver { nil }
    }

    private func open() throws -> AppEncryptionParameters {
        WalletSecrets.open(in: folder, scope: try DatabaseKey.account(in: folder))
        return try DatabaseKey.open(in: folder, secrets: keyring) { XCTFail($0) }.key
    }

    private func result(_ work: (@escaping PasscodeCredentialSyncCompletion) -> Void) -> PasscodeCredentialSyncError? {
        var failure: PasscodeCredentialSyncError?
        let finished = expectation(description: "answer")
        work {
            if case let .failure(error) = $0 { failure = error }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 60)
        return failure
    }

    func testARemovedFolderTakesItsWalletsOutOfTheKeyring() throws {
        _ = try open()
        let scope = try DatabaseKey.account(in: folder), used = try XCTUnwrap(PasscodeEnvironment.shared.keychainScope)
        let service = PasscodeKeychainScope.service("org.telegram.ton-wallet.sealed").replacingOccurrences(of: used, with: scope)
        let other = "org.telegram.scoped.\(UUID().uuidString)/org.telegram.ton-wallet.sealed"
        for name in [service, other] { try keyring.add(Data([1]), service: name, account: "made up") }
        keyring.failure = .cancelled
        XCTAssertFalse(DatabaseKey.forget(in: folder, secrets: keyring))
        keyring.failure = nil
        XCTAssertNotNil(keyring.kept[service])
        XCTAssertTrue(DatabaseKey.forget(in: folder, secrets: keyring))
        XCTAssertEqual(Array(keyring.kept.keys), [other])
    }

    func testThePasscodeOfTheAppAlsoProtectsTheWallet() throws {
        let key = try open(), store = PasscodeCredentialStore.shared
        let hooks = AppHooks.passcodes(rootPath: { [folder] in folder?.path }, encryption: { key })
        XCTAssertNil(try store.managedReference())
        XCTAssertNil(result { hooks.passcodeInstalled("1234", $0) })
        XCTAssertNoThrow(try store.verify("1234", scope: .settings).invalidate())
        XCTAssertThrowsError(try store.verify("4321", scope: .settings))
        XCTAssertNotNil(result { hooks.passcodeChanged("4321", "567890", $0) })
        XCTAssertNil(result { hooks.passcodeChanged("1234", "567890", $0) })
        XCTAssertThrowsError(try store.verify("1234", scope: .settings))
        XCTAssertNoThrow(try store.verify("567890", scope: .settings).invalidate())
        let locked = try DatabaseKey.open(in: folder, secrets: keyring) { XCTFail($0) }
        XCTAssertNil(locked.encryption)
        XCTAssertNotNil(result { hooks.passcodeDisabled("1234", $0) })
        XCTAssertNil(result { hooks.passcodeDisabled("567890", $0) })
        XCTAssertNotNil(try DatabaseKey.open(in: folder, secrets: keyring) { XCTFail($0) }.encryption)
    }

    func testABiometricLockIsRefused() throws {
        let key = try open(), hooks = AppHooks.passcodes(rootPath: { [folder] in folder?.path }, encryption: { key })
        XCTAssertNotNil(result { hooks.setWalletBiometrics(true, "1234", $0) })
    }
}
#endif
