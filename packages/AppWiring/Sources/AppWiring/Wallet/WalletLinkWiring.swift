import SwiftSignalKit
#if WALLET
import ChatModeTypes
import Foundation
import InputDataUI
import LoomCore
import LoomUI
import PlatformServices
import TelegramContext
import TelegramCore
import TelegramLinks
import WalletContext
import WalletUI

private func say(_ text: String, for window: PlatformWindow) { LoomAppUI.toast(text, for: window) }

public extension AppLinks {
    mutating func connectWallet() { wallet = AccountWalletLinks() }
}

private struct AccountWalletLinks: WalletLinks {
    func isConnect(_ link: String) -> Bool { WalletContext.isTonConnectUrl(link) }

    func connects(_ link: String, _ context: any AppAccountContext) -> Bool { context.wallet != nil && isConnect(link) }

    func connect(_ link: String, _ context: any AppAccountContext) {
        whenAvailable(context, window: context.window) { wallet in
            walletEnsureSigningAccess(context: context, walletContext: wallet, window: context.window) { wallet.processTonConnectUrl(link) }
        }
    }

    func transfers(_ link: String) -> Bool { WalletContext.transferAddress(from: link) != nil }

    func transfer(_ link: String, _ resolver: LinkResolver) {
        whenAvailable(resolver.context, window: resolver.window) { present(link, amount: nil, resolver, $0) }
    }

    func send(_ request: ParsedSendGramsLink, _ resolver: LinkResolver) {
        whenAvailable(resolver.context, window: resolver.window) { open(request, resolver, $0) }
    }

    private func whenAvailable(_ context: any AppAccountContext, window: PlatformWindow, _ open: @escaping (WalletContext) -> Void) {
        guard let wallet = context.wallet else { return say(L.inAppLinks.walletUnavailable, for: window) }
        wallet.whenAvailable(context) { [weak wallet] isAvailable in
            guard isAvailable else { return say(L.inAppLinks.walletUnavailable, for: window) }
            if let wallet { open(wallet.context) }
        }
    }

    private func present(_ address: String, amount: Int64?, _ resolver: LinkResolver, _ wallet: WalletContext) {
        var state: [String: Value] = ["initialAddress": .string(address)]
        if let amount { state["initialAmount"] = .int(Int(amount)) }
        LoomScreens.present(WalletLoomScreens.transferScreen(address), context: resolver.context, state: state, native: ["wallet": wallet], window: resolver.window)
    }

    private func open(_ request: ParsedSendGramsLink, _ resolver: LinkResolver, _ wallet: WalletContext) {
        let context = resolver.context, window = resolver.window
        switch request {
        case .invalid: say(L.inAppLinks.invalidWalletLink, for: window)
        case .wallet, .staking: showWallet(context: context, walletContext: wallet, for: window, opensStaking: request == .staking)
        case let .send(recipient, amount):
            switch wallet.stateValue.phase {
            case .empty, .creating, .failed: return showWallet(context: context, walletContext: wallet, for: window)
            case .restoring, .wallet: break
            }
            switch recipient {
            case let .address(address): present(address, amount: amount, resolver, wallet)
            case let .username(username):
                _ = resolver.pending(namedPeer(username, context: context) |> take(1)).start(next: { peer in
                    guard let user = peer?._asPeer() as? TelegramUser else { return say(L.alert.userDoesntExists, for: window) }
                    let completed = {
                        LoomModals.closeAll(in: window)
                        context.pushChat(user.id)
                    }
                    LoomScreens.present("wallet.send", context: context, state: ["initialAmount": amount.map { .int(Int($0)) } ?? .null], native: ["wallet": wallet, "peer": EnginePeer.user(user), "completed": completed], window: window)
                })
            }
        }
    }
}
#else

public extension AppLinks {
    mutating func connectWallet() {}
}
#endif
