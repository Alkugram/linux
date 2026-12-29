import AccountTestSupport
import Foundation
import InputDataUI
import LoomCore
import PlatformServices
@testable import PasscodeCore
@testable import WalletContext
@testable import WalletUI
import XCTest

private final class MemorySecrets: SecretsFileAccess {
    private var data: Data?

    func contents() -> Data? { data }
    func save(_ data: Data) { self.data = data }
    func remove() { data = nil }
    func locked<Value>(_ body: () throws -> Value) throws -> Value { try body() }
}

private final class MemoryKeyring: PlatformSecrets {
    private let lock = NSLock()
    private var kept: [String: [String: Data]] = [:]

    func services(prefix: String) -> [String] { lock.withLock { kept.keys.filter { $0.hasPrefix(prefix) }.sorted() } }
    func accounts(service: String) -> [String] { lock.withLock { kept[service]?.keys.sorted() ?? [] } }
    func read(service: String, account: String) -> Data? { lock.withLock { kept[service]?[account] } }
    func add(_ secret: Data, service: String, account: String) { lock.withLock { kept[service, default: [:]][account] = secret } }
    func replace(_ secret: Data, service: String, account: String) -> Bool { lock.withLock { kept[service, default: [:]].updateValue(secret, forKey: account) != nil } }
    func remove(service: String, account: String) { lock.withLock { kept[service]?[account] = nil } }
}

@available(macOS 10.15, *)
final class WalletPasscodeAuthorizationTests: WalletUITestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let request = WalletAuthorizationRequest(id: UUID(), namespace: "wallet-test", reason: "recoveringPhrase", lifetime: .ownerManaged)
    private var context: WalletTestContext!
    private var asked = 0

    override func setUpWithError() throws {
        WalletTestTheme.install()
        context = WalletTestContext(try OfflineAccount.open(at: root.path).account)
        PasscodeSecrets.use(SecretsFile(file: MemorySecrets()))
        PasscodeSession.setApplicationAvailable(true)
        WalletUIHooks.install(.init(walletContext: { _ in nil }, giftReviewHeader: { _, _, _ in fatalError() }, onrampNavigation: { _, _ in nil }, syncPasscodeCredential: { _, _ in }))
    }

    override func tearDown() {
        LoomAsk.presentProvider = nil
        WalletUIHooks.shared = nil
        PasscodeSecrets.use(SecretsFile(file: MemorySecrets()))
        LoomModals.closeAll(in: context.window)
        context = nil
        OfflineAccount.removeAccountDirectory(root)
        super.tearDown()
    }

    private func answer(_ button: String, checked: Bool, dismissed: Bool = false) {
        LoomAsk.presentProvider = { [unowned self] _, _, _, _, _, _, closed, reply in
            asked += 1
            reply(LoomAsk.answer(button: button, checked: checked, dismissed: dismissed))
            closed?()
        }
    }

    private func isWallet(_ phase: WalletContext.Phase) -> Bool {
        if case .wallet = phase { return true }
        return false
    }

    private func assertCancelled(line: UInt = #line) async throws {
        do {
            try await requestWalletPasscodeAuthorization(context: context, request: request).invalidate()
            XCTFail("the wallet opened", line: line)
        } catch PasscodeError.cancelled {
        }
        XCTAssertFalse(try PasscodeCredentialStore.shared.hasChosenProtection(), line: line)
    }

    func testAuthorizationWithoutAnAccountCancels() async throws {
        do {
            let session = try await requestWalletPasscodeAuthorization(context: nil, request: request)
            session.invalidate()
            XCTFail("Expected cancellation without an account")
        } catch PasscodeError.cancelled {
        }
    }

    func testOnlyAnExplicitRefusalOpensTheWalletWithoutAPasscode() async throws {
        answer("cancel", checked: true)
        try await assertCancelled()
        answer("cancel", checked: false, dismissed: true)
        try await assertCancelled()
        answer("ok", checked: false)
        try await assertCancelled()
        XCTAssertEqual(asked, 3)

        answer("ok", checked: true)
        let session = try await requestWalletPasscodeAuthorization(context: context, request: request)
        XCTAssertEqual(session.lifetime, .ownerManaged)
        XCTAssertNoThrow(try PasscodeCredentialStore.shared.validate(session, scope: .resource(namespace: request.namespace)))
        XCTAssertFalse(try PasscodeCredentialStore.shared.needsProtectionChoice())
    }

    func testAnOperationAsksForTheChoiceOnce() async throws {
        let authorization = WalletAuthorizationContext(namespace: request.namespace)
        authorization.setAvailable(true)
        authorization.setPresenter { [context] in try await requestWalletPasscodeAuthorization(context: context, request: $0) }
        answer("ok", checked: true)
        for _ in 0 ..< 2 { authorization.finish(try await authorization.beginSession(id: UUID(), reason: "")) }
        XCTAssertEqual(asked, 1)
    }

    func testAWalletWaitingForTheChoiceIsNotActivatedAgainAndAgain() async throws {
        let state = WalletContext.State(phase: .restoring, balance: .idle, transactions: WalletContext.TransactionsState(items: [], offset: 0, canLoadMore: false, isLoadingMore: false, error: nil),
                                        pendingTransfers: [], activeOperation: nil)
        let output = WalletContextOutput(initialState: state) { _ in }, authorization = WalletAuthorizationContext(namespace: request.namespace)
        authorization.setAvailable(true)
        let impl = WalletContextImpl(engine: context.engine, storageNamespace: request.namespace, authorization: authorization, initialState: state, output: output, logger: WalletLogger { _ in },
                                     storage: WalletEngineStorage(namespace: request.namespace, secrets: WalletSecrets(secrets: MemoryKeyring())))
        await impl.restoreStoredState(nil, removeInvalidEntry: false)
        await impl.receiveServerWalletState(.ready(backupEnabled: true, canExportPhrase: true, canEnableBackup: false, address: WalletSamples.own, publicKey: Data(repeating: 1, count: 32), balance: 0), revision: 1)
        let end = Date().addingTimeInterval(20)
        while await !isWallet(impl.currentState.phase), Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
        let phase = await impl.currentState.phase, first = await impl.activationGeneration
        XCTAssertTrue(isWallet(phase), "\(phase)")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let last = await impl.activationGeneration
        XCTAssertEqual(first, last)
        await impl.shutdown()
    }
}
