import AlkuCore
import AlkuTheme
import Foundation
import LoomLinux
import TDClient

/// Demo mode's answers about people and groups: invented full info, members, shared media, common groups, photos and
/// calls, in pages as TDLib gives them, so that the profile runs the code a real account does.
public final class DemoProfiles {
    let account: Account
    let server: FakeTDServer
    var blocked: Set<Int64> = []
    /// Contacts whose photo this account set for itself.
    private var personal: [Int64: Bool] = [:]
    var notes: [Int64: String] = [2001: "Met at the Linux meetup, likes dark themes"]
    private let compose: DemoCompose
    static let extraMembers: ClosedRange<Int64> = 7001...7240

    public init(account: Account, server: FakeTDServer) {
        self.account = account
        self.server = server
        compose = DemoCompose(account: account, server: server)
        Demo.installLinkPreviews(on: server)
        let t = Int(Date().timeIntervalSince1970)
        func failed(_ request: TDObject) -> TDObject { TDObject("error", ["code": 404, "message": "The demo has no answer for \(request.type)"]) }
        func page(_ all: [Any], _ request: TDObject) -> [Any] {
            Array(all.dropFirst(Int(request.int("offset") ?? 0)).prefix(Int(request.int("limit") ?? 100)))
        }
        server.on("getUserFullInfo") { [unowned self] request in
            let id = request.int("user_id") ?? 0
            var fields = Demo.info(id).0?.fields ?? ["@type": "userFullInfo"]
            if let clip = ChatHistoryLibrary.demoClip("round.mp4"), Self.moves {
                fields["photo"] = ["@type": "chatPhoto", "id": "78", "added_date": 0, "sizes": [Any](), "animation": ["@type": "animatedChatPhoto", "length": 640, "main_frame_timestamp": 0,
                    "file": ["@type": "file", "id": 990_002, "local": ["@type": "localFile", "is_downloading_completed": true, "path": clip] as [String: Any]] as [String: Any]] as [String: Any]] as [String: Any]
            }
            // The privacy pages' list, where the demo has them: both show the same people.
            if DemoSecurity.shared?.blocked.contains(id) ?? blocked.contains(id) { fields["block_list"] = ["@type": "blockListMain"] }
            if personal[id] == true { fields["personal_photo"] = ["@type": "chatPhoto", "id": "77", "added_date": 0, "sizes": [Any]()] as [String: Any] }
            if let note = notes[id] { fields["note"] = ["@type": "formattedText", "text": note, "entities": [Any]()] as [String: Any] }
            return TDObject(fields)
        }
        server.on("setUserPersonalProfilePhoto") { [unowned self] request in
            personal[request.int("user_id") ?? 0] = request.object("photo") != nil
            return TDObject("ok")
        }
        server.on("suggestUserProfilePhoto") { _ in TDObject("ok") }
        // Songs on a profile: Marina's, and the user's own, which can be moved and taken out.
        var moved: [Int64: [[String: Any]]] = [:]
        func songs(of user: Int64) -> [[String: Any]] { moved[user] ?? (user == 2001 || user == 1000 ? Demo.profileSongs(user) : []) }
        func fileId(_ song: [String: Any]) -> Int64 { TDObject(song).object("audio")?.int("id") ?? 0 }
        server.on("getUserProfileAudios") { request in
            let all = songs(of: request.int("user_id") ?? 0)
            return TDObject("audios", ["total_count": all.count, "audios": page(all, request)])
        }
        server.on("removeProfileAudio") { request in
            moved[1000] = songs(of: 1000).filter { fileId($0) != request.int("file_id") }
            return TDObject("ok")
        }
        server.on("setProfileAudioPosition") { request in
            var all = songs(of: 1000)
            guard let from = all.firstIndex(where: { fileId($0) == request.int("file_id") }) else { return failed(request) }
            let song = all.remove(at: from), after = request.int("after_file_id") ?? 0
            all.insert(song, at: after == 0 ? 0 : (all.firstIndex { fileId($0) == after } ?? all.count - 1) + 1)
            moved[1000] = all
            return TDObject("ok")
        }
        // The invented calls again and again, a few days apart.
        var cleared = false
        server.on("deleteAllCallMessages") { _ in cleared = true; return TDObject("ok") }
        server.on("searchCallMessages") { request in
            if cleared { return TDObject("foundMessages", ["total_count": 0, "messages": [Any](), "next_offset": ""]) }
            let week = Demo.calls(account.store)
            let all = (0..<20).flatMap { turn in week.map { call -> TDObject in
                var fields = call.fields
                fields["id"] = (call.int("id") ?? 0) - Int64(turn * 100)
                fields["date"] = (call.int("date") ?? 0) - Int64(turn * 4 * 86_400)
                return TDObject(fields)
            } }.filter { !request.bool("only_missed") || CallPages.isMissed($0) }
            let start = Int(request.string("offset") ?? "") ?? 0, limit = Int(request.int("limit") ?? 50)
            return TDObject("foundMessages", ["total_count": all.count, "messages": all.dropFirst(start).prefix(limit).map(\.fields), "next_offset": start + limit < all.count ? "\(start + limit)" : ""])
        }
        server.on("getUser") { [unowned self] request in
            let id = request.int("user_id") ?? 0
            if let raw = account.store.users[id]?.raw { return raw }
            guard Self.extraMembers.contains(id) else { return failed(request) }
            return TDObject(Self.member(id))
        }
        server.on("getChat") { request in account.store.chats[request.int("chat_id") ?? 0]?.raw ?? failed(request) }
        server.on("getSupergroup") { request in
            if let id = request.int("supergroup_id"), id > 2 { return account.store.supergroups[id] ?? failed(request) }
            return Demo.info(request.int("supergroup_id") == 2 ? 4001 : 3001).1 ?? failed(request)
        }
        server.on("getSupergroupFullInfo") { request in
            if let id = request.int("supergroup_id"), id > 2 { return TDObject("supergroupFullInfo", ["member_count": account.store.supergroups[id]?.int("member_count") ?? 1, "description": id > 4000 && id < 5000 ? "An invented channel." : ""]) }
            return Demo.info(request.int("supergroup_id") == 2 ? 4001 : 3001).0 ?? failed(request)
        }
        server.on("getSupergroupMembers") { [unowned self] request in
            var all = Demo.members(3001, history: account.history.messages(3001), me: account.store.myId ?? 0).map { id, role, rank -> [String: Any] in
                let status = role == "owner" ? "chatMemberStatusCreator" : role == "admin" ? "chatMemberStatusAdministrator" : "chatMemberStatusMember"
                return ["@type": "chatMember", "member_id": Account.sender(id), "tag": rank, "status": ["@type": status], "joined_chat_date": t - 86_400]
            }
            all += Self.extraMembers.map { ["@type": "chatMember", "member_id": Account.sender($0), "tag": "", "status": ["@type": "chatMemberStatusMember"], "joined_chat_date": t] }
            let filter = request.object("filter")
            if filter?.type == "supergroupMembersFilterAdministrators" {
                all = all.filter { (($0["status"] as? [String: Any])?["@type"] as? String) != "chatMemberStatusMember" }
            } else if filter?.type == "supergroupMembersFilterSearch", let text = filter?.string("query") {
                all = all.filter { self.name(TDObject($0).object("member_id")?.int("user_id") ?? 0).localizedCaseInsensitiveContains(text) }
            }
            return TDObject("chatMembers", ["total_count": all.count, "members": page(all, request)])
        }
        server.on("getGroupsInCommon") { request in
            let ids: [Int64] = request.int("offset_chat_id") == 0 ? (request.int("user_id") == 2001 ? [3001, 3002] : [3001]) : []
            return TDObject("chats", ["total_count": request.int("user_id") == 2001 ? 2 : 1, "chat_ids": ids])
        }
        server.on("getChatSimilarChats") { _ in TDObject("chats", ["total_count": 12, "chat_ids": [4101, 4102, 4103]]) }
        server.on("getBotSimilarBots") { _ in TDObject("users", ["total_count": 2, "user_ids": [7001, 7002]]) }
        server.on("getChatMessageCount") { [unowned self] request in
            TDObject("count", ["count": found(request.int("chat_id") ?? 0, request.object("filter")?.type ?? "", "").count])
        }
        server.on("searchChatMessages") { [unowned self] request in
            guard let filter = request.object("filter")?.type, filter != "searchMessagesFilterEmpty" else { return failed(request) }
            let all = found(request.int("chat_id") ?? 0, filter, request.string("query") ?? "")
            let from = request.int("from_message_id") ?? 0, limit = Int(request.int("limit") ?? 100)
            let list = Array(all.filter { from == 0 || ($0["id"] as? Int64 ?? 0) < from }.prefix(limit))
            let last = list.last?["id"] as? Int64 ?? 0
            let more = all.last?["id"] as? Int64 != last && !list.isEmpty
            return TDObject("foundChatMessages", ["total_count": all.count, "messages": list, "next_from_message_id": more ? last : 0])
        }
        server.on("getChatPostedToChatPageStories") { request in
            TDObject("stories", ["total_count": 0, "stories": DemoStories.posted(request.int("chat_id") ?? 0).map(\.fields), "pinned_story_ids": [Any]()])
        }
        server.on("getUserProfilePhotos") { request in
            let all = ["round", "video", "gif"].enumerated().map { i, kind in Self.photo(Int64(31_000 + i), kind, t - i * 40 * 86_400) }
            return TDObject("chatPhotos", ["total_count": [2001, 2004].contains(request.int("user_id")) ? 3 : 0, "photos": [2001, 2004].contains(request.int("user_id")) ? page(all, request) : []])
        }
        server.on("getReceivedGifts") { _ in
            let gifts: [[String: Any]] = (0..<7).map { i in
                ["@type": "receivedGift", "received_gift_id": "\(i)", "sender_id": Account.sender([2002, 2003, 2006][i % 3]), "date": t - i * 90_000, "is_saved": true,
                 "gift": ["@type": "sentGiftRegular", "gift": ["@type": "gift", "id": i + 1, "star_count": [15, 25, 50, 100][i % 4]] as [String: Any]] as [String: Any]]
            }
            return TDObject("receivedGifts", ["total_count": gifts.count, "gifts": gifts, "next_offset": ""])
        }
        server.on("setMessageSenderBlockList") { [unowned self] request in
            let id = request.object("sender_id")?.int("user_id") ?? request.object("sender_id")?.int("chat_id") ?? 0
            if request.object("block_list") == nil { blocked.remove(id) } else { blocked.insert(id) }
            return TDObject("ok")
        }
        server.on("setUserNote") { [unowned self] request in
            let text = request.object("note")?.string("text") ?? ""
            notes[request.int("user_id") ?? 0] = text.isEmpty ? nil : text
            return TDObject("ok")
        }
    }

    private func name(_ id: Int64) -> String {
        if let user = account.store.users[id] { return user.name }
        let raw = Self.member(id)
        return "\(raw["first_name"] ?? "") \(raw["last_name"] ?? "")"
    }

    static func member(_ id: Int64) -> [String: Any] {
        let first = ["Oleg", "Vera", "Maxim", "Daria", "Kirill", "Nina", "Timur", "Alisa", "Roman", "Sofia"], last = ["Demo", "Sample", "Tester", "Builder", "Reader", "Writer"]
        let n = Int(id - 7001)
        return ["@type": "user", "id": id, "first_name": first[n % 10], "last_name": last[(n / 10) % 6] + " \(n + 1)", "status": ["@type": "userStatusRecently"], "type": ["@type": "userTypeRegular"]]
    }

    static func file(_ id: Int64, _ kind: String) -> [String: Any] {
        ["@type": "file", "id": id, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo:" + kind] as [String: Any]]
    }
    /// A photo for `--profile-photo`: an evening, as a file.
    public static func drawnPhoto() -> String? {
        let side = 640.0, path = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-demo-photo.png").path
        guard let canvas = Canvas(width: Int(side), height: Int(side)) else { return nil }
        canvas.addStop(0, RGBA(hex: 0xF7C873).canvas); canvas.addStop(0.55, RGBA(hex: 0xE2725B).canvas); canvas.addStop(1, RGBA(hex: 0x2E3A66).canvas)
        let all = PathBuilder()
        all.rect(0, 0, side, side)
        canvas.pushClip(all, false)
        canvas.fillLinearGradient(0, 0, 0, side)
        canvas.popClip()
        for (x, y, r, color) in [(420.0, 210.0, 90.0, 0xFFF3D0), (120, 560, 190, 0x24304F), (380, 610, 230, 0x1B2440), (600, 540, 150, 0x24304F)] {
            canvas.fillPath(SettingsImages.rounded(x - r, y - r, r * 2, r * 2, r), false, RGBA(hex: UInt32(color)).canvas)
        }
        guard (try? Data(canvas.png()).write(to: URL(fileURLWithPath: path))) != nil else { return nil }
        return path
    }

    /// `--profile-photo-moving`: with a clip over it (ALKUGRAM_DEMO_MEDIA).
    public static var moves = false
    static func photo(_ id: Int64, _ kind: String, _ date: Int) -> [String: Any] {
        ["@type": "chatPhoto", "id": String(id), "added_date": date, "sizes": [["@type": "photoSize", "type": "c", "width": 640, "height": 640, "photo": file(id, kind)] as [String: Any]]]
    }

    /// A chat's messages of a filter, newest first: the loaded history's and, in Linux Porting, a long invented tail.
    private func found(_ chatId: Int64, _ filter: String, _ query: String) -> [[String: Any]] {
        guard let tab = ProfileModel.tabs.first(where: { $0.filter == filter })?.id else { return [] }
        var list: [[String: Any]] = account.history.messages(chatId).reversed().compactMap { message in
            guard !message.isService, let content = message.content else { return nil }
            let hasLink = message.text.contains("http://") || message.text.contains("https://") || content.object("link_preview") != nil
            guard ProfileModel.tab(forContent: message.contentType, hasLink: hasLink) == tab else { return nil }
            return ["@type": "message", "id": message.id, "chat_id": chatId, "date": message.date, "is_outgoing": message.isOutgoing,
                    "sender_id": Account.sender(message.senderUserId ?? message.senderChatId ?? 0), "content": content.fields]
        }
        if chatId == 3001, tab == "media" || tab == "files" {
            let t = Int(Date().timeIntervalSince1970) - 3 * 86_400
            for i in 0..<230 {
                let id = Int64(90 - i) - 200_000
                var content: [String: Any] = ["@type": "messagePhoto", "caption": ["@type": "formattedText", "text": "Build \(230 - i)", "entities": [Any]()] as [String: Any],
                                              "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "type": "m", "width": 320, "height": 320,
                                                                                     "photo": Self.file(Int64(32_000 + i), ["round", "video", "gif"][i % 3])] as [String: Any]]] as [String: Any]]
                if tab == "files" {
                    content = ["@type": "messageDocument", "caption": ["@type": "formattedText", "text": "", "entities": [Any]()] as [String: Any],
                               "document": ["@type": "document", "file_name": "build-\(230 - i).\(["log", "zip", "deb", "txt"][i % 4])", "mime_type": "text/plain",
                                            "document": ["@type": "file", "id": 33_000 + i, "size": 4_000 * (i + 1)] as [String: Any]] as [String: Any]]
                }
                list.append(["@type": "message", "id": id, "chat_id": chatId, "date": t - i * 40_000, "is_outgoing": i % 5 == 0, "sender_id": Account.sender(2002), "content": content])
            }
        }
        guard !query.isEmpty else { return list }
        return list.filter { TDObject($0).json().localizedCaseInsensitiveContains(query) }
    }
}

extension Demo {
    /// The songs on a profile; their files are nowhere (DemoSound plays a tone).
    static func profileSongs(_ user: Int64) -> [[String: Any]] {
        [("Morning Build", "The Compilers", 24), ("Green Tests", "The Compilers", 21), ("Merge at Midnight", "Null Pointers", 33), ("Slow Linker", "Null Pointers", 27)].enumerated().map { index, song in
            ["@type": "audio", "title": song.0, "performer": song.1, "duration": song.2, "file_name": "", "mime_type": "audio/mpeg",
             "audio": ["@type": "file", "id": 62_000 + Int(user % 1000) * 10 + index, "size": 4_000_000, "local": ["@type": "localFile", "path": ""] as [String: Any]] as [String: Any]]
        }
    }
}
