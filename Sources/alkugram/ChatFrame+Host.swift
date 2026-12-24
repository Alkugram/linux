import AlkuCore
import AlkuLoom
import Foundation
import LoomUI
import TDClient

/// What the bars of the chat's frame open (branch cmp1-header): the news bar under a channel (ChatInputNewsChannelActions),
/// the circles beside it, the bars about Premium and boosts, a closed topic's and a paid chat's panels under the title.
///   --forum <tabs|sidebar|list>   demo: how the demo's forum shows its topics       --video-chat <empty|planned>   demo: the open chat's
@MainActor func installChatFrame(_ app: AppContext) {
    let pane = app.pane, account = app.account, strings = app.strings
    func failed() { app.modals.toast(strings("UnknownError", fallback: "An error occurred, please try again later.")) }
    func say(_ key: String, _ fallback: String, _ chat: Int64) {
        app.modals.toast(strings(key, fallback: fallback).replacingOccurrences(of: "%1$@", with: account.store.chats[chat]?.title ?? ""))
    }
    func send(_ request: TDObject, _ done: @escaping (TDObject) -> Void) {
        account.client.send(request) { result in if result.type == "error" { failed() } else { done(result) }; LoomTransaction.flush() }
    }
    /// The bar's place in the window, for its menu.
    func barPoint(_ rows: Int) -> CGPoint {
        let chat = app.shell.chatFrame
        return CGPoint(x: chat.midX - 90, y: chat.maxY - 60 - CGFloat(rows) * 28 - 12)
    }
    func isIn(_ chat: Int64, _ list: String) -> Bool { account.store.chats[chat]?.raw.objects("positions").contains { $0.object("list")?.type == list } == true }

    /// The channel goes to News only, or to the chats too; one not joined yet is joined.
    func add(_ chat: Int64, onlyNews: Bool) {
        send(TDObject("toggleChatIsHiddenFromChatLists", ["chat_id": chat, "is_hidden_from_chat_lists": onlyNews])) { result in
            if result.type == "chatJoinResultRequestSent" {
                app.modals.info(title: strings("Chat.SendJoinRequest.Title", fallback: "Request to join sent"), text: strings("Chat.SendJoinRequest.Info", fallback: "You will be able to join once an admin approves your request."))
            } else if onlyNews { say("Chat.InputStateContainers.AddedToNewsConfirmation", "%1$@ added to News tab.", chat) }
            else { say("Chat.InputStateContainers.AddedToChatsConfirmation", "%1$@ added to Chats.", chat) }
        }
    }
    func leave(_ chat: Int64, news: Bool) {
        Task { @MainActor in
            let title = strings(news ? "Chat.InputStateContainers.RemoveFromNews" : "Chat.InputStateContainers.RemoveFromChats", fallback: news ? "Remove from News" : "Remove from Chats")
            guard await app.modals.confirm(title: title, text: account.store.chats[chat]?.title ?? "", ok: title, destructive: true) else { return }
            send(TDObject("leaveChat", ["chat_id": chat])) { _ in
                if news { say("Chat.InputStateContainers.RemovedFromNewsConfirmation", "%1$@ removed from News.", chat) }
                else { say("Chat.InputStateContainers.RemovedFromChatsConfirmation", "%1$@ removed from Chats.", chat) }
            }
        }
    }
    func news(_ chat: Int64) {
        guard let state = pane.newsPlace else { return }
        if state == "add" { add(chat, onlyNews: true); return }
        let muted = account.store.chats[chat]?.muted == true, archived = isIn(chat, "chatListArchive")
        func item(_ id: String, _ key: String, _ fallback: String, _ icon: String) -> MenuItem { MenuItem(id, "Chat." + key, fallback, destructive: id == "leave", icon: icon) }
        let items = state == "news"
            ? [item("chats", "InputStateContainers.AddToChats", "Add to Chats", "menu_message"), item("leave", "InputStateContainers.RemoveFromNews", "Remove from News", "menu_delete")]
            : [muted ? item("unmute", "InputStateContainers.Notify", "Notify", "menu_unmuted") : item("mute", "InputStateContainers.DoNotNotify", "Do Not Notify", "menu_mute"),
               archived ? item("unarchive", "Context.Unarchive", "Unarchive", "menu_unarchive") : item("archive", "Context.Archive", "Archive", "menu_archive"),
               item("leave", "InputStateContainers.RemoveFromChats", "Remove from Chats", "menu_leave")]
        app.showMenu(items, at: barPoint(items.count)) { picked in
            switch picked {
            case "chats": add(chat, onlyNews: false)
            case "leave": leave(chat, news: state == "news")
            case "mute", "unmute": chatMenu.setMuted(chat, picked == "mute")
            default: send(TDObject("addChatToList", ["chat_id": chat, "chat_list": ["@type": picked == "archive" ? "chatListArchive" : "chatListMain"]])) { _ in }
            }
        }
    }

    pane.onState = { what in
        guard let chat = pane.writeChatId else { return }
        switch what {
        case "news": news(chat)
        case "premium": openPremiumPage()
        case "boost":
            send(TDObject("getChatBoostStatus", ["chat_id": chat])) { status in
                adminHost?.admin.openBoost(chat, status) { pane.reloadState() }
            }
        case "left":
            Task { @MainActor in
                if let direct = await account.fullInfo(chat)?.int("direct_messages_chat_id"), direct != 0 { openChat(direct, over: true) } else { failed() }
            }
        case "right":
            if pane.supergroup(chat)?.bool("is_broadcast_group") == true { app.modals.toast(strings("Chat.Gigagroup.Help", fallback: "Only admins can send messages in this group.")) }
            else { starsLibrary?.openCatalogue(for: chat) }
        case _ where what.hasPrefix("open:"): if let other = Int64(what.dropFirst(5)) { navigator.over { if account.store.chats[other] != nil { app.openChat(other) } else { peerActions?.openPerson(other) } } }
        default: break
        }
    }
    pane.panels.onRestartTopic = {
        guard let chat = pane.chatId, case .forum(let topic)? = pane.place?.topic else { return }
        send(TDObject("toggleForumTopicIsClosed", ["chat_id": chat, "forum_topic_id": topic, "is_closed": false])) { _ in }
    }
    pane.panels.onRemoveFee = { fee in
        Task { @MainActor in
            let paid = fee.topic.map { TDObject("getDirectMessagesChatTopicRevenue", ["chat_id": fee.chat, "topic_id": $0]) } ?? TDObject("getPaidMessageRevenue", ["user_id": fee.user])
            let stars = (try? await account.client.request(paid))?.int("star_count") ?? 0
            let text = strings(fee.topic == nil ? "Chat.Header.RemoveFee.Confirm.Info" : "Chat.Header.RemoveFee.Monoforum.Confirm.Info", fallback: "Are you sure you want to allow **%@** to message you for free?")
                .replacingOccurrences(of: "%1$@", with: fee.name).replacingOccurrences(of: "%@", with: fee.name).replacingOccurrences(of: "**", with: "")
            let refund = strings("Chat.Header.RemoveFee.Confirm.Option", fallback: "Refund already paid **%@**?").replacingOccurrences(of: "%@", with: "⭐️\(stars)").replacingOccurrences(of: "**", with: "")
            let answer = await app.modals.alert(title: strings("Chat.Header.RemoveFee.Confirm.Header", fallback: "Remove Fee"), text: text, options: stars > 0 ? [(refund, false)] : [],
                                                buttons: [.init("ok", strings("Chat.Header.RemoveFee.Confirm.OK", fallback: "Yes"), .accent), .init("cancel", strings("Alert.Cancel", fallback: "Cancel"))])
            guard answer.button == "ok" else { return }
            let returns = answer.options.first ?? false
            let request = fee.topic.map { TDObject("setDirectMessagesChatTopicCanSendUnpaidMessages", ["chat_id": fee.chat, "topic_id": $0, "can_send_unpaid_messages": true, "refund_payments": returns]) }
                ?? TDObject("allowUnpaidMessagesFromUser", ["user_id": fee.user, "refund_payments": returns])
            send(request) { _ in pane.reloadState() }
        }
    }

    guard let demo = app.demo else { return }
    if let layout = app.option("--forum") {
        app.after(0.2) {
            var fields = account.store.supergroups[5]?.fields ?? [:]
            fields["has_forum_tabs"] = layout == "tabs"
            fields["has_forum_sidebar"] = layout == "sidebar"
            demo.server.push(TDObject("updateSupergroup", ["supergroup": fields]))
        }
    }
    if let call = app.option("--video-chat") {
        app.after(1.5) {
            pane.panels.call = TDObject("groupCall", ["id": 77, "participant_count": call == "empty" || call == "planned" ? 0 : 3, "scheduled_start_date": call == "planned" ? Int(Date().timeIntervalSince1970) + 5000 : 0])
            if let chat = pane.chatId { demo.server.push(TDObject("updateChatVideoChat", ["chat_id": chat, "video_chat": ["@type": "videoChat", "group_call_id": 77, "has_participants": call == "full"]])) }
        }
    }
}
