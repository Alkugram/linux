#if WALLET
import AppAnalytics
import ChatCore
import ChatMessageContent
import ChatModeTypes
import FeatureNavigation
import Foundation
import HTMLBubbles
import InputDataUI
import LoomCore
import LoomUI
import PeerInfoUI
import PlatformServices
import SceneEffects
import SettingsUI
import StarsUI
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramLinks
import TelegramUtils
import WalletContext
import WalletUI
import WidgetSandbox

extension AccountContextProtocol {
    var walletContext: WalletContext? { (self as? any AppAccountContext)?.wallet?.context }
}

private func onchainAddress(_ context: any AccountContextProtocol) -> String? {
    guard case let .wallet(info)? = context.walletContext?.stateValue.phase else { return nil }
    return info.address
}

private func withWallet<Input>(_ action: AppAction<Input, Void>, _ handler: @escaping (any AccountContextProtocol, WalletContext, Input) -> Void) {
    AppActions.register(action) { context, input in
        if let wallet = context.walletContext { handler(context, wallet, input) }
    }
}

extension WidgetRequestFailure: @retroactive WalletWidgetFailure {}

private extension WalletCall {
    var checked: WalletWidgetCall {
        switch self {
        case let .sendTransaction(transaction, data): (method, data, transaction.json)
        case let .signData(signature, data): (method, data, signature.json)
        }
    }
}

public extension AppHooks {
    static func installWallet() {
        WalletLoomScreens.register()
        LoomMediaControl.bundledAnimations["walletNoResults"] = { walletResourceURL("ChatListNoResults", withExtension: "tgs") }
        installWalletScreens()
        installWalletSettings()
        installWalletGifts()
        installWalletChat()
    }

    static func walletBalance(_ context: any AppAccountContext) -> Signal<Int64?, NoError> {
        walletLogoutWarningBalance(walletContext: context.walletContext, appConfiguration: context.appConfiguration)
    }

    static func walletAddress(_ text: String) -> String? { normalizedWalletAddress(text) }

    internal static let walletImages: [String: TelegramLoomImages.Spec] = {
        let accent = TelegramLoomImages.Tint.derived(walletDefaultAccent(for:)), white = TelegramLoomImages.Tint.fixed(.white)
        var table: [String: TelegramLoomImages.Spec] = [
            "icon.Wallet_TransactionGram.accent": .namedAsset("Wallet_TransactionGram", accent),
            "icon.walletStakingWithdrawal": .namedAsset("WalletStakingWithdrawal", accent),
            "icon.walletKeyUpdate": .namedAsset("WalletTransactionKeyLarge", white),
            "icon.walletAddressInfo": .namedAsset("WalletAddressInfo", accent),
            "icon.walletStakingEarnings": .namedAsset("WalletStakingEarnings", white),
            "icon.walletTransactionKey": .namedAsset("WalletTransactionKey", white),
            "icon.walletStakingMinus": .made { _ in Hosts.current.symbol("minus.circle.fill", color: .white, size: 17, weight: .regular) },
            "icon.walletStakingPlus": .made { Hosts.current.symbol("plus.circle.fill", color: $0.underSelectedColor, size: 17, weight: .regular) },
        ]
        for name in ["Fast", "Cheap", "Verified", "Send", "Trade", "Store", "Useful", "Hidden", "Warning", "Shield"] {
            table["icon.Wallet_Info" + name] = .namedAsset("Wallet_Info" + name, accent)
        }
        return table
    }()

    private static func installWalletScreens() {
        WalletUIHooks.install(.init(
            walletContext: { $0.walletContext },
            giftReviewHeader: { TransferUniqueGiftHeader.region(gift: $0, context: $1, transferType: .onchainConfirmation(""), close: $2) },
            onrampNavigation: { context, url in
                let link = inApp(for: url.nsstring, context: context, openInfo: { peerId, _, messageId, action in context.pushChat(peerId, focus: .init(messageId: messageId), action: action) })
                guard case .followResolvedName = link else { return nil }
                return { execute(inapp: link, window: context.window) }
            },
            syncPasscodeCredential: syncWalletPasscode
        ), withWalletAvailability: withWalletAvailability)
        AppActions.register(.walletOpenGiftCraft, openWalletGiftCraft)
    }

    private static func installWalletSettings() {
        AppActions.register(.featureHasWallet) { context, _ in context.walletContext != nil }
        AppActions.register(.settingsWithWalletAvailability, withWalletAvailability)
        AppActions.register(.settingsShowWallet) { context, input in
            WalletUI.showWallet(context: context, walletContext: context.walletContext, for: input.0 ?? context.window, morphRegion: input.1.map { source in { source()?.appKitView.map { .init(view: $0, rect: $0.bounds) } } })
        }
        AppActions.register(.settingsWalletBalance) { context, _ in context.walletContext?.settingsBalance ?? .single(nil) }
        withWallet(.peerInfoSendMoney) { showWalletSendMoney(context: $0, walletContext: $1, peer: EnginePeer($2.0), analyticsContext: $2.1) }
        AppActions.register(.peerInfoPreloadPeerCard) { preloadWalletPeerCard(context: $0, card: $1) }
        withWallet(.peerInfoShowPeerBalance) { showWalletPeerBalance(context: $0, walletContext: $1, peer: EnginePeer($2.0), morphSource: $2.1, analyticsContext: $2.2) }
    }

    private static func installWalletGifts() {
        StarsHooks.onchainGiftTransferAddress = { WalletContext.transferAddress(from: $0) }
        AppActions.register(.starsGiftTransferBlockchainOption) { context, input in
            giftTransferBlockchainOption(context: context, window: input.0, gift: input.1, reference: input.2, profileGiftsContext: input.3, analyticsContext: input.4, walletAddress: { onchainAddress(context) },
                                         openWallet: { WalletUI.showWallet(context: context, walletContext: context.walletContext, for: input.0, analyticsContext: input.4, opensCollectibles: true) },
                                         openLink: { execute(inapp: .external(link: $0, false)) })
        }
        AppActions.register(.starsCanManageOnchainGift) { WalletUI.canManageOnchainGift(peerId: $0.peerId, gift: $1, walletAddress: onchainAddress($0)) }
        AppActions.register(.starsCanMakeOnchainGiftOffer) { WalletUI.canMakeStarGiftOnchainOffer(context: $0, gift: $1) }
        AppActions.register(.starsOpenMarketplaceWallet) { context, window in
            guard let wallet = context.walletContext else { return context.showStars(currency: .ton, in: window) }
            WalletUI.showWallet(context: context, walletContext: wallet, for: window)
        }
        AppActions.register(.starsDepositForOnchainGiftOffer) { WalletUI.depositForOnchainGiftOffer(context: $0, window: $1.0, required: $1.1) }
        AppActions.register(.starsSendOnchainGiftOffer) { WalletUI.sendStarGiftOnchainOffer(context: $0, window: $1.0, gift: $1.1, amount: $1.2, duration: $1.3, fundingForm: $1.4) }
        AppActions.register(.starsResolveOnchainGiftOffer) { WalletUI.resolveStarGiftOnchainOffer(context: $0, messageId: $1.0, decision: $1.1) }
        AppActions.register(.starsBuyCraftGift) { WalletUI.buyCraftGift(context: $0, window: $1.0, gift: $1.1, ready: $1.2) }
        AppActions.register(.starsPerformOnchainGiftAction) { WalletUI.performOnchainGiftWalletAction(context: $0, window: $1.0, gift: $1.1, action: $1.2, submitted: $1.3, failed: $1.4) }
        AppActions.register(.starsGiftMoveToGiftsAction) { context, input in
            let gift = input.1
            guard case let .address(address) = gift.owner, let wallet = context.walletContext, WalletContext.isSelfTransfer(recipient: address, walletAddress: onchainAddress(context)) else { return nil }
            return { WalletUI.walletMoveCollectibleToGifts(context: context, walletContext: wallet, collectible: nil, slug: gift.slug, name: "\(gift.title) #\(gift.number)", window: input.0) }
        }
    }

    private static func installWalletChat() {
        ChatNavigationHooks.widgetWalletAvailable = widgetWalletAvailable
        HTMLWidgetWallet.openProfile = { context, bot, call, complete in openProfileWidgetWallet(context: context, bot: bot, call: call.checked) { complete($0.map(WidgetRequestAnswer.init(result:))) } }
        HTMLWidgetWallet.open = { context, message, call, complete in openWidgetWallet(context: context, message: EngineMessage(message), call: call.checked) { complete($0.map(WidgetRequestAnswer.init(result:))) } }
    }

    private static func withWalletAvailability(_ context: any AccountContextProtocol, _ completion: @escaping (Bool) -> Void) {
        guard let wallet = (context as? any AppAccountContext)?.wallet else { return completion(false) }
        wallet.whenAvailable(context, completion)
    }
}
#else
import InputDataUI
import SwiftSignalKit

public extension AppHooks {
    static func installWallet() {}

    static func walletBalance(_ context: any AppAccountContext) -> Signal<Int64?, NoError> { .single(nil) }

    static func walletAddress(_ text: String) -> String? { nil }

    internal static let walletImages: [String: TelegramLoomImages.Spec] = [:]
}
#endif
