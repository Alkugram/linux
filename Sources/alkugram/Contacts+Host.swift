import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// Contacts: adding by phone number (contacts.add.loom), adding or editing a known person (chat.newcontact.loom),
/// deleting, the list's order, and the list's right-click menu.
/// `--contact add|<user id>` opens the modal (demo mode).
func installContacts(_ app: AppContext, list: LoomView, pages: TabPagesLibrary) {
    let host = ContactsHost(app, pages: pages)
    contactsHost = host
    let emit = list.onEmit
    list.onEmit = { [weak list] name, args in
        emit?(name, args)
        if name == "menu", let id = args.first.flatMap({ Int64($0.text) }) { host.menu(id, at: list?.menuEvent?.locationInWindow) }
    }
    if app.demo != nil, let what = app.option("--contact") { app.after(1.5) { if let id = Int64(what) { host.edit(id) } else { host.add() } } }
}
private(set) var contactsHost: ContactsHost?

final class ContactsHost {
    private let app: AppContext
    private let pages: TabPagesLibrary
    private var strings: Strings { app.strings }

    init(_ app: AppContext, pages: TabPagesLibrary) {
        self.app = app
        self.pages = pages
    }

    /// The Contacts tab's button: add someone, and the order.
    func listMenu(at point: CGPoint) {
        let sort = strings("Contacts.Sort.Title", fallback: "Sort") + " "
        let seen = sort + strings("Contacts.Sort.ByLastSeen", fallback: "by Last Seen"), name = sort + strings("Contacts.Sort.ByName", fallback: "by Name")
        let current = pages.sortsContactsByName
        app.showMenu([
            MenuItem("add", "Contacts.AddContact", "Add Contact", icon: "menu_add_member"),
            MenuItem("seen", "", (current ? "" : "✓ ") + seen, icon: ""),
            MenuItem("name", "", (current ? "✓ " : "") + name, icon: ""),
        ], at: point) { [weak self] picked in
            if picked == "add" { self?.add() } else { self?.pages.sortsContactsByName = picked == "name" }
        }
    }

    func menu(_ id: Int64, at point: CGPoint?) {
        app.showMenu([
            MenuItem("open", "PeerInfo.Action.Message", "Message", icon: "menu_show_message"),
            MenuItem("profile", "Chat.Context.Info", "Show Info", icon: "menu_show_info"),
            MenuItem("edit", "Navigation.Edit", "Edit", icon: "menu_edit"),
            MenuItem("delete", "PeerInfo.DeleteContact", "Delete Contact", destructive: true, icon: "menu_delete"),
        ], at: point.map { app.shell.convert($0, from: nil) }) { [weak self] picked in
            switch picked {
            case "open": peerActions?.openPerson(id)
            case "profile": self?.app.openProfile(id)
            case "edit": self?.edit(id)
            default: self?.delete(id)
            }
        }
    }

    // MARK: - Adding by number

    func add() {
        var modal: Modal?
        var last: Double = 0
        modal = app.modals.open("contacts.add", libraries: ["contacts", "navigate", "text"], implement: { [weak self] libraries in
            self?.common(libraries)
            libraries.implementSource("contacts.importPhone") { [weak self] args, _, _ in
                guard let self, args.count > 1, case let .record(request) = args[1], let id = request["id"]?.asDouble, id != last else { return {} }
                last = id
                let event = args[0].text
                func text(_ key: String) -> String { request[key].map { $0.isNull ? "" : $0.text } ?? "" }
                var cancelled = false
                modal?.isLoading = true
                Task { @MainActor in
                    let note = text("note")
                    var user: Int64?, failed: Error?
                    do {
                        user = try await self.app.account.importContact(phone: text("phone").filter { $0.isNumber || $0 == "+" }, firstName: text("firstName"),
                                                                        lastName: text("lastName"), note: note.isEmpty ? nil : note)
                    } catch { failed = error }
                    modal?.isLoading = false
                    guard !cancelled else { return }
                    if let failed { self.app.modals.toast(peerError(failed, self.strings)) }
                    modal?.view.handle(event, [.num(id), user.map { .string("\($0)") } ?? .null, .bool(failed != nil)])
                    LoomTransaction.flush()
                }
                return { cancelled = true }
            }
            libraries.implementAction("navigate.chat") { args, call in
                if let id = args.first.flatMap({ Int64($0.text) }) { peerActions?.openPerson(id) }
                call.reply()
            }
        }) { _ in modal = nil }
    }

    private func common(_ libraries: LoomLibraries) {
        libraries.implement("contacts.formatPhone") { args in
            let raw = args.first?.text ?? "", digits = raw.filter(\.isNumber)
            return .string(digits.isEmpty ? (raw.hasPrefix("+") ? "+" : "") : ChatHistoryLibrary.formatPhone(digits))
        }
    }

    // MARK: - A known person

    /// Adds a user, or changes a contact's name and note: addContact does both.
    func edit(_ id: Int64) {
        Task { @MainActor in
            await app.account.loadUsers([id])
            guard let user = app.account.store.users[id] else { return }
            let info = try? await app.account.client.request(TDObject("getUserFullInfo", ["user_id": id]))
            let isContact = user.raw.bool("is_contact"), note = info?.object("note")?.string("text") ?? ""
            let phone = user.raw.string("phone_number") ?? ""
            var modal: Modal?
            modal = app.modals.open("chat.newcontact", title: isContact ? strings("Navigation.Edit", fallback: "Edit") : nil,
                                    state: ["peerId": .string("\(id)"), "note": .string(note)], libraries: ["contacts"], implement: { [app, strings] libraries in
                self.common(libraries)
                libraries.implementSource("contacts.candidate") { _, _, emit in
                    emit(.record(["firstName": .string(user.firstName), "lastName": .string(user.lastName), "phone": .string(phone), "displayPhone": .string(ChatHistoryLibrary.formatPhone(phone)),
                                  "avatar": .string(app.avatars.name(forUser: user, id: id, size: 60)),
                                  "addExceptionWhenAddingContact": .bool(!isContact && info?.bool("need_phone_number_privacy_exception") == true)]))
                    return {}
                }
                libraries.implementAction("contacts.add") { args, call in
                    // add(event, peerId, firstName, lastName, phone, note, sharePhone, noteEntities)
                    func text(_ i: Int) -> String { args.indices.contains(i) && !args[i].isNull ? args[i].text : "" }
                    call.reply()
                    modal?.isLoading = true
                    Task { @MainActor in
                        var status = "saved"
                        do {
                            try await app.account.addContact(id, firstName: text(2), lastName: text(3), phone: text(4), note: text(5) == note ? nil : text(5),
                                                             sharePhone: args.indices.contains(6) && args[6].isTruthy)
                        } catch {
                            print("alkugram: contacts: \(error)")
                            app.modals.toast(peerError(error, strings))
                            status = "cancelled"
                        }
                        modal?.isLoading = false
                        call.send(text(0), [.string(status)])
                        if status == "saved" { peerActions?.onChanged(id) }
                        LoomTransaction.flush()
                    }
                }
            }) { _ in modal = nil }
        }
    }

    func delete(_ id: Int64) {
        Task { @MainActor in
            guard await app.modals.confirm(text: strings("PeerInfo.Confirm.DeleteContact", fallback: "Are you sure you want to delete this contact?"),
                                           ok: strings("Modal.Delete", fallback: "Delete"), destructive: true) else { return }
            do { try await app.account.removeContacts([id]); peerActions?.onChanged(id) } catch { app.modals.toast(peerError(error, strings)) }
        }
    }
}
