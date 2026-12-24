import AlkuCore
import AlkuLoom
import Foundation
import LoomCore

// A click on a date in a message (mac8-select; ChatMessageEntities.swift, .FormattedDate): its menu copies the date,
// sets a reminder (the message is forwarded to Saved Messages at that time, by Telegram itself) and adds it to the
// desktop's calendar. Tried in the demo with
//   --open 2005 --pointer "hit:date:; menu reminder"

/// Dates that count from now are written again as time goes.
@MainActor
func installDates(_ app: AppContext) {
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { _ = app.history.refreshDates() } }
}

/// "<chat>:<message>:<unix time>" after "date:".
@MainActor
func openDateMenu(_ value: String, in app: AppContext) {
    let numbers = value.split(separator: ":").compactMap { Int64($0) }
    guard numbers.count == 3 else { return }
    let (chat, message, time) = (numbers[0], numbers[1], Int(numbers[2]))
    let full = DateEntities(app.strings).full(time)
    var items = [MenuItem("copy", "", full), .separator]
    if !HistoryStore.isSecret(chat), message > 0 { items.append(MenuItem("reminder", "Chat.Send.SetReminder", "Set a Reminder", icon: "menu_schedule_message")) }
    items.append(MenuItem("calendar", "Chat.Send.AddToCalendar", "Add to Calendar", icon: "menu_calendar"))
    app.showMenu(items, at: datePlace("date:" + value, app)) { picked in
        MainActor.assumeIsolated {
            switch picked {
            case "copy":
                TextClipboard.copy(full)
                app.modals.toast(app.strings("Share.Link.Copied", fallback: "Copied to Clipboard"))
            case "reminder": remind(of: message, in: chat, at: time, app)
            case "calendar": addToCalendar(time, full)
            default: break
            }
        }
    }
}

/// Under the date in the window.
@MainActor
private func datePlace(_ target: String, _ app: AppContext) -> CGPoint? {
    for key in app.history.rowsWithHits {
        guard let hit = app.history.hits(row: key).first(where: { $0.target == target }), let element = historyView.element(id: "m\(key)") else { continue }
        let frame = historyView.absoluteFrame(element)
        return historyView.convert(CGPoint(x: frame.minX + hit.rect.minX, y: frame.minY + hit.rect.maxY + 4), to: app.shell)
    }
    return nil
}

@MainActor
private func remind(of message: Int64, in chat: Int64, at time: Int, _ app: AppContext) {
    guard let mine = app.account.store.myId, let host = chatStateHost else { return }
    // A date that has gone starts the picker an hour from now, as a new reminder does.
    let date = Date(timeIntervalSince1970: TimeInterval(time)), start = date > Date() ? date : Date().addingTimeInterval(3600)
    host.pickDate(initial: .at(start, repeatEvery: 0), title: app.strings("Chat.Send.SetReminder", fallback: "Set a Reminder"), online: false) { schedule in
        guard let schedule else { return }
        var options = SendOptions()
        options.schedule = schedule
        app.account.forwardMessages([message], from: chat, to: [mine], options: options) { result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if case .failure(let error) = result { app.modals.toast(error.message); return }
                    app.openChat(mine)
                    app.after(0.3) { if app.pane.chatId == mine { chatStateHost?.openScheduled() } }
                }
            }
        }
    }
}

private func addToCalendar(_ time: Int, _ title: String) {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-date-\(time).ics")
    do { try CalendarFile.event(at: time, title: title).write(to: file, atomically: true, encoding: .utf8) } catch { print("alkugram: calendar: \(error)"); return }
    if shot != nil { print("alkugram: open \(file.lastPathComponent)"); return }
    DesktopFiles.open(file.path)
}
