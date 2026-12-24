import Foundation
import TDClient

/// One TDLib `story`, as the viewer shows it.
public struct StoryItem {
    public enum Media {
        case photo(file: TDObject?, width: Double, height: Double)
        case video(file: TDObject?, width: Double, height: Double, duration: Double, silent: Bool)
        /// A live story or one this TDLib does not know.
        case other
    }

    public enum Privacy: String { case everyone, contacts, closeFriends, selectedContacts }

    public var chatId: Int64
    public var id: Int
    public var date: Int
    public var edited: Bool
    public var canReply: Bool
    public var canForward: Bool
    public var media: Media
    /// The blurred preview TDLib sends with the content (base64 JPEG).
    public var mini: String?
    public var caption: String
    public var entities: [TDObject]
    public var privacy: Privacy
    public var views: Int
    public var reactions: Int
    public var forwards: Int
    /// The emoji you reacted with.
    public var chosen: String?
    public var music: Music?

    /// The audio a story names over its caption.
    public struct Music: Equatable {
        public var title: String, performer: String
        public var duration: Int
        public var file: Int64

        init?(_ audio: TDObject?) {
            guard let audio, let id = audio.object("audio")?.int("id") else { return nil }
            let name = audio.string("title") ?? ""
            title = name.isEmpty ? audio.string("file_name").flatMap { $0.isEmpty ? nil : $0 } ?? "Audio" : name
            performer = audio.string("performer") ?? ""
            duration = Int(audio.int("duration") ?? 0)
            file = id
        }

        /// `inputAudio` of the same file.
        public var td: [String: Any] {
            ["@type": "inputAudio", "audio": ["@type": "inputFileId", "id": file] as [String: Any], "duration": duration, "title": title, "performer": performer]
        }
    }
    public var areas: [StoryArea]
    /// Who the story was first posted by, when it is a repost.
    public var repostName: String?
    public var repostChatId: Int64?

    /// What you may do with it, as TDLib says.
    public var canDelete = false, canEdit = false, canSetPrivacy = false, canPost = false, canSeeViewers = false
    /// It stays on the chat's page after it expires.
    public var onPage = false
    /// It is still being sent.
    public var isPosting = false
    /// Its list of viewers is no longer kept for accounts without Premium.
    public var viewersExpired = false
    public var audience: StoryAudience?
    public var albums: [Int] = []

    public init?(_ story: TDObject) {
        guard story.type == "story", let chatId = story.int("poster_chat_id"), let id = story.int("id") else { return nil }
        self.chatId = chatId
        self.id = Int(id)
        date = Int(story.int("date") ?? 0)
        edited = story.bool("is_edited")
        canReply = story.bool("can_be_replied")
        canForward = story.bool("can_be_forwarded")
        let content = story.object("content")
        switch content?.type {
        case "storyContentPhoto":
            let photo = content?.object("photo")
            // The story window is at most some 700 points high: the largest size up to 1280 × 2560 is enough.
            let sizes = (photo?.objects("sizes") ?? []).sorted { ($0.int("width") ?? 0) < ($1.int("width") ?? 0) }
            let size = sizes.last { ($0.int("width") ?? 0) <= 1280 } ?? sizes.first
            media = .photo(file: size?.object("photo"), width: Double(size?.int("width") ?? 0), height: Double(size?.int("height") ?? 0))
            mini = photo?.object("minithumbnail")?.string("data")
        case "storyContentVideo":
            let video = content?.object("video")
            media = .video(file: video?.object("video"), width: Double(video?.int("width") ?? 0), height: Double(video?.int("height") ?? 0),
                           duration: video?.double("duration") ?? 0, silent: video?.bool("is_animation") ?? false)
            mini = video?.object("minithumbnail")?.string("data")
        default:
            media = .other
        }
        let text = story.object("caption")
        caption = text?.string("text") ?? ""
        entities = text?.objects("entities") ?? []
        switch story.object("privacy_settings")?.type {
        case "storyPrivacySettingsContacts": privacy = .contacts
        case "storyPrivacySettingsCloseFriends": privacy = .closeFriends
        case "storyPrivacySettingsSelectedUsers": privacy = .selectedContacts
        default: privacy = .everyone
        }
        audience = StoryAudience(story.object("privacy_settings"))
        canDelete = story.bool("can_be_deleted")
        canEdit = story.bool("can_be_edited")
        canSetPrivacy = story.bool("can_set_privacy_settings")
        canPost = story.bool("can_toggle_is_posted_to_chat_page")
        canSeeViewers = story.bool("can_get_interactions")
        onPage = story.bool("is_posted_to_chat_page")
        isPosting = story.bool("is_being_posted")
        viewersExpired = story.bool("has_expired_viewers")
        albums = story.ints("album_ids").map { Int($0) }
        let info = story.object("interaction_info")
        views = Int(info?.int("view_count") ?? 0)
        reactions = Int(info?.int("reaction_count") ?? 0)
        forwards = Int(info?.int("forward_count") ?? 0)
        chosen = StoryArea.reaction(story.object("chosen_reaction_type"))
        areas = story.objects("areas").compactMap(StoryArea.init)
        music = Music(story.object("music"))
        let origin = story.object("repost_info")?.object("origin")
        repostName = origin?.string("poster_name")
        repostChatId = origin?.int("poster_chat_id") ?? origin?.object("story")?.int("poster_chat_id")
    }

    /// How long it stays up: a photo 7 seconds (StoryLayoutView), a video its length.
    public var duration: Double {
        if case let .video(_, _, _, duration, _) = media, duration > 0 { return duration }
        return 7
    }

    public var file: TDObject? {
        switch media {
        case let .photo(file, _, _): return file
        case let .video(file, _, _, _, _): return file
        case .other: return nil
        }
    }
}

/// A clickable `storyArea`; positions are percentages of the story, `x` and `y` of the area's centre.
public struct StoryArea: Equatable {
    public enum Kind: Equatable {
        case location(latitude: Double, longitude: Double, title: String?)
        /// `emoji`: "custom:<id>" for a custom one.
        case reaction(emoji: String, count: Int, dark: Bool, flipped: Bool)
        case link(String)
        case message(chatId: Int64, messageId: Int64)
        case weather(temperature: Double, emoji: String, color: Int)
        case gift(String)
        case other
    }

    public var x, y, width, height, rotation: Double
    public var radius: Double
    public var kind: Kind

    public init?(_ area: TDObject) {
        guard let position = area.object("position"), let type = area.object("type") else { return nil }
        x = position.double("x_percentage") ?? 0
        y = position.double("y_percentage") ?? 0
        width = position.double("width_percentage") ?? 0
        height = position.double("height_percentage") ?? 0
        rotation = position.double("rotation_angle") ?? 0
        radius = position.double("corner_radius_percentage") ?? 0
        switch type.type {
        case "storyAreaTypeLocation", "storyAreaTypeVenue":
            let venue = type.object("venue")
            guard let place = type.object("location") ?? venue?.object("location") else { return nil }
            kind = .location(latitude: place.double("latitude") ?? 0, longitude: place.double("longitude") ?? 0, title: venue?.string("title"))
        case "storyAreaTypeSuggestedReaction":
            kind = .reaction(emoji: Self.reaction(type.object("reaction_type")) ?? "", count: Int(type.int("total_count") ?? 0),
                             dark: type.bool("is_dark"), flipped: type.bool("is_flipped"))
        case "storyAreaTypeLink": kind = .link(type.string("url") ?? "")
        case "storyAreaTypeMessage": kind = .message(chatId: type.int("chat_id") ?? 0, messageId: type.int("message_id") ?? 0)
        case "storyAreaTypeWeather":
            kind = .weather(temperature: type.double("temperature") ?? 0, emoji: type.string("emoji") ?? "", color: Int(type.int("background_color") ?? 0))
        case "storyAreaTypeUpgradedGift": kind = .gift(type.string("gift_name") ?? "")
        default: kind = .other
        }
    }

    static func reaction(_ type: TDObject?) -> String? { type?.string("emoji") ?? type?.int("custom_emoji_id").map { "custom:\($0)" } }

    /// StoryChromeAreaGeometry.rect: the area in a story of this size.
    public func rect(width w: Double, height h: Double) -> (x: Double, y: Double, width: Double, height: Double) {
        let aw = width / 100 * w, ah = height / 100 * h
        return ((x / 100 * w - aw / 2).rounded(.down), (y / 100 * h - ah / 2).rounded(.down), aw.rounded(.down), ah.rounded(.down))
    }
}
