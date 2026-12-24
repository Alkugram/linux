import AlkuCore
import AlkuLoom
import Foundation
import LoomUI

/// Votes in polls and their results (HistoryPolls), Retract Vote and Stop Poll in the message menu.
/// For shots and checks: `--poll-tap <message id>:<o<option>|action|solution|voters>[,…]` clicks with the pointer, one a second.
func installPolls(_ app: AppContext, view: LoomView, clicks: HistoryClicks) {
    let polls = HistoryPolls(account: app.account, history: app.history, avatars: app.avatars, strings: app.strings, modals: app.modals)
    polls.onOpenPeer = { app.openProfile($0) }
    polls.onCopy = { copyTelling($0) }
    polls.onRightAnswer = { app.settings.playConfetti() }
    let click = clicks.onClick
    clicks.onClick = { target, row in
        if target.hasPrefix("poll:") { polls.tap(target) } else { click?(target, row) }
    }
    app.actions.onPoll = { item, message in item == "poll.stop" ? polls.stop(message) : polls.retract(message) }
    for (index, spec) in (app.option("--poll-tap") ?? "").split(separator: ",").enumerated() {
        app.after(1.5 + Double(index)) { clickRow(String(spec), "poll", app, view) }
    }
    app.demo?.installPolls()
}
