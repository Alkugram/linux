import AlkuGramBase
import ChatCore
import Foundation
import Localization
import PlatformServices
import SwiftSignalKit
import TelegramContext
import TelegramCore
import TelegramEngineBackend

/// AlkuGram's settings that the engine asks for, and its questions to public services.
enum StartAlkuGram {
    private static var following: (() -> Void)?, subscriptions = DisposableSet()
    private static let language = MetaDisposable()

    static func start(in folder: URL, _ accounts: OpenAccounts, _ store: AlkuGramSettingsStore = .shared, asksServices: Bool) {
        followLanguage()
        guard following == nil else { return }
        AlkuGramViewsTracker.shared.open(folder)
        if asksServices {
            AlkuGramWeb.open()
        } else {
            #if DEBUG || SAMPLE_ACCOUNT
            AlkuGramWeb.rehearse(AlkuGramSampleServices.answer)
            #endif
        }
        following = store.observe { alkuGramIgnoreCopyProtection = $0.ignoreCopyProtection }
        alkuGramGhostModeEnabled = { store.current.ghostMode }
        alkuGramSuppressInputActivity = { store.current.ghostMode || AlkuGramChatRules.shared.has(.noTyping, $0.toInt64()) }
        AlkuGramChatHooks.closedPeers = { Set(AlkuGramChatRules.shared.lockedChats.map { EnginePeer.Id($0) }) }
        subscriptions.add((accounts.states |> deliverOnMainQueue).start(next: { AlkuGramUnreadAutoDelete.shared.follow($0.accounts.map { $0.1 }) }))
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: Platform.current.application.notification(.didResignActive), object: nil, queue: .main) { _ in AlkuGramChatRules.shared.lockAll() }
        subscriptions.add(ActionDisposable { center.removeObserver(observer) })
    }

    static func followLanguage() {
        alkuGramSetLanguageCode(appCurrentLanguage.languageCode)
        language.set(languageSignal.start(next: { alkuGramSetLanguageCode($0.languageCode) }))
    }
}
