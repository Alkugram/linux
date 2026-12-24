import Foundation
import LoomUICore
import TDClient

/// Invented stories for demo mode, given as TDLib's updates: the active lists (updateChatActiveStories) and every
/// story's content (updateStory), with pictures drawn here ("demo:story:<n>") and the demo's clip for the videos.
public enum DemoStories {
    private struct Story {
        var chat: Int64
        var id: Int
        var ago: Int
        var picture: Int
        var video = false
        var caption = ""
        var privacy = "storyPrivacySettingsEveryone"
        var closeFriends = false
        var views = 0
        var reactions = 0
        var forwards = 0
        var canReply = true
        var edited = false
        var areas: [[String: Any]] = []
        var music = false
    }

    private static func area(_ x: Double, _ y: Double, _ w: Double, _ h: Double, angle: Double = 0, _ type: [String: Any]) -> [String: Any] {
        ["@type": "storyArea", "position": ["@type": "areaPosition", "x_percentage": x, "y_percentage": y, "width_percentage": w,
                                            "height_percentage": h, "rotation_angle": angle, "corner_radius_percentage": 10], "type": type]
    }

    private static var all: [Story] {
        [
            Story(chat: 1000, id: 5, ago: 5 * 3600, picture: 4, caption: "Release day", privacy: "storyPrivacySettingsContacts", views: 24, reactions: 3, canReply: false),
            Story(chat: 2001, id: 11, ago: 9 * 3600, picture: 0, caption: "Morning at the lake"),
            Story(chat: 2001, id: 12, ago: 4 * 3600, picture: 1, caption: longCaption, edited: true, music: true),
            Story(chat: 2001, id: 13, ago: 1800, picture: 2, caption: "Only for close friends", privacy: "storyPrivacySettingsCloseFriends", closeFriends: true),
            Story(chat: 2003, id: 21, ago: 7200, picture: 3, privacy: "storyPrivacySettingsContacts", areas: [
                area(50, 24, 56, 7, ["@type": "storyAreaTypeLocation", "location": ["@type": "location", "latitude": 59.93, "longitude": 30.31]]),
                area(70, 62, 26, 14.6, ["@type": "storyAreaTypeSuggestedReaction", "reaction_type": ["@type": "reactionTypeEmoji", "emoji": "🔥"], "total_count": 12, "is_dark": false, "is_flipped": false]),
                area(30, 78, 36, 7, ["@type": "storyAreaTypeLink", "url": "https://example.org/trip"]),
            ]),
            Story(chat: 2002, id: 31, ago: 10_800, picture: 5, video: true, caption: "The new build in motion"),
            Story(chat: 4001, id: 41, ago: 20 * 3600, picture: 6, caption: "What is new in 0.1", views: 1840, reactions: 96, forwards: 12, canReply: false),
            Story(chat: 4001, id: 42, ago: 3600, picture: 7, caption: "Stories on Linux", views: 512, reactions: 31, forwards: 4, canReply: false),
            Story(chat: 2005, id: 51, ago: 22 * 3600, picture: 1, areas: [
                area(30, 30, 25, 14.0625, ["@type": "storyAreaTypeSuggestedReaction", "reaction_type": ["@type": "reactionTypeCustomEmoji", "custom_emoji_id": "7001002"], "total_count": 3, "is_dark": true, "is_flipped": true]),
                area(70, 30, 27, 5.5, ["@type": "storyAreaTypeWeather", "temperature": -3.2, "emoji": "❄️", "background_color": -1]),
                area(50, 66, 41, 26, ["@type": "storyAreaTypeUpgradedGift", "gift_name": "LoomShuttle-2048"]),
            ]),
            Story(chat: 2005, id: 52, ago: 21 * 3600, picture: 3, privacy: "storyPrivacySettingsSelectedUsers"),
            Story(chat: 2006, id: 61, ago: 6 * 3600, picture: 0, caption: "From the archive"),
        ]
    }

    static let longCaption = "Two hours on the trail, one thermos of tea and not a single cloud until the very end. The path goes along the water, then climbs "
        + "through the pines to the old lookout. If you go, start early: by noon the light is flat and the parking is full. Next time we take the longer way "
        + "round and stay for the sunset."

    /// The newest story each chat's viewer has seen.
    private static let read: [Int64: Int] = [1000: 5, 2001: 11, 4001: 41, 2005: 52]
    private static let order: [Int64] = [2003, 2001, 2002, 4001, 2005]

    public static func updates(now: Date = Date()) -> [TDObject] {
        let t = Int(now.timeIntervalSince1970)
        var updates: [TDObject] = []
        for (chat, stories) in Dictionary(grouping: all, by: \.chat) {
            let archived = chat == 2006
            let place = order.firstIndex(of: chat).map { order.count - $0 } ?? 1
            updates.append(TDObject("updateChatActiveStories", ["active_stories": [
                "@type": "chatActiveStories", "chat_id": chat, "list": ["@type": archived ? "storyListArchive" : "storyListMain"],
                "order": String(place), "can_be_archived": !archived, "max_read_story_id": read[chat] ?? 0,
                "stories": stories.sorted { $0.id < $1.id }.map {
                    ["@type": "storyInfo", "story_id": $0.id, "date": t - $0.ago, "is_for_close_friends": $0.closeFriends, "is_live": false] as [String: Any]
                },
            ]]))
        }
        updates += all.map { TDObject("updateStory", ["story": fields($0, t)]) }
        return updates
    }

    /// The stories kept on a chat's page (getChatPostedToChatPageStories), newest first.
    public static func posted(_ chat: Int64, now: Date = Date()) -> [TDObject] {
        let t = Int(now.timeIntervalSince1970)
        return all.filter { $0.chat == chat && [2001, 4001].contains($0.chat) }.sorted { $0.id > $1.id }.map { TDObject(fields($0, t)) }
    }

    private static func fields(_ story: Story, _ t: Int) -> [String: Any] {
        func file(_ path: String) -> [String: Any] {
            ["@type": "file", "id": 0, "local": ["@type": "localFile", "is_downloading_completed": true, "path": path]]
        }
        let picture: [String: Any] = ["@type": "photo", "sizes": [["@type": "photoSize", "type": "w", "width": 720, "height": 1280, "photo": file("demo:story:\(story.picture)")]]]
        let content: [String: Any]
        if story.video, let clip = ChatHistoryLibrary.demoClip("video.mp4") {
            content = ["@type": "storyContentVideo", "video": ["@type": "storyVideo", "duration": 6.0, "width": 480, "height": 270, "video": file(clip)]]
        } else {
            content = ["@type": "storyContentPhoto", "photo": picture]
        }
        var fields: [String: Any] = [
            "@type": "story", "id": story.id, "poster_chat_id": story.chat, "date": t - story.ago, "is_edited": story.edited,
            "is_posted_to_chat_page": true, "can_be_replied": story.canReply, "can_be_forwarded": true, "can_get_interactions": [1000, 4001].contains(story.chat),
            "can_be_deleted": [1000, 4001].contains(story.chat), "can_be_edited": [1000, 4001].contains(story.chat), "can_set_privacy_settings": story.chat == 1000,
            "can_toggle_is_posted_to_chat_page": [1000, 4001].contains(story.chat), "privacy_settings": ["@type": story.privacy], "content": content, "areas": story.areas,
            "caption": ["@type": "formattedText", "text": story.caption, "entities": []],
        ]
        if story.music { fields["music"] = ["@type": "audio", "duration": 42, "title": "Loom and Thread", "performer": "The Weavers", "file_name": "loom.mp3", "audio": file("/tmp/loom.mp3")] as [String: Any] }
        if story.views > 0 {
            fields["interaction_info"] = ["@type": "storyInteractionInfo", "view_count": story.views, "forward_count": story.forwards,
                                          "reaction_count": story.reactions, "recent_viewer_user_ids": story.chat == 1000 ? [2001, 2003, 2005] : []]
        }
        return fields
    }

    /// A 360 × 640 invented picture ("demo:story:<n>"): a sky, a sun and hills in the picture's own colours.
    public static func picture(_ name: String) -> LoomCGImage? {
        guard name.hasPrefix("demo:story:"), let index = Int(name.dropFirst("demo:story:".count)) else { return nil }
        let palettes: [((Double, Double, Double), (Double, Double, Double), (Double, Double, Double))] = [
            ((250, 190, 140), (120, 150, 210), (40, 60, 90)), ((90, 170, 220), (210, 235, 240), (50, 95, 70)),
            ((60, 40, 110), (230, 110, 130), (25, 20, 50)), ((245, 215, 160), (240, 130, 90), (110, 55, 60)),
            ((30, 50, 80), (100, 160, 180), (15, 30, 45)), ((130, 200, 180), (240, 240, 210), (60, 110, 100)),
            ((160, 130, 220), (250, 210, 220), (70, 50, 110)), ((40, 120, 160), (170, 220, 200), (20, 55, 80)),
        ]
        let (top, low, hill) = palettes[index % palettes.count]
        let w = 360, h = 640
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        let phase = Double(index) * 1.7
        let sunX = 0.3 + 0.4 * abs(sin(phase)), sunY = 0.42
        for y in 0 ..< h {
            for x in 0 ..< w {
                let u = Double(x) / Double(w), v = Double(y) / Double(h)
                let ridge = [0.6 + 0.05 * sin(u * 7 + phase) + 0.02 * sin(u * 19), 0.72 + 0.06 * sin(u * 5 + phase * 2), 0.85 + 0.04 * sin(u * 4 - phase)]
                var c = (top.0 + (low.0 - top.0) * min(1, v / 0.65), top.1 + (low.1 - top.1) * min(1, v / 0.65), top.2 + (low.2 - top.2) * min(1, v / 0.65))
                let d = hypot(u - sunX, (v - sunY) * Double(h) / Double(w))
                if d < 0.11 { c = (255, 246, 220) } else if d < 0.3 { let g = (0.3 - d) * 1.6; c = (c.0 + (255 - c.0) * g, c.1 + (240 - c.1) * g, c.2 + (210 - c.2) * g) }
                for (layer, edge) in ridge.enumerated() where v > edge {
                    let f = 0.45 - 0.225 * Double(layer)
                    c = (hill.0 + (low.0 - hill.0) * f, hill.1 + (low.1 - hill.1) * f, hill.2 + (low.2 - hill.2) * f)
                }
                let i = (y * w + x) * 4
                pixels[i] = UInt8(max(0, min(255, c.2))); pixels[i + 1] = UInt8(max(0, min(255, c.1))); pixels[i + 2] = UInt8(max(0, min(255, c.0)))
            }
        }
        return LoomCGImage.bgra(pixels, width: w, height: h)
    }
}
