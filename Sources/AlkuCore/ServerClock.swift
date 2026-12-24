import Foundation
import TDClient

/// How far the server's clock is ahead of this computer's, with its fraction of a second. The Mac takes it off every message's
/// time (`message.timestamp - context.timeDifference`), so seconds agree with the computer's clock and not the server's.
/// TDLib keeps the difference to itself but answers `getOption unix_time` with the server's time in whole seconds: each answer
/// narrows the difference to a second, and a dozen of them over a second to less than a tenth.
public final class ServerClock {
    private let client: TDClient
    private var low = -Double.infinity, high = Double.infinity, left = 0
    /// The difference is known better than before.
    public var onChange: ((Double) -> Void)?
    var now: () -> Double = { Date().timeIntervalSince1970 }

    public init(client: TDClient) { self.client = client }

    public func measure(samples: Int = 13, every pause: Double = 0.08) {
        guard left == 0 else { return }
        (low, high, left) = (-.infinity, .infinity, samples)
        ask(pause)
    }

    private func ask(_ pause: Double) {
        let sent = now()
        client.send(TDObject("getOption", ["name": "unix_time"])) { [weak self] result in
            guard let self else { return }
            guard result.type == "optionValueInteger", let value = result.int("value"), value > 0 else { self.left = 0; return }
            self.take(Double(value), sent: sent, received: self.now())
            self.left -= 1
            guard self.left > 0 else { self.finish(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + pause) { self.ask(pause) }
        }
    }

    /// The server's time was in [value, value + 1) at some moment between the two.
    func take(_ value: Double, sent: Double, received: Double) {
        let from = value - received, to = value + 1 - sent
        if from >= high || to <= low { (low, high) = (from, to); return } // the clock was set meanwhile
        (low, high) = (max(low, from), min(high, to))
    }

    var difference: Double { (low + high) / 2 }

    private func finish() {
        guard difference.isFinite else { return }
        onChange?(difference)
    }
}
