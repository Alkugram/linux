import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient

/// New chats the owner of a joined shared folder has added: asked for while that folder is open, shown as a banner over its
/// chats, joined or put off in the window of `folder.sharing` (its mode "updates").
@MainActor public final class FolderUpdates {
    let account: Account, sharing: FolderSharing
    public private(set) var chats: [Int64: [Int64]] = [:]
    public var onChange: (() -> Void)?
    public var demo = false
    private var asked: [Int64: Date] = [:]

    public init(account: Account, sharing: FolderSharing) { (self.account, self.sharing) = (account, sharing) }

    /// getChatFolderNewChats, not oftener than TDLib allows (chat_folder_new_chats_update_period).
    public func check(_ folder: Int64) async {
        let info = sharing.info(folder)
        guard demo || info?.bool("is_shareable") == true && info?.bool("has_my_invite_links") != true else { return }
        let period = Double((account.store.options["chat_folder_new_chats_update_period"] as? Int64) ?? 300)
        if let last = asked[folder], Date().timeIntervalSince(last) < period { return }
        asked[folder] = Date()
        guard let result = try? await sharing.request("getChatFolderNewChats", ["chat_folder_id": folder]) else { return }
        chats[folder] = ChatSearch.ids(result["chat_ids"])
        onChange?()
    }

    public func open(_ folder: Int64) {
        guard let new = chats[folder], !new.isEmpty else { return }
        sharing.offer(folder, new) { [weak self] in
            self?.chats[folder] = nil
            self?.onChange?()
        }
    }

    /// The banner's cross: none of them.
    public func dismiss(_ folder: Int64) {
        guard chats[folder]?.isEmpty == false else { return }
        chats[folder] = nil
        onChange?()
        Task { @MainActor in _ = try? await sharing.request("processChatFolderNewChats", ["chat_folder_id": folder, "added_chat_ids": [Int64]()]) }
    }
}
