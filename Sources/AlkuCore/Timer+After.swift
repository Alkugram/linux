import Foundation

extension Timer {
    /// A timer that fires once after some seconds; the caller adds it to a run loop.
    /// swift-corelibs-foundation's `Timer(timeInterval:repeats:)` starts at the present moment, so one that does not
    /// repeat fires at once. (`scheduledTimer` is right.)
    public static func after(_ seconds: TimeInterval, _ block: @escaping @Sendable (Timer) -> Void) -> Timer {
        Timer(fire: Date(timeIntervalSinceNow: seconds), interval: 0, repeats: false, block: block)
    }
}
