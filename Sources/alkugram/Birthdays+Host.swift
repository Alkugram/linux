import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The birthday banners above the chat list.
///   --birthdays <own|one|two>   shows one (demo mode only)
func installBirthdays(_ app: AppContext) {
    let birthdays = Birthdays(account: app.account, avatars: app.avatars, strings: app.strings, palette: app.palette)
    let calendar = CalendarSearch(strings: app.strings)
    calendar.firstYear = 1900
    // Changes the user's account: not in runs that only look.
    let acts = app.demo != nil || app.account.client.tellsOthers
    // Beside the rows, not while they are made: setting state then makes them again.
    var measured = Value.null
    func measure() {
        let layout = birthdays.layout(width: CGFloat(chatList.width))
        guard layout != measured else { return }
        measured = layout
        listView.runtime.set("birthdayBanner", layout)
    }
    birthdays.onChange = { measure(); chatList.setNeedsUpdate() }
    // Also when the list was made wider or narrower.
    chatList.banner = { app.after(0, measure); return birthdays.row(width: CGFloat(chatList.width)) }
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in
        raw?(update)
        // The people are in the store by the next turn.
        if ["updateContactCloseBirthdays", "updateSuggestedActions"].contains(update.type) { app.after(0) { birthdays.apply(update) } }
    }
    app.onTheme { palette in birthdays.palette = palette; chatList.setNeedsUpdate() }

    func add() {
        let start = Calendar.current.date(byAdding: .year, value: -25, to: Date()) ?? Date()
        app.modals.open("calendar.search", title: app.strings("EditAccount.Birthday.Date", fallback: "Birthday"), state: calendar.state(start), libraries: ["calendarSearch", "calendarModal"], implement: calendar.install) { value in
            guard let day = value?.asDouble else { return }
            let date = Date(timeIntervalSince1970: day), formatter = DateFormatter()
            formatter.locale = Locale(identifier: app.strings.language)
            formatter.dateStyle = .long
            app.after(0.1) {
                app.modals.openAlert(title: app.strings("EditAccount.Birthday.Date", fallback: "Birthday"), text: formatter.string(from: date), buttons: [
                    ModalHost.Button("add", app.strings("Chat.Service.BirthdayAddToProfile", fallback: "Add to My Profile"), .accent),
                    ModalHost.Button("noYear", app.strings("Chat.Service.BirthdayHideYear", fallback: "Hide the Year")),
                    ModalHost.Button("cancel", app.strings("Modal.Cancel", fallback: "Cancel")),
                ]) { button, _ in
                    guard acts, button == "add" || button == "noYear" else { return }
                    Task { @MainActor in
                        let problem = await birthdays.set(date, withYear: button == "add")
                        app.modals.toast(problem ?? app.strings("Birthday.Alert.Added", fallback: "Birthday added."))
                    }
                }
            }
        }
    }
    func open(_ user: Int64) {
        Task { @MainActor in
            // Only makes the chat known here; nothing is sent.
            if let chat = try? await app.account.client.request(TDObject("createPrivateChat", ["user_id": user, "force": false])), let id = chat.int("id") {
                app.account.store.apply(TDObject("updateNewChat", ["chat": chat.fields]))
                app.openChat(id)
            } else if app.account.store.chats[user] != nil { app.openChat(user) }
        }
    }
    chatList.onBanner = { key, close in
        guard key == Birthdays.key else { return }
        if close { if acts { birthdays.dismiss() }; return }
        if birthdays.suggestsOwn { add(); return }
        let people = birthdays.today
        // The Mac's click sends gifts, which this client cannot do yet: it opens the chat, as the banner's menu does.
        if people.count == 1 { open(people[0]); return }
        let place = listView.element(id: Birthdays.key).map { listView.convert(listView.rect(of: $0), to: app.shell) } ?? .zero
        app.showMenu(people.map { MenuItem(String($0), "", app.account.store.users[$0]?.name ?? "") }, at: CGPoint(x: place.minX + 40, y: place.maxY)) { if let id = Int64($0) { open(id) } }
    }
    if let kind = app.option("--birthdays"), let demo = app.demo {
        app.after(1) { for update in DemoServer.birthdays(kind) { demo.server.push(update) } }
    }
    withExtendedLifetime(birthdays) {}
}
