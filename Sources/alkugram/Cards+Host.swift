import AlkuCore
import AlkuLoom
import Foundation
import LoomUI

/// For what is installed later (Conference+Host.swift, Payments+Host.swift).
private(set) var historyCards: HistoryCards?

/// Clicks on cards in the history (HistoryCards): calls, stories, giveaways, contacts, places, covered and paid media.
/// For shots and checks: `--card-tap <message id>:<kind of target>[,…]` clicks with the pointer, one a second.
func installCards(_ app: AppContext, view: LoomView, clicks: HistoryClicks, viewer: MediaViewer, openStory: @escaping (Int64, Int) -> Void, call: @escaping (Int64, Bool) -> Void) {
    let cards = HistoryCards(account: app.account, history: app.history, strings: app.strings, modals: app.modals, viewer: viewer)
    historyCards = cards
    cards.onOpenURL = { openLink($0) }
    cards.onOpenStory = openStory
    cards.onCopy = { app.actions.copy($0) }
    cards.onCallBack = call
    cards.onVideoChat = { groupCallUI?.open($0) }
    cards.onCall = { app.actions.explainCalls($0) }
    let click = clicks.onClick
    clicks.onClick = { target, row in
        if !cards.tap(target) { click?(target, row) }
    }
    // Stories shown in messages come and go with their updates.
    app.onAccountChange { type in if type == "updateStory" || type == "updateStoryDeleted" { app.history.setNeedsUpdate() } }
    app.demo?.installCards()
    if app.demo != nil { app.after(0.3) { app.history.setNeedsUpdate() } }
    for (index, spec) in (app.option("--card-tap") ?? "").split(separator: ",").enumerated() {
        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { continue }
        app.after(1.5 + Double(index)) { clickRow(parts[0], parts[1], app, view) }
    }
}
