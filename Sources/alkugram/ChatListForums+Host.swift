import AlkuCore
import AlkuLoom
import Foundation
import LoomUI
import TDClient

/// Topics in the forums' rows of the chat list, and the banner about a shared folder's new chats.
@MainActor func installChatListForums(_ app: AppContext) {
    let account = app.account
    // The demo's forums answer a moment later.
    app.after(app.demo == nil ? 0 : 0.5) { chatList.askTopics = { account.topics.preview($0) }; chatList.setNeedsUpdate() }
    customEmoji.picture = { $0.hasPrefix("avatar:") ? app.avatars.image($0) : $0.hasPrefix("markup:") ? appTheme.markupIcon($0) : $0.hasPrefix("icon.") ? appTheme.icons.image($0) : topicIcons.image($0) }
    func colors() { chatList.topicBlockColor = app.palette["grayText"].withAlpha(0.1).hex }
    colors()
    app.onTheme { _ in colors(); chatList.setNeedsUpdate() }
    account.topics.onChange { chat in if account.store.chats[chat] != nil, chat != account.store.myId { chatList.setNeedsUpdate() } }
    chatList.onTopic = { chat, topic in app.openChat(chat); openTopic(app, chat, topic) }

    guard let sharing = folderSharing else { return }
    let updates = FolderUpdates(account: account, sharing: sharing)
    updates.onChange = { chatList.setNeedsUpdate() }
    chatList.newFolderChats = { id in MainActor.assumeIsolated { updates.chats[id]?.count ?? 0 } }
    chatList.onFolderUpdates = { close in
        guard case let .folder(id) = chatList.list else { return }
        MainActor.assumeIsolated { close ? updates.dismiss(id) : updates.open(id) }
    }
    if let demo = app.demo, app.flag("--demo-folder-updates") {
        // Two new chats in the first folder.
        demo.server.on("getChatFolderNewChats") { _ in TDObject("chats", ["total_count": 2, "chat_ids": [3003, 4001]]) }
        demo.server.on("processChatFolderNewChats") { print("alkugram: folders: processChatFolderNewChats \($0["added_chat_ids"] ?? "") (demo)"); return TDObject("ok") }
        app.after(0.5) { if let id = account.store.folders.first?.id { folderService.demoShared(id); updates.demo = true } }
    }
    // The open folder, when it opens and every minute after (`check` keeps TDLib's period).
    func check() { if case let .folder(id) = chatList.list { Task { @MainActor in await updates.check(id) } } }
    let opened = chatList.onList
    chatList.onList = { opened?(); check() }
    Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { check() } }
}
