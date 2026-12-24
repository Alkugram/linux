import AlkuCore
import Foundation
import TDClient

extension DemoSettings {
    /// Shared folders' links and Telegram's suggested folders. The folders themselves are ChatFolderService's in demo mode.
    func installFolders() {
        var links: [Int64: [[String: Any]]] = [:], made = 0
        func chats(_ folder: Int64) -> [Int64] {
            (account?.store.list(.folder(folder)) ?? []).filter { account?.store.chats[$0]?.userId == nil }
        }
        func link(_ url: String, _ name: String, _ chats: [Int64]) -> [String: Any] { Self.object("chatFolderInviteLink", ["invite_link": url, "name": name, "chat_ids": chats]) }
        server.on("getChatFolderInviteLinks") { request in TDObject("chatFolderInviteLinks", ["invite_links": links[request.int("chat_folder_id") ?? 0] ?? []]) }
        server.on("getChatsForChatFolderInviteLink") { request in
            let found = chats(request.int("chat_folder_id") ?? 0)
            return TDObject("chats", ["total_count": found.count, "chat_ids": found])
        }
        server.on("createChatFolderInviteLink") { request in
            made += 1
            let new = link("https://t.me/addlist/demo\(made)", request.string("name") ?? "", ChatSearch.ids(request["chat_ids"]))
            links[request.int("chat_folder_id") ?? 0, default: []].append(new)
            return TDObject(new)
        }
        server.on("editChatFolderInviteLink") { request in
            let folder = request.int("chat_folder_id") ?? 0, url = request.string("invite_link") ?? ""
            let new = link(url, request.string("name") ?? "", ChatSearch.ids(request["chat_ids"]))
            links[folder] = links[folder]?.map { $0["invite_link"] as? String == url ? new : $0 }
            return TDObject(new)
        }
        server.on("deleteChatFolderInviteLink") { request in
            links[request.int("chat_folder_id") ?? 0]?.removeAll { $0["invite_link"] as? String == request.string("invite_link") }
            return TDObject("ok")
        }
        server.on("getChatFolderChatsToLeave") { request in
            let found = Array(chats(request.int("chat_folder_id") ?? 0).prefix(1))
            return TDObject("chats", ["total_count": found.count, "chat_ids": found])
        }
        server.on("getRecommendedChatFolders") { [weak self] _ in
            func folder(_ title: String, _ icon: String, _ fields: [String: Any], _ text: String) -> [String: Any] {
                var rules = ChatFolderRules(title: title, icon: icon).td
                rules.merge(fields) { _, new in new }
                return Self.object("recommendedChatFolder", ["folder": rules, "description": text])
            }
            let all = [folder("Unread", "Unread", ["exclude_read": true, "include_contacts": true, "include_non_contacts": true, "include_groups": true, "include_channels": true, "include_bots": true], "All new messages from private chats, groups and channels."),
                       folder("Bots", "Bots", ["include_bots": true], "Only messages from bots.")]
            let have = Set(self?.account?.store.folders.map(\.title) ?? [])
            return TDObject("recommendedChatFolders", ["chat_folders": all.filter { !have.contains(ChatFolderRules(TDObject($0["folder"] as? [String: Any] ?? [:])).title) }])
        }
    }
}
