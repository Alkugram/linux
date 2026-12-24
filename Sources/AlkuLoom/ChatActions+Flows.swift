import AlkuCore
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// The message menu's actions as Telegram for macOS runs them (branch mac3-actions): Edit (the composer's edit
/// panel), Pin / Unpin (verifyAlert with "Notify all members" or "Pin for me and …"), Forward (the share modal),
/// Select (selection mode), Report (report.complicated over TDLib's reportChat) and Delete (verifyAlert with
/// "Delete for everyone" when allowed). In demo mode nothing is sent: each action prints what it would send and
/// changes the local history where that shows (edit, delete).
extension ChatActions {
    var demo: Bool { !loadsFromServer }
    /// A room's requests are answered in this program (QuickReplies.route), in demo mode too.
    func demo(_ chat: Int64) -> Bool { demo && !TDRooms.contains(chat) }

    func perform(_ item: String, message: HistoryMessage) {
        switch item {
        case "edit": pane.setEdit(message.id)
        case "pin": pin(message, unpin: false)
        case "unpin": pin(message, unpin: true)
        case "forward": forward(history.albums[message.id] ?? [message.id], from: message.chatId)
        case "select": startSelection(message.id)
        case "report": reportMessages([message.id], chatId: message.chatId)
        case "delete": confirmDelete(history.albums[message.id] ?? [message.id], chatId: message.chatId)
        default: break
        }
    }

    func messages(_ ids: [Int64], in chatId: Int64) -> [HistoryMessage] {
        let set = Set(ids)
        return account.history.messages(chatId).filter { set.contains($0.id) }
    }

    func isSaved(_ chatId: Int64) -> Bool { chatId == account.store.myId }

    /// A private chat's peer as the Mac's compactDisplayTitle names it (the first name).
    func peerShortName(_ chat: ChatSummary) -> String {
        if let user = chat.userId.flatMap({ account.store.users[$0] }), !user.firstName.isEmpty { return user.firstName }
        return chat.title
    }

    // MARK: - Edit (demo)

    /// Demo mode's edit: the history takes the new text as TDLib's updates would bring it.
    public func demoEdit(_ chatId: Int64, _ id: Int64, _ edit: MessageEdit) {
        guard let message = messages([id], in: chatId).first else { return }
        let caption = edit.caption
        var content = message.content?.fields ?? ["@type": "messageText"]
        content[caption ? "caption" : "text"] = edit.text.td
        if let preview = edit.linkPreview {
            content["link_preview_options"] = preview.td
            if preview.disabled { content["link_preview"] = nil }
        }
        if message.content == nil { content["@type"] = "messageText" }
        account.history.apply(TDObject("updateMessageContent", ["chat_id": chatId, "message_id": id, "new_content": content]))
        account.history.apply(TDObject("updateMessageEdited", ["chat_id": chatId, "message_id": id, "edit_date": Int(Date().timeIntervalSince1970)]))
        history.setNeedsUpdate()
        let request = edit.request(chatId, id)
        announce("demo: \(request.type) chat \(chatId) message \(id): \(edit.text.text)\(edit.text.entities.isEmpty ? "" : " " + (TDObject("edit", ["entities": edit.text.entities.map(\.fields)]).json())) (nothing sent)")
    }

    // MARK: - Up arrow

    /// Edits the newest of the user's messages that can be edited (ChatController.findAndSetEditableMessage).
    public func editLast() {
        guard pane.editing == nil, pane.canWrite, let chat = pane.writeChatId else { return }
        let place = pane.place, candidates = pane.lastOwnMessages()
        guard !demo(chat) else {
            if let first = candidates.first { perform("edit", message: first) }
            return
        }
        Task { @MainActor [weak self] in
            for message in candidates {
                guard let self else { return }
                let properties = try? await self.account.client.request(TDObject("getMessageProperties", ["chat_id": message.chatId, "message_id": message.id]))
                // Typing, or another chat, since then.
                guard self.pane.writeChatId == chat, self.pane.place == place, self.pane.editing == nil, self.pane.field.content.isEmpty else { return }
                if properties?.bool("can_be_edited") == true { self.perform("edit", message: message); return }
            }
        }
    }

    // MARK: - Delete

    /// Each message's deletion rights: getMessageProperties (a read), or guessed from the chat in demo mode.
    @MainActor func deleteRights(_ list: [HistoryMessage]) async -> [MessageActions.DeleteRights] {
        var rights: [MessageActions.DeleteRights] = []
        for message in list {
            if message.deletedAt != nil { rights.append(.init(forSelf: true, forAll: false, kept: true)); continue }
            if !demo(message.chatId), let properties = try? await account.client.request(TDObject("getMessageProperties", ["chat_id": message.chatId, "message_id": message.id])) {
                rights.append(.init(forSelf: properties.bool("can_be_deleted_only_for_self"), forAll: properties.bool("can_be_deleted_for_all_users")))
                continue
            }
            let type = account.store.chats[message.chatId]?.raw.object("type")
            switch type?.type {
            case "chatTypePrivate", "chatTypeSecret": rights.append(.init(forSelf: true, forAll: !isSaved(message.chatId)))
            case "chatTypeBasicGroup": rights.append(.init(forSelf: true, forAll: message.isOutgoing))
            default: rights.append(.init(forSelf: false, forAll: message.isOutgoing || ChatRights(message.chatId, account.store)?.has("deleteMessages") == true))
            }
        }
        return rights
    }

    /// The Mac's delete confirmation (ChatController+DeletionActions.swift) for messages of a chat.
    /// `found`: the messages, when they may not be in the loaded history (a profile's shared media).
    public func confirmDelete(_ ids: [Int64], chatId: Int64, found: [HistoryMessage]? = nil) {
        let list = found ?? messages(ids, in: chatId)
        guard !list.isEmpty, let chat = account.store.chats[chatId] else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let rights = await self.deleteRights(list)
            guard let plan = MessageActions.deletePlan(rights, savedMessages: self.isSaved(chatId)) else {
                self.log("delete: TDLib does not allow deleting these messages")
                self.say(self.strings("UnknownError", fallback: "An error occurred, please try again later."))
                return
            }
            // An administrator's window for what others wrote: it bans, reports and deletes the rest of theirs too.
            if !rights.contains(where: \.kept), rights.allSatisfy(\.forAll),
               self.onModerate?(list, { [weak self] in self?.delete(list, rights: rights, revoke: true) }) == true { return }
            let count = list.count
            let isPrivate = chat.userId != nil
            let option = plan.offersForEveryone
                ? (isPrivate ? self.strings("Chat.Message.DeleteForMeAndPerson", fallback: "Delete for Me and %@").replacingFirst("%@", with: self.peerShortName(chat))
                             : self.strings("Chat.Confirm.DeleteMessagesForEveryone", fallback: "Delete for Everyone"))
                : nil
            let title = option == nil && !plan.localOnly
                ? self.strings("Chat.Confirm.ActionUndonable", fallback: "This action can't be undone")
                : self.strings.plural("Chat.Confirm.DeleteMessages1", count)
            let info = option == nil && !plan.localOnly
                ? (plan.mustForEveryone ? self.strings.plural("Chat.Confirm.DeleteForEveryone", count) : self.strings.plural("Chat.Confirm.DeleteMessages1", count))
                : ""
            self.modal.alert(title: title, info: info, options: option.map { [ChatModal.Option($0, on: true)] } ?? [],
                             ok: self.strings("Confirm.Delete", fallback: "Delete"), cancel: self.strings("Alert.Cancel", fallback: "Cancel"),
                             destructive: true) { [weak self] states in
                self?.delete(list, rights: rights, revoke: plan.revoke(checked: states.first ?? false))
            }
        }
    }

    func delete(_ list: [HistoryMessage], rights: [MessageActions.DeleteRights], revoke: Bool) {
        guard let chatId = list.first?.chatId else { return }
        let kept = zip(list, rights).filter { $0.1.kept }.map(\.0.id)
        let live = zip(list, rights).filter { !$0.1.kept }.map(\.0.id)
        if pane.editing.map({ list.map(\.id).contains($0) }) == true { pane.setEdit(nil) }
        if !kept.isEmpty { account.history.forget(chatId, kept) }
        if !live.isEmpty {
            if demo(chatId) {
                account.history.forget(chatId, live)
                onDemoDelete?(chatId, live)
                announce("demo: deleteMessages chat \(chatId) \(live) revoke \(revoke) (nothing sent)")
            } else {
                account.deleteMessages(chatId, live, revoke: revoke)
            }
        }
        history.setNeedsUpdate()
        endSelection()
    }

    // MARK: - Pin

    /// Pin: the Mac asks in groups ("Notify all members", checked) and private chats ("Pin for me and …", not
    /// checked), pins at once in Saved Messages and channels. Unpin always asks ("Unpin message").
    public func pin(_ message: HistoryMessage, unpin: Bool) {
        guard let chat = account.store.chats[message.chatId] else { return }
        let chatId = message.chatId, id = message.id
        if unpin {
            modal.alert(title: strings("Chat.Confirm.Unpin.Header", fallback: "Unpin message"), info: strings("Chat.Confirm.Unpin", fallback: "Would you like to unpin this message?"),
                        ok: strings("Chat.Confirm.Unpin.OK", fallback: "Unpin"), cancel: strings("Alert.Cancel", fallback: "Cancel")) { [weak self] _ in
                guard let self else { return }
                if self.demo { self.announce("demo: unpinChatMessage chat \(chatId) message \(id) (nothing sent)") } else { self.account.unpinMessage(chatId, id) }
            }
            return
        }
        let type = chat.raw.object("type")
        let plan = MessageActions.pinPlan(chatType: type?.type ?? "", isChannel: type?.bool("is_channel") ?? false,
                                          savedMessages: isSaved(chatId), peerName: peerShortName(chat))
        let run: (Bool) -> Void = { [weak self] checked in
            guard let self else { return }
            let flags = MessageActions.pinFlags(plan, checked: checked)
            if self.demo {
                self.announce("demo: pinChatMessage chat \(chatId) message \(id) silent \(flags.silent) only_for_self \(flags.onlyForSelf) (nothing sent)")
            } else {
                self.account.pinMessage(chatId, id, silent: flags.silent, onlyForSelf: flags.onlyForSelf)
            }
        }
        let option: ChatModal.Option
        switch plan {
        case .direct: run(false); return
        case .notifyMembers: option = .init(strings("Message.Context.Confirm.NotifyPin", fallback: "Notify all members"), on: true)
        case .pinForPeer(let name): option = .init(strings("Chat.Confirm.PinFor", fallback: "Pin for me and %@").replacingFirst("%@", with: name), on: false)
        }
        // verifyAlert's header defaults to the app's name.
        modal.alert(title: "AlkuGram", info: strings("Message.Context.Confirm.Pin1", fallback: "Would you like to pin this message?"),
                    options: [option], ok: strings("Message.Context.Pin", fallback: "Pin"), cancel: strings("Alert.Cancel", fallback: "Cancel")) { states in
            run(states.first ?? option.on)
        }
    }

    // MARK: - Forward

    public func forward(_ ids: [Int64], from chatId: Int64) {
        guard !HistoryStore.isSecret(chatId) else {
            announce(strings("Conversation.CopyProtectionForwardingDisabledSecret", fallback: "Forwards from this chat are restricted"))
            return
        }
        share.onSend = { [weak self] targets, comment in
            guard let self else { return }
            self.account.forwardMessages(ids, from: chatId, to: targets, comment: comment, asCopy: self.share.hidesNames, removeCaption: self.share.hidesCaptions)
            self.endSelection()
        }
        share.open(ids, from: chatId)
    }

    /// The Mac's ShareLinkObject: the same picker, sending the link with the comment on the next line to each chat.
    public func shareLink(_ link: String) {
        share.onSend = { [weak self] targets, comment in
            guard let self else { return }
            let text = ChatShare.linkText(link, comment: comment)
            if self.demo {
                self.announce("demo: share \(text.replacingOccurrences(of: "\n", with: " / ")) to \(targets) (nothing sent)")
            } else {
                for id in targets { self.account.sendText(text, to: id) }
            }
        }
        share.open([], from: 0)
    }

    /// A picture made here (the QR studio's poster), sent the same way.
    public func sharePicture(_ path: String, width: Int, height: Int, caption: String) {
        share.onSend = { [weak self] targets, comment in
            guard let self else { return }
            let text = comment.isEmpty ? caption : caption + "\n" + comment
            if self.demo {
                self.announce("demo: share a picture with \(text.replacingOccurrences(of: "\n", with: " / ")) to \(targets) (nothing sent)")
                return
            }
            let content: [String: Any] = [
                "@type": "inputMessagePhoto", "caption": ["@type": "formattedText", "text": text, "entities": [Any]()] as [String: Any],
                "photo": ["@type": "inputPhoto", "photo": ["@type": "inputFileLocal", "path": path], "width": width, "height": height] as [String: Any],
            ]
            for id in targets { self.account.send(content: content, to: id) }
        }
        share.open([], from: 0)
    }

    /// Calls are not built on Linux yet: says so in the Mac's alert, with the button's name as its title.
    public func explainCalls(_ what: String) {
        let text = russian ? "Звонки в AlkuGram для Linux пока не поддерживаются. Позвоните с телефона или с Mac."
                           : "Calls are not supported in AlkuGram for Linux yet. Please call from your phone or your Mac."
        modal.alert(title: what, info: text, ok: strings("Alert.OK", fallback: "OK"), cancel: "", confirm: { _ in })
        announce("\(what): calls are not supported yet")
    }

    // MARK: - Report

    /// The reasons demo mode offers (report.reason.loom's list) in place of TDLib's.
    static let demoReasons = [("spam", "ReportReason.Spam"), ("fake", "ReportReason.Fake"), ("violence", "ReportReason.Violence"),
                              ("porno", "ReportReason.Porno"), ("childAbuse", "ReportReason.ChildAbuse"), ("copyright", "ReportReason.Copyright"),
                              ("personalDetails", "ReportReason.PersonalDetails"), ("illegalDrugs", "ReportReason.Drugs"), ("custom", "ReportReason.Other")]

    /// Report Message (the Mac's reportComplicated for messages): TDLib's reportChat is asked step by step — with no
    /// option it answers the reasons, a picked reason may lead to more reasons or to the comment page, and the last
    /// step sends the report.
    public func reportMessages(_ ids: [Int64], chatId: Int64) {
        let title = strings(ids.count > 1 ? "Report.Complicated.Messages.Title" : "Report.Complicated.Message.Title",
                            fallback: ids.count > 1 ? "Report Messages" : "Report Message")
        if demo {
            modal.report(title: title, heading: "", rows: Self.demoReasons.map { ($0.0, strings($0.1)) }, pick: { [weak self] option in
                guard let self else { return }
                self.modal.report(title: title, heading: "", rows: [],
                                  comment: (self.strings("ReportReason.Other.Placeholder", fallback: "Description"),
                                            self.strings("Report.Complicated.SendReport", fallback: "Send Report")),
                                  pick: { _ in }, send: { [weak self] text in
                    self?.modal.close()
                    self?.announce("demo: reportChat chat \(chatId) messages \(ids) option \(option) text \"\(text)\" (nothing sent)")
                    self?.endSelection()
                })
            }, send: { _ in })
            return
        }
        reportStep(ids, chatId: chatId, title: title, option: "", text: "")
    }

    func reportStep(_ ids: [Int64], chatId: Int64, title: String, option: String, text: String) {
        modal.setBusy(true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.account.reportMessages(chatId, ids, option: option, text: text)
            switch result?.type {
            case "reportChatResultOptionRequired":
                let rows = (result?.objects("options") ?? []).map { (id: $0.string("id") ?? "", text: $0.string("text") ?? "") }
                self.modal.report(title: title, heading: result?.string("title") ?? "", rows: rows, pick: { [weak self] picked in
                    self?.reportStep(ids, chatId: chatId, title: title, option: picked, text: "")
                }, send: { _ in })
            case "reportChatResultTextRequired":
                let next = result?.string("option_id") ?? option
                self.modal.report(title: title, heading: "", rows: [],
                                  comment: (self.strings("Report.AdditionText.Placeholder", fallback: "Add a comment…"),
                                            self.strings("Report.Complicated.SendReport", fallback: "Send Report")),
                                  pick: { _ in }, send: { [weak self] comment in
                    self?.reportStep(ids, chatId: chatId, title: title, option: next, text: comment)
                })
            case "reportChatResultOk":
                self.modal.close()
                self.log("report sent")
                self.say(self.strings("Chat.Toast.ReportSuccess", fallback: "Telegram moderators will review your report. Thank you!"))
                self.endSelection()
            default:
                self.modal.close()
                self.log("report: \(result?.string("message") ?? result?.type ?? "no answer")")
                if let result { self.account.client.tell(result) }
            }
        }
    }

    // MARK: - Selection

    /// Starts selection mode with a message selected (the Mac's Select item).
    public func startSelection(_ id: Int64? = nil) {
        selected = id.map { history.albums[$0] ?? [$0] } ?? []
        selectionAnchor = id
        onSelection?()
    }

    /// Selecting starts with these; what can't be selected is left out.
    public func select(_ ids: [Int64]) {
        let able = Set(selectableIds)
        selected = ids.filter(able.contains)
        selectionAnchor = selected?.last
        onSelection?()
    }

    public func endSelection() {
        guard selected != nil else { return }
        selected = nil
        selectionAnchor = nil
        onSelection?()
    }

    /// The selectable messages of the open chat in the history's order (no service messages).
    var selectableIds: [Int64] {
        guard let chatId = history.chatId else { return [] }
        return account.history.messages(chatId).filter { !$0.isService }.map(\.id)
    }

    /// A click on a message while selecting: toggles it, or with Shift selects the range from the last clicked one.
    public func toggleSelection(_ id: Int64, range: Bool = false) {
        guard var list = selected, selectableIds.contains(id) else { return }
        let album = history.albums[id] ?? [id]
        if range, let anchor = selectionAnchor {
            for item in MessageActions.range(selectableIds, from: anchor, to: id) where !list.contains(item) { list.append(item) }
        } else if list.contains(id) {
            list.removeAll { album.contains($0) }
        } else {
            list += album.filter { !list.contains($0) }
        }
        let order = selectableIds
        selected = list.sorted { (order.firstIndex(of: $0) ?? 0) < (order.firstIndex(of: $1) ?? 0) }
        selectionAnchor = id
        onSelection?()
    }

    /// A drag over the messages from one to another: they are all taken, or all let go when the first one was selected. Moving
    /// back gives what the drag left its state from before.
    public func dragSelection(from: Int64, to: Int64, begins: Bool) {
        let order = selectableIds
        guard order.contains(from), order.contains(to) else { return }
        if begins { dragged = (selected ?? [], !(selected?.contains(from) ?? false)) }
        let range = Set(MessageActions.range(order, from: from, to: to).flatMap { history.albums[$0] ?? [$0] })
        let before = Set(dragged.base)
        selected = order.filter { range.contains($0) ? dragged.takes : before.contains($0) }
        selectionAnchor = to
        onSelection?()
    }

    /// The selection bar: its text, and whether Delete and Forward are allowed for every selected message.
    public func selectionBar() -> (text: String, dim: Bool, canDelete: Bool, canForward: Bool) {
        guard let ids = selected, let chatId = history.chatId else { return ("", true, false, false) }
        let list = messages(ids, in: chatId)
        let guessed = list.map { items(for: $0) }
        let canDelete = !list.isEmpty && guessed.allSatisfy { $0.contains { $0.id == "delete" } }
        let canForward = !list.isEmpty && guessed.allSatisfy { $0.contains { $0.id == "forward" } }
        let text = list.isEmpty ? strings("Message.ActionsPanel.EmptySelected", fallback: "Select messages")
            : strings.plural("Message.ActionsPanel.SelectedCount", list.count)
        return (text, list.isEmpty || (!canDelete && !canForward), canDelete, canForward)
    }

    /// The bar's text width (medium 14, as chat.input.selection.view.loom draws it).
    public static func barTextWidth(_ text: String) -> CGFloat {
        ChatPaneLibrary.width(text, LoomShapedFont.systemFont(ofSize: 14, weight: .medium))
    }

    public func deleteSelected() {
        guard let ids = selected, !ids.isEmpty, let chatId = history.chatId else { return }
        confirmDelete(ids, chatId: chatId)
    }

    public func forwardSelected() {
        guard let ids = selected, !ids.isEmpty, let chatId = history.chatId else { return }
        forward(ids, from: chatId)
    }

    /// Ctrl+C while selecting: the selected messages' texts (ChatSelectText.copy).
    public func copySelected() -> Bool {
        guard let ids = selected, !ids.isEmpty, let chatId = history.chatId else { return false }
        let list = messages(ids, in: chatId).map { (name: pane.senderName($0), date: $0.date, text: MessageMenu.copyText($0).isEmpty ? $0.text : MessageMenu.copyText($0)) }
        copy(MessageActions.copyText(list))
        return true
    }

    /// The history's `ix` entries for the selection (ChatLoomDrawnRowNative's check and slide): on each message's
    /// last row the check 15 from the right edge, centred (22 points: chat_toggle_selected, the 18-point ring
    /// centred in it), and outgoing bubbles moved 32 to the left. `heights` are the rows' heights by key.
    public func selectionInteractions(heights: [Int: CGFloat]) -> [String: Value] {
        guard let selected, let chatId = history.chatId else { return [:] }
        let set = Set(selected)
        var byMessage: [Int64: [Int]] = [:]
        for (key, id) in history.messageRows { byMessage[id, default: []].append(key) }
        let messages = Dictionary(account.history.messages(chatId).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var entries: [String: Value] = [:]
        let size: CGFloat = 22
        for (id, keys) in byMessage {
            guard let message = messages[id], !message.isService else { continue }
            let last = keys.max() ?? 0
            for key in keys {
                var fields: [String: Value] = ["dx": .num(message.isIncoming ? 0 : -32), "dd": .num(0.2)]
                if key == last, let h = heights[key] {
                    fields["ck"] = .record([
                        "x": .num(Double(history.width - size - 15)), "y": .num(Double(floor((h - size) / 2))),
                        "w": .num(Double(size)), "h": .num(Double(size)),
                        "u": .string("icon.chatToggleUnselected"), "uw": .num(18), "uh": .num(18), "ux": .num(2), "uy": .num(2),
                        "si": .string("icon.chatToggleSelected"), "sw": .num(22), "sh": .num(22), "sx": .num(0), "sy": .num(0),
                        "s": .bool(set.contains(id)), "in": .null,
                    ])
                }
                entries["\(key)"] = .record(fields)
            }
        }
        return entries
    }
}
