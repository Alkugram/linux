import AlkuLoom
import Foundation

/// Clicks on the tasks of checklists in the history (HistoryChecklists). `--card-tap <message id>:todo` clicks the first task.
func installChecklists(_ app: AppContext, clicks: HistoryClicks) {
    let checklists = HistoryChecklists(account: app.account, strings: app.strings, modals: app.modals)
    let click = clicks.onClick
    clicks.onClick = { target, row in
        if !checklists.tap(target) { click?(target, row) }
    }
    app.demo?.installChecklists()
}
