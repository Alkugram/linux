import Foundation

/// The main queue's turn. GTK runs the main loop here, and Loom gives Foundation's run loop one pass every 4 ms. A pass
/// serves one source, and a timer that is due comes before `DispatchQueue.main`: once a frame takes as long as the timer's
/// interval (60 a second while anything plays), every pass is the timer's, and what is sent to the main queue (every
/// answer of TDLib, every decoded picture) waits for seconds, until the animation ends. `serve` gives the passes that such
/// a turn has missed.
public enum MainTurns {
    /// Passes in one go: every timer that is due takes one, and is not due again until its next interval.
    static let passes = 6
    /// Between two looks, in milliseconds, and the wait after which the thread was busy in between.
    public static let interval: UInt32 = 8
    static let late: TimeInterval = 0.012
    private static var last = 0.0

    /// Called every `interval`: does nothing while the loop keeps up.
    public static func look(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        defer { last = ProcessInfo.processInfo.systemUptime }
        if now - last >= late { serve() }
    }

    static func serve() {
        var served = false
        DispatchQueue.main.async { served = true }
        for _ in 0..<passes where !served { RunLoop.main.run(mode: .default, before: Date()) }
    }
}
