import Foundation
import TDClient

/// `updateStoryStealthMode`: until when your story views leave no trace, and when it can be turned on again.
public struct StoryStealth: Equatable {
    public var activeUntil: Int
    public var cooldownUntil: Int

    public init(activeUntil: Int = 0, cooldownUntil: Int = 0) {
        self.activeUntil = activeUntil
        self.cooldownUntil = cooldownUntil
    }

    /// The seconds left; 0 while it is off.
    public func left(_ now: Int = Int(Date().timeIntervalSince1970)) -> Int { max(0, activeUntil - now) }

    /// smartTimeleftText, for less than a day.
    public static func text(_ left: Int) -> String { String(format: "%02d:%02d:%02d", left / 3600, left / 60 % 60, left % 60) }
}

/// A story named by who posted it: `storyFullId`.
public struct StoryRef: Hashable, Codable {
    public var chatId: Int64
    public var id: Int
    public init(chatId: Int64, id: Int) { self.chatId = chatId; self.id = id }
    public var td: [String: Any] { ["@type": "storyFullId", "poster_chat_id": chatId, "story_id": id] }
}

extension StoryItem {
    public var ref: StoryRef { StoryRef(chatId: chatId, id: id) }
    /// The story as a message.
    public var message: [String: Any] { ["@type": "inputMessageStory", "story_poster_chat_id": chatId, "story_id": id] }

    /// A repost of it, with its picture or video at `path` (already downloaded). Its areas stay behind, as on the Mac.
    public func repost(path: String) -> StoryDraft {
        var draft: StoryDraft
        if case let .video(_, _, _, duration, silent) = media {
            draft = StoryDraft(media: .init(video: path, duration: duration, isAnimation: silent), caption: "", period: 24)
        } else {
            draft = StoryDraft(media: .init(photo: path), caption: "", period: 24)
        }
        draft.original = ref
        draft.music = music?.td
        return draft
    }
}
