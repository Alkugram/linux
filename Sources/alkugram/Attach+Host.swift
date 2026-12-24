import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The attach menu and what it opens besides files: polls and quizzes, checklists, contacts, locations. All of it is
/// sent through `pane.send`, so the reply, the topic, a schedule and slow mode hold. Command line:
///   --attach-open <camera|poll|quiz|checklist|contact|location>   opens one of them
final class AttachHost {
    let app: AppContext
    let maps: MapPictures
    unowned let preview: PreviewHost
    /// Set by Camera+Host.swift.
    var openCamera: (() -> Void)?
    /// The same window for something else than a message: `done` gets the photo.
    var takePhoto: ((@escaping (String) -> Void) -> Void)?
    /// Set by LiveLocation+Host.swift.
    var userLocation: UserLocation?
    var shareLiveLocation: (() -> Void)?
    var onLocationProblem: ((LocationProblem) -> Void)?
    private(set) var poll: PollEditor?
    private(set) var checklist: ChecklistEditor?
    private var location: LocationPicker?
    private var pane: ChatPaneLibrary { app.pane }
    private var strings: Strings { app.strings }

    init(_ app: AppContext, _ preview: PreviewHost) {
        self.app = app
        self.preview = preview
        maps = MapPictures(account: app.account)
        appTheme.generated["poll"] = { [weak self] in self?.poll?.image($0) }
    }

    // MARK: The menu (ChatInputAttachMenu)

    private var chatType: TDObject? { pane.writeChatId.flatMap { app.account.store.chats[$0]?.raw.object("type") } }
    private var isChannel: Bool { chatType?.bool("is_channel") == true }

    /// Groups, channels, bots and Saved Messages take polls.
    private var takesPolls: Bool {
        guard let type = chatType, type.type != "chatTypeSecret" else { return false }
        if type.type != "chatTypePrivate" { return true }
        return pane.isSavedMessages || type.int("user_id").flatMap { app.account.store.users[$0]?.type } == "userTypeBot"
    }

    /// Whether the chat takes quick replies (Business+Host.swift): the menu then writes the "/" that shows them.
    var offersReplies: (() -> Bool)?

    func openMenu() {
        guard pane.canWrite else { return }
        // A link to chat has only text.
        if case .link? = pane.room { return }
        if let left = pane.slowModeLeft, pane.editing == nil, pane.place != .scheduled { app.modals.toast(pane.slowModeText(left)); return }
        let may = { [pane] (kind: SendPermissions.Kind) in pane.takes(kind) }
        var items: [MenuItem] = []
        if may(.photo) || may(.video) { items.append(MenuItem("photoOrVideo", "InputAttach.Popover.PhotoOrVideo", "Photo Or Video", icon: "menu_shared_media")) }
        if pane.editing == nil, offersReplies?() == true { items.append(MenuItem("quickReply", "Chat.Input.Attach.QuickReply", "Quick Reply", icon: "menu_reply")) }
        if may(.file) { items.append(MenuItem("file", "InputAttach.Popover.File", "File", icon: "menu_file")) }
        if may(.photo) { items.append(MenuItem("camera", "InputAttach.Popover.Picture", "Camera", icon: "menu_camera")) }
        if takesPolls, may(.poll) { items.append(MenuItem("poll", "InputAttach.Popover.Poll", "Poll", icon: "menu_poll")) }
        if may(.music) { items.append(MenuItem("audio", "InputAttach.Audio", "Audio", icon: "menu_music")) }
        // An edited message takes a file in the place of its own, nothing else.
        if pane.editing != nil { items.removeAll { $0.id == "poll" } }
        let premium = app.account.store.myId.flatMap { app.account.store.users[$0]?.isPremium } ?? false
        if premium, pane.editing == nil, !isChannel, !pane.isSecret, may(.poll) { items.append(MenuItem("checklist", "InputAttach.Popover.Checklist", "Checklist", icon: "menu_list")) }
        if may(.text), pane.editing == nil {
            items.append(MenuItem("location", "InputAttach.Popover.Location", "Location", icon: "menu_location"))
            // Not in channels, secret chats and Saved Messages, nor on a schedule.
            if shareLiveLocation != nil, pane.room == nil, !isChannel, !pane.isSecret, !pane.isSavedMessages, pane.place != .scheduled {
                items.append(MenuItem("live", "Chat.LiveLocation", "Live Location", icon: "menu_location"))
            }
            items.append(MenuItem("contact", "Chat.List.Contact", "Contact", icon: "menu_open_profile"))
        }
        let chat = app.shell.chatFrame
        app.showMenu(items, at: CGPoint(x: chat.minX + 12, y: chat.maxY - pane.inputHeight + 6)) { [weak self] in self?.open($0) }
    }

    func open(_ id: String) {
        switch id {
        case "quickReply": pane.field.set("/")
        case "photoOrVideo", "file", "audio":
            let media = id == "photoOrVideo"
            FileChooser.open(title: strings(media ? "InputAttach.Popover.PhotoOrVideo" : "InputAttach.Popover.File"), media: media) { [preview] in preview.open($0, asMedia: media) }
        case "camera": openCamera?()
        case "poll": openPoll()
        case "quiz": openPoll(isQuiz: true)
        case "checklist": openChecklist()
        case "contact": pickContacts()
        case "location": openLocation()
        case "live": shareLiveLocation?()
        default: break
        }
    }

    /// Sends what a form made, unless another chat or topic was opened under it.
    private func send(_ content: [String: Any], to place: ChatPaneLibrary.Destination) -> Bool {
        guard pane.destination == place else { return false }
        return pane.send([[content]])
    }

    // MARK: Polls

    /// A new poll or quiz; `isQuiz` nil lets the user choose.
    func openPoll(isQuiz: Bool? = nil) {
        let destination = pane.destination
        let editor = PollEditor(account: app.account, strings: strings, isChannel: isChannel, isQuiz: isQuiz)
        editor.onSend = { [weak self] in self?.send($0, to: destination) ?? false }
        show(editor)
    }

    /// Another option for a poll that takes them (`poll.can_add_option`).
    func openPollOption(chat: Int64, message: Int64, existing: [String]) {
        let editor = PollEditor(account: app.account, strings: strings, isChannel: false, source: .addOption(existing: existing))
        editor.onAddOption = { [app] option in
            app.account.client.send(TDObject("addPollOption", ["chat_id": chat, "message_id": message, "option": option])) { answer in
                if answer.type == "error" { app.modals.toast(answer.string("message") ?? "") }
            }
        }
        show(editor)
    }

    private func show(_ editor: PollEditor) {
        let app = app, title = strings("InputAttach.Popover.PhotoOrVideo")
        poll = editor
        editor.onNotice = { app.modals.toast($0) }
        editor.pickFile = { media, done in FileChooser.open(title: title, media: media) { done($0.first); LoomTransaction.flush() } }
        editor.pickPlace = { [weak self] in self?.pickPlace(destination: "select", done: $0) }
        editor.mapPicture = { [maps] place, done in maps.get(latitude: place.latitude, longitude: place.longitude, zoom: 15, width: 48, height: 48, done: done) }
        editor.pickCountries = { selected, done in
            app.modals.open("app.country_picker", state: ["selected": .list(selected), "limit": .int(app.account.option("poll_country_count_max", 10))], libraries: ["countryPicker"],
                            implement: { PollEditor.installCountries(into: $0, account: app.account) }) { value in
                if let list = value?.asList { done(list) }
            }
        }
        let modal = app.modals.open("poll.new", state: editor.state, libraries: ["account", "newPoll", "alkuText"], implement: editor.install) { [weak self] _ in
            if self?.poll === editor { self?.poll = nil }
        }
        editor.focusedField = { [weak modal] in modal?.view.focusedFieldId }
    }

    // MARK: Checklists

    func openChecklist() {
        let destination = pane.destination, editor = ChecklistEditor(account: app.account)
        editor.onSave = { [weak self] in self?.send(["@type": "inputMessageChecklist", "checklist": $0], to: destination) ?? false }
        show(editor)
    }

    /// Edits a checklist message, at one of its tasks if given.
    func editChecklist(chat: Int64, message: Int64, _ list: TDObject, task: Int? = nil) {
        let editor = ChecklistEditor(account: app.account, source: .edit(list, task: task))
        editor.onSave = { [weak self] in self?.request(TDObject("editMessageChecklist", ["chat_id": chat, "message_id": message, "checklist": $0])); return true }
        show(editor)
    }

    /// More tasks for a checklist that takes them (`checklist.can_add_tasks`).
    func addTasks(chat: Int64, message: Int64, _ list: TDObject) {
        let editor = ChecklistEditor(account: app.account, source: .append(list))
        editor.onSave = { [weak self] in self?.request(TDObject("addChecklistTasks", ["chat_id": chat, "message_id": message, "tasks": $0["tasks"] ?? []])); return true }
        show(editor)
    }

    private func request(_ request: TDObject) {
        app.account.client.send(request) { [app] answer in
            if answer.type == "error" { app.modals.toast(answer.string("message") ?? "") }
        }
    }

    private func show(_ editor: ChecklistEditor) {
        checklist = editor
        app.modals.open("poll.newtodo", libraries: ["newTodo", "newPoll", "alkuText"], implement: editor.install) { [weak self] _ in
            if self?.checklist === editor { self?.checklist = nil }
        }
    }

    // MARK: Contacts

    /// Contacts to send as cards, a message each.
    func pickContacts() {
        let destination = pane.destination, users = app.account.store
        var request = PeerPickerRequest(title: strings("Chat.List.Contact", fallback: "Contact"), ok: strings("Modal.Send", fallback: "Send"), source: .contacts, kinds: [.users], limit: 10)
        // Only a contact whose number is known can be sent.
        request.allows = { !(users.users[$0]?.raw.string("phone_number") ?? "").isEmpty }
        app.pickers.open(request) { [weak self] ids in
            guard let self, let ids, !ids.isEmpty, self.pane.destination == destination else { return }
            self.pane.send(ids.compactMap { id in self.contact(id).map { [$0] } })
        }
    }

    private func contact(_ id: Int64) -> [String: Any]? {
        guard let user = app.account.store.users[id]?.raw, let phone = user.string("phone_number"), !phone.isEmpty else { return nil }
        return ["@type": "inputMessageContact", "contact": ["@type": "contact", "phone_number": phone, "first_name": user.string("first_name") ?? "",
                                                            "last_name": user.string("last_name") ?? "", "vcard": "", "user_id": id] as [String: Any]]
    }

    // MARK: Locations

    func openLocation() {
        let destination = pane.destination
        pickPlace(destination: "chat") { [weak self] in if let place = $0 { _ = self?.send(place.content, to: destination) } }
    }

    /// The Mac's location picker (location.picker.loom): "chat" to send, "select" for a poll.
    func pickPlace(destination: String, from place: (Double, Double)? = nil, done: @escaping (PickedPlace?) -> Void) {
        let saved = LocalSettings.shared.string("location.last").map { $0.split(separator: ",").compactMap { Double($0) } } ?? []
        let start = place.map { ($0.0, $0.1, 16) } ?? (saved.count == 2 ? (saved[0], saved[1], 16) : LocationPicker.timeZonePlace().map { ($0.0, $0.1, 13) } ?? (51.5074, -0.1278, 13))
        let picker = LocationPicker(account: app.account, maps: maps, chat: pane.writeChatId ?? 0, start: (start.0, start.1), zoom: start.2, scale: max(1, min(3, Int(scale.rounded(.up)))), location: userLocation)
        picker.onProblem = { [weak self] in self?.onLocationProblem?($0) }
        picker.windowHeight = { [app] in app.shell.bounds.height }
        location = picker
        let modal = app.modals.open("location.picker", state: ["destination": .string(destination)], libraries: ["locationPicker"], implement: picker.install) { [weak self] value in
            self?.location = nil
            let place = picker.place(value)
            if let place { LocalSettings.shared.set("location.last", "\(place.latitude),\(place.longitude)") }
            done(place)
        }
        modal?.view.media = { [weak picker] element, changed in picker?.control(element, changed) }
        modal?.view.updateNow()
    }
}

func installAttach(_ app: AppContext, preview: PreviewHost) -> AttachHost {
    let host = AttachHost(app, preview)
    app.pane.onAttach = { [weak host] in host?.openMenu() }
    // Editing a checklist happens in its form, not in the field.
    app.pane.editForm = { [unowned app, weak host] message in
        guard let list = message.content?.object("list") else { return false }
        host?.editChecklist(chat: message.chatId, message: message.id, list)
        return true
    }
    app.actions.onAdd = { [unowned app, weak host] message in
        if let poll = message.poll {
            host?.openPollOption(chat: message.chatId, message: message.id, existing: poll.options.map { $0.text?.string("text") ?? "" })
        } else if let list = message.content?.object("list") {
            if app.account.store.myId.flatMap({ app.account.store.users[$0]?.isPremium }) == true { host?.addTasks(chat: message.chatId, message: message.id, list) }
            else { app.modals.toast(app.strings("Chat.Message.Todo.CompletePremium", fallback: "Completing checklists is available to Premium users."),
                                        link: app.strings("Alert.LearnMore", fallback: "Learn More...")) { openPremiumPage() } }
        }
    }
    if let id = app.option("--attach-open") { app.after(1) { host.open(id) } }
    return host
}
