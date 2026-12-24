import AlkuCore
import AlkuLoom
import Foundation
import LoomUI
import LoomUICore
import TDClient

/// The menu of a phone number in a message (ChatController.openPhoneNumberContextMenu): copy it, and whose it is; and that of
/// a bank card's number (openBank): what its bank offers.
@MainActor
func openNumberMenu(_ value: String, isCard: Bool, in app: AppContext) {
    let at = app.shell.convert(PointerScript.last ?? app.window.mouseLocationOutsideOfEventStream, from: nil)
    let copy = MenuItem("copy", "Context.CopyToClipboard", "Copy to Clipboard", icon: "menu_copy")
    func show(_ items: [MenuItem], _ pick: @escaping (String) -> Void) {
        app.showMenu(items, at: at) { picked in
            guard picked == "copy" else { pick(picked); return }
            copyTelling(value)
        }
    }
    let digits = value.filter(\.isNumber)
    Task { @MainActor in
        if isCard {
            // A bank nobody knows only leaves the copying.
            let info = try? await app.account.client.request(TDObject("getBankCardInfo", ["bank_card_number": digits]))
            let actions = info?.objects("actions") ?? []
            let offers = actions.enumerated().map { MenuItem("bank:\($0.offset)", "", $0.element.string("text") ?? "", icon: "menu_open_with") }
            show([copy] + (offers.isEmpty ? [] : [.separator] + offers)) { picked in
                if picked.hasPrefix("bank:"), let index = Int(picked.dropFirst(5)), let url = actions[index].string("url") { openLink(url) }
            }
        } else {
            let user = try? await app.account.client.request(TDObject("searchUserByPhoneNumber", ["phone_number": digits, "only_local": false]))
            let id = user?.int("id")
            let name = [user?.string("first_name"), user?.string("last_name")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            show([copy, .separator, id == nil ? MenuItem("none", "Chat.Context.Phone.NotTelegram", "This number is not on Telegram", kind: .info)
                : MenuItem("user", "", name.isEmpty ? value : name, icon: "menu_open_profile")]) { picked in
                if picked == "user", let id { openProfile(id) }
            }
        }
    }
}

/// What the tag at a name in a group is ("<chat>:<user>:<owner, admin or member>:<tag>"; the Mac's showUserTagInfo).
@MainActor
func openTagInfo(_ value: String, in app: AppContext) {
    let parts = value.split(separator: ":", maxSplits: 3).map(String.init)
    guard parts.count == 4, let chat = Int64(parts[0]), let user = Int64(parts[1]) else { return }
    let strings = app.strings, kind = parts[2]
    let person = app.account.store.users[user]?.raw.string("first_name") ?? app.account.store.chats[user]?.title ?? ""
    let title = kind == "owner" ? strings("UserTag.Info.OwnerTag", fallback: "Owner Tag") : kind == "admin" ? strings("UserTag.Info.AdminTag", fallback: "Admin Tag")
        : strings("UserTag.Info.MemberTag", fallback: "Member Tag")
    let what = kind == "owner" ? strings("UserTag.Info.OwnerTagDesc", fallback: " is %1$@'s owner tag. %1$@ is the creator of %2$@.")
        : kind == "admin" ? strings("UserTag.Info.AdminTagDesc", fallback: " is %1$@'s admin tag. %1$@ is an administrator of %2$@.")
        : strings("UserTag.Info.CustomTagDesc", fallback: " is %1$@'s custom tag in %2$@.")
    app.modals.info(title: title, text: strings("UserTag.Info.TheTag", fallback: "The tag ") + "“" + parts[3] + "”"
        + what.replacingOccurrences(of: "%1$@", with: person).replacingOccurrences(of: "%2$@", with: app.account.store.chats[chat]?.title ?? ""))
}

/// The right button on a sender's photo beside a message (ChatAvatarContextMenu): their profile, a chat with them, a mention
/// in the message field, and all they wrote here. What an admin may do to them is in their profile.
@MainActor
func openSenderMenu(_ peer: Int64, at point: CGPoint) {
    let store = account.store, user = store.users[peer]
    var items = [MenuItem("info", "Chat.Context.Peer.OpenInfo", "Open Profile", icon: "menu_open_profile"),
                 MenuItem("chat", "Chat.Context.Peer.SendMessage", "Send Message", icon: "menu_read")]
    if user != nil { items.append(MenuItem("mention", "Chat.Context.Peer.Mention", "Mention", icon: "menu_atsign")) }
    if app.pane.searchesBySender { items.append(MenuItem("search", "ShortcutsController.Chat.SearchMessages", "Search Messages", icon: "menu_search")) }
    app.showMenu(items, at: point) { picked in
        switch picked {
        case "info": openProfile(peer)
        case "chat": Task { @MainActor in
            if let chat = await app.pickers.chat(for: peer) { openChat(chat) } else { NotHere.tell("chat with this person") }
        }
        case "mention": if let user { app.pane.field.insert(ComposerSuggestions.mention(user)); app.pane.field.focus() }
        default: app.pane.search(from: TDObject(user == nil ? "messageSenderChat" : "messageSenderUser", [user == nil ? "chat_id" : "user_id": peer]))
        }
    }
}
