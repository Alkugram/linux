import AlkuCore
import AlkuLoom
import Foundation

/// Message times are the server's, less its clock's difference to this computer's, as on the Mac.
/// `--time-difference <seconds>`: this difference instead, for shots.
func installServerClock(_ app: AppContext) {
    func use(_ difference: Double) {
        guard abs(TimeFormat.serverDifference - difference) > 0.02 else { return }
        TimeFormat.serverDifference = difference
        app.history.setNeedsUpdate()
    }
    if let given = app.option("--time-difference").flatMap(Double.init) { use(given); return }
    guard app.demo == nil else { return }
    let clock = ServerClock(client: app.account.client)
    clock.onChange = use
    clock.measure()
    app.onAccountChange { type in if type == "updateConnectionState" { clock.measure() } }
}
