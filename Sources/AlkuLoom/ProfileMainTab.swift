import AlkuCore
import Foundation
import TDClient

/// The main tab of a page (peerMediaMainTab): one's own profile and a channel one may edit each have one; it stands first
/// and is open when the page opens. A tab's menu sets it (setMainProfileTab, setSupergroupMainProfileTab).
extension ProfileLibrary {
    /// TDLib's `ProfileTab` of the tabs that may be one.
    static let mainTabs: [(tab: String, type: String)] = [("stories", "profileTabPosts"), ("gifts", "profileTabGifts"), ("media", "profileTabMedia"), ("files", "profileTabFiles"),
                                                         ("links", "profileTabLinks"), ("music", "profileTabMusic"), ("voice", "profileTabVoice"), ("gifs", "profileTabGifs")]

    /// The tab the page's owner chose.
    var mainTab: String? {
        let type = fullInfo?.object("main_profile_tab")?.type
        return Self.mainTabs.first { $0.type == type }?.tab
    }

    public func canSetMainTab(_ id: String) -> Bool {
        guard id != availableTabs.first?.id, Self.mainTabs.contains(where: { $0.tab == id }) else { return false }
        if kind == .saved { return true }
        guard kind == .channel, let chat = mediaChatId else { return false }
        return account.chatRights(chat)?.canChangeInfo == true
    }

    @MainActor public func setMainTab(_ id: String) async throws {
        guard canSetMainTab(id), let type = Self.mainTabs.first(where: { $0.tab == id })?.type else { return }
        let tab: [String: Any] = ["@type": type]
        if kind == .saved { try await account.client.request(TDObject("setMainProfileTab", ["main_profile_tab": tab])) } else if let group = supergroupId {
            try await account.client.request(TDObject("setSupergroupMainProfileTab", ["supergroup_id": group, "main_profile_tab": tab]))
        }
        reloadInfo()
    }
}
