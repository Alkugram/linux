import AlkuCore
import AlkuDesktop
import AlkuLoom
import Foundation
import LoomUI
import TDClient

/// Where the computer is (GeoClue, asked only when the user presses something) for the location picker's button and for live
/// locations: "Live Location" of the attach menu, the bar of the chat it is shared in, and the cards' clocks.
///   --attach-open live   opens its form   --location-problem absent|denied|unknown   demo: GeoClue fails
func installLiveLocation(_ app: AppContext, attach: AttachHost) {
    let strings = app.strings
    // Demo mode and shots take a walk that is written here.
    let scripted = ScriptedLocation((0..<40).map { UserPosition(latitude: 59.9386 + Double($0) * 0.0003, longitude: 30.3141 + Double($0) * 0.0004, accuracy: 20) })
    scripted.pace = 2
    switch app.option("--location-problem") {
    case "absent": scripted.problem = .absent
    case "denied": scripted.problem = .denied
    case "unknown": scripted.problem = .unknown
    default: break
    }
    let location = UserLocation(app.demo == nil && shot == nil ? GeoClue() : scripted), live = LiveLocations(account: app.account, location: location)
    if app.demo != nil { live.pace = 2 }
    let problem: (LocationProblem) -> Void = { [unowned app] problem in
        switch problem {
        case .absent: app.modals.toast(strings("AlkuGram.Location.Absent"), seconds: 6)
        case .denied: app.modals.toast(strings("AlkuGram.Location.Denied"), seconds: 6)
        case .unknown: app.modals.toast(strings("AlkuGram.Location.Unknown"))
        case let .failed(why): app.modals.toast(strings("AlkuGram.Location.Failed").replacingOccurrences(of: "%@", with: why))
        }
    }
    attach.userLocation = location
    attach.onLocationProblem = problem
    live.onProblem = problem

    // Sending: how long, then the first position.
    var locating: UserLocation.Watch?
    attach.shareLiveLocation = { [unowned app] in
        let place = app.pane.destination
        let periods = [("900", strings.plural("Timer.Minutes", 15)), ("3600", strings.plural("Timer.Hours", 1)), ("28800", strings.plural("Timer.Hours", 8)), ("\(LiveLocations.forever)", strings("AlkuGram.Location.Forever"))]
        let form = ModalForm(title: strings("Chat.LiveLocation", fallback: "Live Location"),
                             sections: [.init(footer: strings("AlkuGram.Location.ShareText"), rows: [.choice("period", options: periods.map { (id: $0.0, title: $0.1) }, selected: "900")])],
                             ok: strings("LiveLocation.Actions.Share", fallback: "Share"))
        _ = app.modals.openForm(form) { values in
            guard let seconds = values?.choice("period").flatMap({ Int($0) }) else { return }
            app.modals.toast(strings("Location.Send.Locating", fallback: "Locating…"))
            locating = location.watch { result in
                guard locating != nil else { return }
                switch result {
                case let .success(position):
                    // The chat it was meant for, and once.
                    if app.pane.destination == place, app.pane.send([[LiveLocations.content(position, seconds: seconds)]]) { live.shared() }
                    locating = nil
                case let .failure(why): locating = nil; problem(why)
                }
            }
        }
    }

    // The bar.
    app.pane.panels.live = { chat in
        guard let item = live.item(in: chat) else { return nil }
        let left = item.until.map { max(1, ($0 - Int(Date().timeIntervalSince1970) + 59) / 60) }
        let time = left.map { $0 >= 120 ? strings.plural("Timer.Hours", $0 / 60) : strings.plural("Timer.Minutes", $0) }
        let status = !live.isFollowing ? strings("AlkuGram.Location.Paused") : time.map { strings("AlkuGram.Location.Left").replacingOccurrences(of: "%@", with: $0) } ?? strings("AlkuGram.Location.UntilStopped")
        return .init(title: strings("Chat.LiveLocation", fallback: "Live Location"), status: status, stop: strings("LiveLocation.Actions.Stop", fallback: "Stop"),
                     resume: live.isFollowing ? nil : strings("AlkuGram.Location.Resume"))
    }
    app.pane.panels.onLive = { [unowned app] what, chat in
        guard let item = live.item(in: chat) else { return }
        switch what {
        case "stop": live.stop(item) { app.modals.toast($0) }
        case "resume": live.follow()
        default: app.revealMessage(item.id)
        }
    }
    var shown: ChatHeaderPanels.Live?
    func refresh() {
        let now = app.pane.chatId.flatMap { app.pane.panels.live?($0) }
        guard now != shown else { return }
        let appears = (now == nil) != (shown == nil)
        shown = now
        app.pane.update()
        if appears { app.pane.onLayout?() }
        LoomTransaction.flush()
    }
    live.onChange = refresh
    app.onChatLayout { shown = app.pane.chatId.flatMap { app.pane.panels.live?($0) } }
    // The clocks: what is left, "updated … ago", and the end of a location in the history.
    Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [unowned app] _ in
        MainActor.assumeIsolated {
            live.check()
            refresh()
            guard let chat = app.history.chatId else { return }
            let now = Int(Date().timeIntervalSince1970)
            if app.account.history.messages(chat).contains(where: { message in
                message.contentType == "messageLiveLocation" && message.content.map { LiveLocations.left($0, date: message.date, now: now - 30) != 0 } == true
            }) { app.history.setNeedsUpdate() }
        }
    }
}
