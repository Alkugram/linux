import AlkuGramBase
import SwiftSignalKit

public extension AlkuGramSettingsStore {
    func signal<T: Equatable>(_ value: @escaping (AlkuGramSettings) -> T) -> Signal<T, NoError> {
        Signal { subscriber in
            ActionDisposable(action: self.observe { subscriber.putNext(value($0)) })
        } |> distinctUntilChanged
    }
}
