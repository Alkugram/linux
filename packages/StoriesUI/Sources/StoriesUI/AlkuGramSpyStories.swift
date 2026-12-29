import AlkuGramBase
import InputDataUI
import TelegramContext
import TelegramCore

/// Before someone else's stories, offers Spy Mode (the engine then keeps the views on this device), unless it is on
/// already or "Ask Before Stories" is off.
enum AlkuGramSpyStories {
    private static var isAnswered = false

    /// False when nothing has to be asked; otherwise asks and calls `open` after the answer.
    static func asks(_ context: any AccountContextProtocol, peerId: EnginePeer.Id?, open: @escaping () -> Void) -> Bool {
        let store = AlkuGramSettingsStore.shared
        guard !isAnswered, !store.current.spyMode, store.current.askSpyStories, let peerId, peerId != context.peerId else { return false }
        LoomAppUI.ask(alkuL("Включить Spy-режим? Автор не увидит, что вы смотрели историю.", "Turn on Spy Mode? The author won’t see that you viewed the story."),
                      title: alkuL("Смотреть незаметно?", "Watch secretly?"), ok: alkuL("Смотреть незаметно", "Watch Secretly"),
                      cancel: alkuL("Смотреть обычно", "Watch Normally"), third: alkuL("Обычно и больше не спрашивать", "Normally, Don’t Ask Again"), for: context.window) { answer in
            guard !answer.dismissed else { return }
            if answer.third { store.update { $0.askSpyStories = false } } else if answer.ok { store.update { $0.spyMode = true } }
            isAnswered = true
            open()
            isAnswered = false
        }
        return true
    }
}
