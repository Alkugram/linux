import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// Posts suggested to channels (branch mac7-topics): approving, declining and changing one from its message's menu, and
/// suggesting one from the menu of a channel's direct messages. Called by installTopics.
func installSuggestedPosts(_ app: AppContext) {
    let posts = SuggestedPosts(account: app.account, pane: app.pane, strings: app.strings)
    var stars: Int64 = 0, grams: Int64 = 0
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in
        raw?(update)
        if update.type == "updateOwnedStarCount" { stars = update.object("star_amount")?.int("star_count") ?? 0 }
        if update.type == "updateOwnedGramCount" { grams = update.int("gram_amount") ?? 0 }
    }
    func attempt(_ body: @escaping () async throws -> Void) {
        Task { @MainActor in
            do { try await body() } catch { if (error as? TDError)?.code == 406 { return }; app.modals.toast((error as? TDError)?.message ?? app.strings("UnknownError", fallback: "An error occurred, please try again later.")) }
            LoomTransaction.flush()
        }
    }
    func option(_ name: String, _ usual: Int64) -> Value { .double(Double((app.account.store.options[name] as? NSNumber)?.int64Value ?? usual)) }

    /// The Mac's chat.edit_post_suggestion.loom.
    func editor(_ mode: String, _ terms: SuggestedPostTerms, chat: Int64) async -> SuggestedPostTerms? {
        let isTon = terms.gramCents > 0
        var opening: [String: Value] = [:]
        if !terms.isFree { opening = ["currency": .string(isTon ? "TON" : "XTR"), "amount": .double(Double(isTon ? terms.gramCents * 10_000_000 : terms.stars)), "nanos": .int(0)] }
        let peer = app.account.store.chats[chat]?.title ?? ""
        var modal: Modal?
        let value: Value? = await withCheckedContinuation { done in
            modal = app.modals.open("chat.edit_post_suggestion", state: [
                "mode": .string(mode), "opening": .record(LoomRecord(opening)), "date": terms.date == 0 ? .null : .int(terms.date),
                "limits": .record(["minStars": option("suggested_post_star_count_min", 5), "maxStars": option("suggested_post_star_count_max", 100_000),
                                   "minNanotons": .double(1e9), "maxNanotons": .double(1e13)]),
                "rates": .record(["stars": .double(0.013), "ton": .double(3)]),
            ], libraries: ["suggestedPost", "tonFunding"], implement: { libraries in
                libraries.implementSource("suggestedPost.details") { _, _, emit in
                    emit(.record(["peer": .string(peer), "stars": .double(Double(stars)), "starsNanos": .int(0), "ton": .double(Double(grams))]))
                    return {}
                }
                libraries.implement("suggestedPost.dateLabel") { .string(app.pane.suggestedDate($0.first?.asInt ?? 0)) }
                libraries.implement("tonFunding.amount") { args in
                    let hundredths = (args.first?.asInt ?? 0) / 10_000_000
                    return .string(hundredths % 100 == 0 ? "\(hundredths / 100)" : String(format: "%d.%02d", hundredths / 100, hundredths % 100))
                }
                libraries.implementAction("suggestedPost.pickDate") { args, call in
                    let event = args.first?.asString ?? "", reset = args.count > 3 ? args[3].asString ?? "" : ""
                    call.reply()
                    if !reset.isEmpty { _ = modal?.view.handle(event, [.null]); return }
                    pickDate(title: args[1].asString ?? "", button: args[2].asString ?? "") { _ = modal?.view.handle(event, [.int($0)]) }
                }
                libraries.implementAction("suggestedPost.topUp") { _, call in
                    app.modals.toast(app.strings("AlkuGram.Suggest.LowBalance", fallback: "You don't have enough for this offer."))
                    call.reply()
                }
            }, done: { done.resume(returning: $0) })
            let hosted = modal?.view.hostedLayers
            modal?.view.hostedLayers = { topicIcons.currencyLayer($0) ?? hosted?($0) }
        }
        guard case .record(let result)? = value, let amount = result["amount"]?.asDouble else { return nil }
        let ton = result["currency"]?.asString == "TON"
        return SuggestedPostTerms(stars: ton ? 0 : Int64(amount), gramCents: ton ? Int64(amount / 1e7) : 0, date: result["date"]?.asInt ?? 0)
    }

    func act(_ item: String, _ message: HistoryMessage) -> Bool {
        guard let post = message.suggestedPost else { return false }
        switch item {
        case "suggest.approve":
            // What it costs the writer is asked by the payment card (PaidMessages).
            attempt {
                guard let date = await approvalDate(post) else { return }
                try await posts.approve(message, date: date)
            }
        case "suggest.decline":
            attempt {
                guard let comment = await app.modals.input(title: app.strings("DeclineSuggestPost.Title"), placeholder: app.strings("DeclineSuggestPost.Placeholder.Comment"),
                                                           limit: 128, ok: app.strings("DeclineSuggestPost.Action.Reject"), allowsEmpty: true) else { return }
                try await posts.decline(message, comment: comment)
            }
        case "suggest.offer":
            attempt {
                guard let terms = await editor(posts.isAdministered(message.chatId) ? "suggest" : "edit", post.terms, chat: message.chatId), terms != post.terms else { return }
                try await posts.offer(message, terms)
            }
        default: return false
        }
        return true

        /// Asks, and when the suggestion left the time open, when: 0 for now, nil for no.
        func approvalDate(_ post: SuggestedPost) async -> Int? {
            let who = message.senderUserId.flatMap { app.account.store.users[$0]?.name } ?? ""
            let text = app.strings("Chat.SuggestPost.Publish.ConfirmInfoFree").replacingOccurrences(of: "%1$@", with: who).replacingOccurrences(of: "**", with: "")
                + "\n\n" + app.pane.termsText(post.terms)
            var buttons = [ModalHost.Button("ok", app.strings("Chat.SuggestPost.Publish.ConfirmButton"), .accent)]
            if post.terms.date == 0 { buttons.append(.init("date", app.strings("Edit.PostSuggestion.Date.Title"))) }
            buttons.append(.init("cancel", app.strings("Modal.Cancel", fallback: "Cancel")))
            switch await app.modals.alert(title: app.strings("Chat.SuggestPost.Publish.ConfirmHeader"), text: text, buttons: buttons).button {
            case "ok": return 0
            case "date":
                return await withCheckedContinuation { done in
                    pickDate(title: app.strings("Edit.PostSuggestion.Date.Title"), button: app.strings("Edit.PostSuggestion.Date.Done"), closed: { done.resume(returning: nil) }) { done.resume(returning: $0) }
                }
            default: return nil
            }
        }
    }

    app.actions.addMenu({ posts.menu($1, for: $0) }, pick: act)
    // The buttons under the message.
    let click = historyClicks.onClick
    historyClicks.onClick = { target, row in
        guard let (id, action) = SuggestedPostAction.parse(target) else { click?(target, row); return }
        print("alkugram: click \(target)")
        guard let chat = app.history.chatId, let message = app.account.history.messages(chat).first(where: { $0.id == id }), message.deletedAt == nil, message.suggestedPost?.state == .pending else { return }
        _ = act("suggest." + action.rawValue, message)
    }

    let items = chatMenu.moreItems, pick = chatMenu.pickMore
    chatMenu.moreItems = { chat, menu in
        let menu = items?(chat, menu) ?? menu
        if posts.hasDirectMessages(chat) { return menu + [.separator, MenuItem("suggest.direct", "ChannelMessages.Title", "Direct Messages", icon: "menu_open_with")] }
        guard posts.takesPosts(chat) else { return menu }
        return [MenuItem("suggest.new", "Edit.PostSuggestion.Title.New", "Suggest Terms", icon: "menu_edit"), .separator] + menu
    }
    chatMenu.pickMore = { item, chat in
        if item == "suggest.direct" {
            attempt {
                guard let id = await posts.directMessages(of: chat) else { throw TDError(code: 404, message: app.strings("UnknownError")) }
                app.openChat(id)
            }
            return true
        }
        guard item == "suggest.new" else { return pick?(item, chat) ?? false }
        Task { @MainActor in
            guard let terms = await editor("new", app.pane.sendDefaults.suggestedPost ?? SuggestedPostTerms(), chat: chat) else { return }
            // Another chat may be open by now.
            if app.pane.writeChatId == chat { app.pane.setSuggestedPost(terms) }
        }
        return true
    }
}

/// The app's date picker over whatever is open.
private func pickDate(title: String, button: String, closed: (() -> Void)? = nil, chosen: @escaping (Int) -> Void) {
    if let parent = dateOverlay.superview { parent.addSubview(dateOverlay) }
    var answered = false
    let change = dateSelector.onChange
    dateSelector.open(title: title, button: button) { answered = true; chosen(Int($0.timeIntervalSince1970)) }
    guard let closed else { return }
    dateSelector.onChange = {
        change?()
        guard !dateSelector.isOpen else { return }
        dateSelector.onChange = change
        DispatchQueue.main.async { if !answered { closed() } }
    }
}
