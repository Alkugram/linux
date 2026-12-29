import AlkuGramBase
import SwiftSignalKit

/// Whether others see the account online: ghost mode hides it, "Always Online" keeps it while the app runs.
enum AlkuGramOnline {
    static func shown(isOnline: Bool, takesPart: Bool, store: AlkuGramSettingsStore = .shared) -> Signal<Bool, NoError> {
        Signal { subscriber in
            let stop = store.observe { subscriber.putNext(takesPart && (isOnline || $0.alwaysOnline) && !$0.ghostMode) }
            return ActionDisposable(action: stop)
        } |> distinctUntilChanged
    }
}
