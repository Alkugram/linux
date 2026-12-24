import Foundation

/// The profile's pure pieces, as Telegram for macOS lays them out (PeerInfoUI): the header's action buttons
/// (PeerInfoLoomActionsLayout.profileRow and actionItems' overflow into More), the shared-media tabs and their
/// TDLib filters, the grid's columns, and AlkuGram's "ID · registration" row (AlkuGramRegistrationEstimate).
public enum ProfileModel {
    // MARK: - Header

    /// PeerInfoLoomActionsLayout: a 54-point glass circle, 6 points, an 18-point caption.
    public static let circle: Double = 54
    public static let actionsHeight: Double = 54 + 6 + 18

    /// PeerInfoLoomActionsLayout.profileRow: the column width and the gap between columns for `count` buttons in a
    /// band `bandWidth` wide (the band is the profile's width, at most 706).
    public static func actionRow(bandWidth: Double, count: Int) -> (column: Double, gap: Double, width: Double) {
        let gaps = Double(max(0, count - 1))
        let preferred: Double = count <= 3 ? 42 : count == 4 ? 30 : 21
        let available = (bandWidth - 32 - Double(count) * circle) / max(1, gaps)
        let pitch = circle + min(preferred, max(0, available))
        let column = min(74, pitch)
        let gap = pitch - column
        let width = count > 0 ? column * Double(count) + gaps * gap : 0
        return (column, gap, width)
    }

    /// PeerInfoProfileHeader's rowItemsCount: how many buttons fit in the band (at most 5).
    public static func buttonsThatFit(bandWidth: Double) -> Int {
        min(5, max(1, Int((min(bandWidth, 706) - 32) / circle)))
    }

    /// A header button: its id (what the host does), the string key of its title and the Mac's glyph.
    public struct Action: Equatable {
        public var id: String
        public var key: String
        public var fallback: String
        public var icon: String
        public var destructive: Bool

        public init(_ id: String, _ key: String, _ fallback: String, icon: String, destructive: Bool = false) {
            self.id = id
            self.key = key
            self.fallback = fallback
            self.icon = icon
            self.destructive = destructive
        }
    }

    /// What the profile is of, for its buttons and rows.
    public enum Kind: String { case user, bot, saved, group, channel }

    public struct Peer {
        public var kind: Kind
        public var isSelf = false
        /// Opened from the chat itself (the header's title): the Mac leaves Message out then.
        public var fromChat = false
        public var muted = false
        public var canCall = false
        public var canVideo = false
        public var isMember = true
        public var isAdmin = false
        public var canVideoChat = false
        public var isContact = false
        public var isBlocked = false
        public var isPublic = false
        public var isSupergroup = false
        public var isCreator = false
        public var canEdit = false
        public var canAddMembers = false
        public var canSeeStats = false
        public var canGift = false
        public var hasDiscussion = false
        /// The page of a secret chat, not of the person's cloud chat.
        public var isSecretChat = false

        public init(kind: Kind) { self.kind = kind }
    }

    /// actionItems (PeerInfoProfileHeader.swift): the round buttons in the Mac's order, at most `fit` with More, and what
    /// is in More.
    public static func actions(_ peer: Peer, fit: Int) -> (shown: [Action], more: [Action]) {
        guard !peer.isSelf else { return ([], []) }
        var items: [Action] = []
        func add(_ on: Bool, _ id: String, _ key: String, _ english: String, _ icon: String, destructive: Bool = false) {
            if on { items.append(Action(id, key, english, icon: icon, destructive: destructive)) }
        }
        func add(_ id: String, _ key: String, _ english: String, _ icon: String) { add(true, id, key, english, icon) }
        func mute() {
            add(peer.muted, "unmute", "PeerInfo.Action.Unmute", "Unmute", "menu_unmuted")
            add(!peer.muted, "mute", "PeerInfo.Action.Mute", "Mute", "menu_mute")
        }
        let person = peer.kind == .user || peer.kind == .bot || peer.kind == .saved
        switch peer.kind {
        case .user, .bot, .saved:
            add(!peer.fromChat, "message", "PeerInfo.Action.Message", "Message", "menu_show_message")
            add(peer.kind == .user && peer.canCall, "call", "PeerInfo.Action.Call", "Call", "menu_call")
            add(peer.kind == .user && peer.canVideo, "video", "PeerInfo.Action.VideoCall", "Video", "menu_video_call")
            mute()
            if peer.kind == .user {
                add(!peer.isContact, "report", "PeerInfo.Action.Report", "Report", "menu_report")
                add(!peer.isSecretChat, "secretChat", "PeerInfo.Action.SecretChat", "Secret", "menu_lock")
                add(peer.canGift, "gift", "PeerInfo.Action.SendGift", "Send a Gift", "menu_gift")
                add(peer.isContact, peer.isBlocked ? "unblock" : "block", peer.isBlocked ? "PeerInfo.UnblockUser" : "PeerInfo.BlockUser", peer.isBlocked ? "Unblock" : "Block User", "menu_restrict")
            } else if peer.kind == .bot {
                add(peer.isBlocked ? "unblock" : "block", peer.isBlocked ? "PeerInfo.RestartBot" : "PeerInfo.StopBot", peer.isBlocked ? "Restart Bot" : "Block Bot", "menu_restrict")
                add(peer.isPublic, "share", "PeerInfo.Bot.Share", "Share", "menu_share")
                add("report", "PeerInfo.Action.Report", "Report", "menu_report")
            }
        case .group:
            add(peer.canAddMembers, "addMembers", "PeerInfo.Action.AddMembers", "Add", "menu_plus")
            mute()
            add(peer.isSupergroup, "boosts", "PeerInfo.Action.BoostGroup", "Boost Group", "menu_boost_plus")
            add(peer.isSupergroup && peer.canEdit, "archivedStories", "PeerInfo.Action.AcrhivedStories", "Archived Stories", "menu_archive")
            add(peer.canVideoChat, "videoChat", "PeerInfo.Action.VoiceChat", "Video Chat", "menu_video_chat")
            add(peer.canSeeStats, "stats", "PeerInfo.Action.Statistics", "Statistics", "menu_statistics")
            add(!peer.isCreator, "report", "PeerInfo.Action.Report", "Report", "menu_report")
            add(peer.isMember && !peer.isCreator, "leave", "PeerInfo.Action.Leave", "Leave", "menu_leave", destructive: true)
            add(peer.isCreator, "deleteGroup", "PeerInfo.Action.DeleteGroup", "Delete Group", "menu_delete", destructive: true)
        case .channel:
            add(!peer.isMember, "join", "PeerInfo.Action.JoinChannel", "Join", "menu_channel")
            add(peer.isMember, "open", "PeerInfo.Action.OpenChannel", "Open", "menu_channel")
            mute()
            add(peer.canGift, "gift", "PeerInfo.Action.SendGift", "Send a Gift", "menu_gift")
            add(peer.hasDiscussion, "discussion", "PeerInfo.Action.Discussion", "Discuss", "menu_show_message")
            add(peer.canSeeStats, "stats", "PeerInfo.Action.Statistics", "Statistics", "menu_statistics")
            add(peer.canVideoChat, "videoChat", "PeerInfo.Action.LiveStream", "Live Stream", "menu_video_chat")
            add("boosts", "PeerInfo.Action.BoostChannel", "Boost Channel", "menu_boost_plus")
            add(peer.canEdit, "archivedStories", "PeerInfo.Action.AcrhivedStories", "Archived Stories", "menu_archive")
            add(peer.isPublic, "share", "PeerInfo.Action.Share", "Share", "menu_share")
            add(!peer.isCreator, "report", "PeerInfo.Action.Report", "Report", "menu_report")
            add(peer.isMember && !peer.isCreator, "leave", "PeerInfo.Action.Leave", "Leave", "menu_leave", destructive: true)
        }
        add(peer.fromChat || !person, "search", "Context.Menu.Search", "Search", "menu_search")

        var order = person ? ["message", "call", "video", "mute", "unmute", "search"] : ["videoChat", "mute", "unmute", "search"]
        if peer.kind == .bot, !peer.isBlocked { order.append("block") }
        if peer.kind == .channel { order.insert("discussion", at: 3) }
        if !person, !peer.isAdmin { order.append("leave") }
        var first: [Action] = []
        for id in order {
            if let index = items.firstIndex(where: { $0.id == id }) { first.append(items.remove(at: index)) }
        }
        let count = min(first.count, items.isEmpty && first.count <= fit ? fit : max(0, fit - 1))
        let more = Array(first.dropFirst(count)) + items
        return (Array(first.prefix(count)) + (more.isEmpty ? [] : [Action("more", "PeerInfo.Action.More", "More", icon: "menu_more")]), more)
    }

    // MARK: - Shared media

    /// A shared-media tab: TDLib's search filter for it, and its title (peerinfo.media.loom tabTitle).
    public struct Tab: Equatable {
        public var id: String
        public var key: String
        public var fallback: String
        public var filter: String

        public init(_ id: String, _ key: String, _ fallback: String, _ filter: String) {
            self.id = id
            self.key = key
            self.fallback = fallback
            self.filter = filter
        }
    }

    /// The tabs in the Mac's order: Members (groups), Media, Files, Links, Music, Voice, GIFs.
    public static let tabs: [Tab] = [
        Tab("media", "PeerMedia.Media", "Media", "searchMessagesFilterPhotoAndVideo"),
        Tab("files", "PeerMedia.Files", "Files", "searchMessagesFilterDocument"),
        Tab("links", "PeerMedia.Links", "Links", "searchMessagesFilterUrl"),
        Tab("music", "PeerMedia.Music", "Music", "searchMessagesFilterAudio"),
        Tab("voice", "PeerMedia.Voice", "Voice", "searchMessagesFilterVoiceAndVideoNote"),
        Tab("gifs", "PeerMedia.Gifs", "GIFs", "searchMessagesFilterAnimation"),
    ]
    /// The stories kept on the page: the first tab.
    public static let storiesTab = Tab("stories", "PeerMedia.Stories", "Posts", "")
    public static let membersTab = Tab("members", "PeerMedia.Members", "Members", "")
    public static let commonTab = Tab("common", "PeerMedia.CommonGroups", "Groups", "")
    public static let similarTab = Tab("similar", "PeerMedia.SimilarChannels", "Similar Channels", "")
    public static let similarBotsTab = Tab("similarBots", "PeerMedia.SimilarBots", "Similar Bots", "")
    public static let giftsTab = Tab("gifts", "PeerMedia.Gifts", "Gifts", "")

    /// Which tab a message belongs to, going by its content (for chats without the server: demo mode).
    public static func tab(forContent type: String, hasLink: Bool) -> String? {
        switch type {
        case "messagePhoto", "messageVideo": return "media"
        case "messageDocument": return "files"
        case "messageAudio": return "music"
        case "messageVoiceNote", "messageVideoNote": return "voice"
        case "messageAnimation": return "gifs"
        default: return hasLink ? "links" : nil
        }
    }

    /// peermedia.photos.loom: square tiles about 92 points wide (four across a 380-point column), a point apart.
    public static func grid(width: Double, spacing: Double = 1) -> (columns: Int, tile: Double) {
        let columns = max(3, Int((width + spacing) / (92 + spacing)))
        let tile = ((width - Double(columns - 1) * spacing) / Double(columns)).rounded(.down)
        return (columns, tile)
    }

    /// "0:42", "1:02:05" for a duration in seconds.
    public static func duration(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// "1.4 MB" as the Mac's file rows write sizes.
    public static func size(_ bytes: Int) -> String {
        var value = Double(max(0, bytes))
        var unit = 0
        while value >= 1024 && unit < 4 { value /= 1024; unit += 1 }
        let units = ["B", "KB", "MB", "GB", "TB"]
        return (value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.1f", value)) + " " + units[unit]
    }

    // MARK: - AlkuGram's ID row
}

/// AlkuGramRegistrationEstimate (AlkuGram for macOS, from the iOS app): a rough registration month for a user ID by
/// linear interpolation between ID → date pairs of accounts whose creation date is known. The bundled anchors only
/// (the Mac's collected community anchors come from an AlkuGram server the Linux client does not ask).
public enum RegistrationEstimate {
    /// (user ID, days since 1970-01-01), ascending in both.
    static let anchors: [(Int64, Int)] = [
        (0, 15931), (2768409, 16010), (7679610, 16070), (11538514, 16102),
        (15835244, 16121), (23646077, 16127), (38015510, 16130), (44634663, 16196),
        (46145305, 16205), (54845238, 16333), (63263518, 16370), (101260938, 16500),
        (101323197, 16507), (103204956, 16586), (110306839, 16600), (117335818, 16647),
        (124872445, 16664), (127929227, 16697), (133909606, 16715), (143445125, 16770),
        (152663903, 16792), (171295414, 16869), (181783990, 16901), (222021233, 16960),
        (225034354, 16970), (278941742, 17054), (285253072, 17092), (294851037, 17124),
        (297621225, 17151), (328594461, 17194), (337808429, 17218), (341546272, 17219),
        (352940995, 17221), (369669043, 17256), (400169472, 17378), (805158066, 18092),
        (1974255900, 18912), (5027173742, 18969), (5045293264, 19005), (5058656440, 19049),
        (5115611150, 19050), (5146957707, 19051), (5176979299, 19064), (5265465317, 19079),
        (5308260177, 19107), (5382328014, 19163), (5434011049, 19172), (5471161531, 19195),
        (5531055155, 19216), (5579299366, 19264), (5601951167, 19267), (5694304508, 19274),
        (5760910699, 19336), (5830579892, 19382), (5924114443, 19408), (6138563483, 19477),
        (6326011828, 19545), (6480882841, 19664), (6540611294, 19722), (6709035645, 19744),
        (6854829938, 19754), (6912423865, 19764), (7002435197, 19819), (7089384263, 19886),
        (7233152998, 19904), (7248991615, 19922), (7282395752, 19949), (7368140649, 19976),
        (7454492493, 19998), (7701002272, 20097), (7827228080, 20121), (7864120329, 20252),
        (8045693322, 20280), (8200159552, 20343), (8223980896, 20344), (8336577383, 20388),
        (8429898446, 20420), (8487527062, 20434), (8555016753, 20464), (8581974293, 20470),
        (8625334644, 20579), (8688956126, 20593), (8947299430, 20660), (8976922282, 20701),
    ]
    static let monthsRu = ["янв", "фев", "мар", "апр", "мая", "июн", "июл", "авг", "сен", "окт", "ноя", "дек"]
    static let monthsEn = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func estimatedDay(userId: Int64) -> (day: Int, isBeyondData: Bool)? {
        guard userId > 0, let first = anchors.first, let last = anchors.last else { return nil }
        if userId >= last.0 { return (last.1, userId > last.0) }
        if userId <= first.0 { return (first.1, false) }
        var low = 0
        var high = anchors.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if anchors[mid].0 <= userId { low = mid } else { high = mid }
        }
        let a = anchors[low], b = anchors[high]
        let fraction = Double(userId - a.0) / Double(b.0 - a.0)
        return (a.1 + Int((Double(b.1 - a.1) * fraction).rounded()), false)
    }

    /// "≈ янв 2020" (or "≥ сен 2026" beyond the newest known account).
    public static func monthString(userId: Int64, russian: Bool) -> String? {
        guard let (day, beyond) = estimatedDay(userId: userId) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let parts = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: TimeInterval(day) * 86400))
        guard let year = parts.year, let month = parts.month, (1...12).contains(month) else { return nil }
        return "\(beyond ? "≥" : "≈") \((russian ? monthsRu : monthsEn)[month - 1]) \(year)"
    }
}
