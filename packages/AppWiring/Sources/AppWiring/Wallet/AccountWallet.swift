import InputDataUI
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramEngineBackend
#if WALLET
import FeatureScreensUI
import Foundation
import PlatformServices
import WalletContext
import WalletUI

public final class AccountWallet {
    public let availability: ValuePromise<Bool>
    let context: WalletContext
    private let refresh = MetaDisposable()
    private var isRefreshing = false, connect: WalletConnectRequests?

    public init(engine: TelegramEngine, shared: any AppShared & SharedAccountContextProtocol) {
        let account = engine.account, availability = ValuePromise<Bool>(ignoreRepeated: true)
        self.availability = availability
        context = WalletContext(
            engine: engine,
            storageNamespace: "telegram.\(account.testingEnvironment ? "test" : "production").\(UInt64(bitPattern: account.peerId.toInt64()))",
            applicationInForeground: Self.applicationIsVisible,
            accountIsCurrent: shared.activeAccounts |> map { $0.primary?.id == account.id } |> distinctUntilChanged,
            networkAvailable: combineLatest(account.networkState, availability.get()) |> map { state, isAvailable in
                if case .waitingForNetwork = state { return false }
                return isAvailable
            } |> distinctUntilChanged,
            applicationIsPasscodeLocked: shared.isPasscodeLocked,
            log: { Logger.shared.log("WalletContext", $0) }
        )
    }

    public func connect(_ account: any AppAccountContext) {
        context.setAuthorizationPresenter { [weak account] in try await requestWalletPasscodeAuthorization(context: account, request: $0) }
        connect = WalletConnectRequests(account, wallet: context)
    }

    public func close() {
        refresh.dispose()
        connect?.close()
        connect = nil
    }

    func whenAvailable(_ account: any AccountContextProtocol, _ completion: @escaping (Bool) -> Void) {
        guard !isRefreshing else { return }
        guard !account.appConfiguration.isWalletAvailable else { return completion(true) }
        isRefreshing = true
        let configuration = account.engine.accountData.refreshedAppConfiguration() |> map(Optional.init) |> timeout(5, queue: .mainQueue(), alternate: .single(nil)) |> deliverOnMainQueue
        refresh.set(configuration.start(next: { [weak self, weak account] configuration in
            guard let self, let account else { return }
            isRefreshing = false
            completion((configuration ?? account.appConfiguration).isWalletAvailable)
        }))
    }

    private static var applicationIsVisible: Signal<Bool, NoError> {
        Signal { subscriber in
            let application = Platform.current.application, update = {
                subscriber.putNext(!application.isHidden && application.openWindows.contains {
                    let state = application.windowState($0)
                    return state.isOrderedIn && !state.isMinimized
                })
            }
            let events: [PlatformApplicationEvent] = [.didHide, .didUnhide, .didBecomeActive, .windowDidMiniaturize, .windowDidDeminiaturize]
            let observation = NotificationCenter.default.observe(events.map(application.notification)) { update() }
            Queue.mainQueue().async(update)
            return ActionDisposable { observation.cancel() }
        } |> distinctUntilChanged
    }
}

public extension LoomAppDataAccountHooks {
    mutating func connectWallet(_ context: any AppAccountContext) {
        guard let wallet = context.wallet?.context else { return }
        features = WalletFeatures(context: context)
        walletProtection = PasscodeCredentialHooks.shared.walletProtection() |> map { $0.map { (enabled: $0.enabled, biometricsEnabled: $0.biometricsEnabled) } }
        walletBalance = deferred { [weak wallet] in wallet?.refreshedBalance ?? .single(nil) }
    }
}
#else

public final class AccountWallet {
    public let availability = ValuePromise<Bool>(ignoreRepeated: true)

    public init?(engine: TelegramEngine, shared: any AppShared & SharedAccountContextProtocol) { return nil }

    public func connect(_ account: any AppAccountContext) {}

    public func close() {}
}

public extension LoomAppDataAccountHooks {
    mutating func connectWallet(_ context: any AppAccountContext) {}
}
#endif
