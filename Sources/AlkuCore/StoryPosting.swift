import Foundation
import TDClient

/// Who may see a story: one of the four audiences and its people (the exceptions, or the chosen ones).
public struct StoryAudience: Equatable {
    public enum Base: String, CaseIterable { case everyone, contacts, friends, selected }
    public var base: Base
    public var people: [Int64]

    public init(_ base: Base, _ people: [Int64] = []) { self.base = base; self.people = people }

    /// A `StoryPrivacySettings`.
    public init?(_ object: TDObject?) {
        switch object?.type {
        case "storyPrivacySettingsEveryone": self.init(.everyone, object?.ints("except_user_ids") ?? [])
        case "storyPrivacySettingsContacts": self.init(.contacts, object?.ints("except_user_ids") ?? [])
        case "storyPrivacySettingsCloseFriends": self.init(.friends)
        case "storyPrivacySettingsSelectedUsers": self.init(.selected, object?.ints("user_ids") ?? [])
        default: return nil
        }
    }

    public var td: [String: Any] {
        switch base {
        case .everyone: return ["@type": "storyPrivacySettingsEveryone", "except_user_ids": people]
        case .contacts: return ["@type": "storyPrivacySettingsContacts", "except_user_ids": people]
        case .friends: return ["@type": "storyPrivacySettingsCloseFriends"]
        case .selected: return ["@type": "storyPrivacySettingsSelectedUsers", "user_ids": people]
        }
    }
}

/// What `canPostStory` answers, by the names stories.privacy.loom uses.
public enum StoryPermission: String {
    case ok, premium, boost, active, weekly, monthly, error

    public init(_ result: TDObject?) {
        switch result?.type {
        case "canPostStoryResultOk": self = .ok
        case "canPostStoryResultPremiumNeeded": self = .premium
        case "canPostStoryResultBoostNeeded": self = .boost
        case "canPostStoryResultActiveStoryLimitExceeded": self = .active
        case "canPostStoryResultWeeklyLimitExceeded": self = .weekly
        case "canPostStoryResultMonthlyLimitExceeded": self = .monthly
        default: self = .error
        }
    }
}

/// A story to post: its file (a video may still be being written) and what was chosen for it.
public struct StoryDraft {
    public final class Media {
        public let path: String
        public let isVideo: Bool, duration: Double, isAnimation: Bool
        /// Answers when the file is written (not on the main thread), and how far it is.
        private let waiting: () -> Bool
        private let share: () -> Double

        public init(photo path: String) {
            self.path = path
            isVideo = false; duration = 0; isAnimation = false
            waiting = { true }; share = { 1 }
        }
        public init(video path: String, duration: Double, isAnimation: Bool, wait: @escaping () -> Bool = { true }, progress: @escaping () -> Double = { 1 }) {
            self.path = path
            isVideo = true
            self.duration = duration
            self.isAnimation = isAnimation
            waiting = wait
            share = progress
        }
        public func wait() -> Bool { waiting() }
        public var progress: Double { share() }
    }

    public var media: Media
    /// A video's cover: the frame at that second of the file.
    public var cover = 0.0
    public var caption: FormattedText
    /// Clickable areas (`inputStoryArea`), and TDLib's ids of the stickers in the picture.
    public var areas: [[String: Any]] = []
    public var stickers: [Int] = []
    /// The original's music (`inputAudio`) in a repost.
    public var music: [String: Any]?
    /// Hours: 6, 12, 24 or 48.
    public var period: Int
    public var chatId: Int64 = 0
    public var audience = StoryAudience(.everyone)
    public var allowsScreenshots = true
    public var toProfile = true
    public var albums: [Int] = []
    /// The story it is a repost of.
    public var original: StoryRef?

    public init(media: Media, caption: String, period: Int) { self.init(media: media, caption: FormattedText(caption), period: period) }

    public init(media: Media, caption: FormattedText, period: Int) {
        self.media = media
        self.caption = caption
        self.period = period
    }

    /// `inputStoryContent`.
    public var content: [String: Any] {
        let file: [String: Any] = ["@type": "inputFileLocal", "path": media.path]
        return media.isVideo
            ? ["@type": "inputStoryContentVideo", "video": file, "added_sticker_file_ids": stickers, "duration": media.duration, "cover_frame_timestamp": cover, "is_animation": media.isAnimation]
            : ["@type": "inputStoryContentPhoto", "photo": file, "added_sticker_file_ids": stickers]
    }

    /// `postStory`.
    public var request: TDObject {
        var fields: [String: Any] = [
            "chat_id": chatId, "content": content, "caption": caption.td, "privacy_settings": audience.td, "album_ids": albums,
            "active_period": period * 3600, "is_posted_to_chat_page": toProfile, "protect_content": !allowsScreenshots,
        ]
        if !areas.isEmpty { fields["areas"] = ["@type": "inputStoryAreas", "areas": areas] as [String: Any] }
        if let music { fields["music"] = music }
        if let original { fields["from_story_full_id"] = original.td }
        return TDObject("postStory", fields)
    }
}

/// Posts stories and keeps the ones on their way: the file being written, the upload, a failure to try again. TDLib gives a
/// story under way a temporary id; `updateStoryPostSucceeded` brings the real one.
public final class StoryPoster {
    public final class Upload {
        public enum State: Equatable { case preparing, uploading, failed(String) }
        public let id = UUID()
        public let chatId: Int64
        /// nil: begun before this start.
        public internal(set) var draft: StoryDraft?
        public internal(set) var state = State.preparing
        public internal(set) var story: Int?
        var files: [Int64: Double] = [:]

        init(chatId: Int64, draft: StoryDraft?) { self.chatId = chatId; self.draft = draft }

        public var isFailed: Bool { if case .failed = state { return true }; return false }
        /// 0 to 1: a video's writing is the first third.
        public var progress: Double {
            let sent = files.values.max() ?? 0
            guard draft?.media.isVideo == true else { return sent }
            return state == .preparing ? (draft?.media.progress ?? 0) / 3 : 1 / 3 + sent * 2 / 3
        }
    }

    private weak var account: Account?
    public private(set) var uploads: [Upload] = []
    public var onChange: (() -> Void)?
    public var onFailed: ((Upload) -> Void)?
    public var onPosted: ((_ chat: Int64, _ story: Int) -> Void)?
    /// Off for shots of a real account: nothing is posted then.
    public var mayPost = true

    public init(account: Account) { self.account = account }

    public var captionLimit: Int { account?.store.options["story_caption_length_max"].flatMap { TDObject(["v": $0]).int("v") }.map { Int($0) } ?? 200 }

    /// A caption as this account may send it: without formatting when the server allows none in stories.
    public func allowed(_ caption: FormattedText) -> FormattedText {
        let allows = account?.store.options["can_use_text_entities_in_story_caption"].map { TDObject(["v": $0]).bool("v") } ?? false
        return allows ? caption : FormattedText(caption.text)
    }

    /// A change to a story already posted (editing, deleting, its audience): whether the server took it.
    @MainActor public func change(_ request: TDObject) async -> Bool {
        await answer(request) != nil
    }

    /// The same, with what the server answered; nil when it refused.
    @MainActor public func answer(_ request: TDObject) async -> TDObject? {
        guard mayPost, let account else { return nil }
        return try? await account.client.request(request)
    }

    public func uploads(of chatId: Int64) -> [Upload] { uploads.filter { $0.chatId == chatId } }

    /// `canPostStory`, a read.
    @MainActor public func check(_ chatId: Int64) async -> StoryPermission {
        guard let account else { return .error }
        return StoryPermission(try? await account.client.request(TDObject("canPostStory", ["chat_id": chatId])))
    }

    @MainActor public func post(_ draft: StoryDraft) {
        guard mayPost else { return }
        let upload = Upload(chatId: draft.chatId, draft: draft)
        uploads.append(upload)
        start(upload)
    }

    @MainActor public func retry(_ upload: Upload) {
        guard mayPost, upload.isFailed, upload.draft != nil, uploads.contains(where: { $0 === upload }) else { return }
        upload.files = [:]
        upload.story = nil
        start(upload)
    }

    /// Forgets a failed story, or stops one on its way.
    @MainActor public func remove(_ upload: Upload) {
        uploads.removeAll { $0 === upload }
        if !upload.isFailed, let story = upload.story, mayPost { account?.client.send(TDObject("deleteStory", ["story_poster_chat_id": upload.chatId, "story_id": story])) }
        onChange?()
    }

    @MainActor private func start(_ upload: Upload) {
        guard let draft = upload.draft else { return }
        upload.state = .preparing
        onChange?()
        Task { @MainActor [weak self] in
            let watch = Task { @MainActor [weak self] in
                while !Task.isCancelled { try? await Task.sleep(nanoseconds: 200_000_000); if !Task.isCancelled { self?.onChange?() } }
            }
            let written = await withCheckedContinuation { done in DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: draft.media.wait()) } }
            watch.cancel()
            guard let self, let account = self.account, self.uploads.contains(where: { $0 === upload }) else { return }
            guard written else { self.fail(upload, ""); return }
            upload.state = .uploading
            self.onChange?()
            do {
                let story = try await account.client.request(draft.request)
                // The update may have come first.
                guard upload.state == .uploading, let id = story.int("id") else { return }
                upload.story = Int(id)
                self.watch(upload, story)
                account.stories.insert(story)
                if !self.uploads.contains(where: { $0 === upload }) {
                    // Given up while it was being asked for.
                    account.client.send(TDObject("deleteStory", ["story_poster_chat_id": upload.chatId, "story_id": Int(id)]))
                }
                self.onChange?()
            } catch {
                self.fail(upload, (error as? TDError)?.message ?? "")
            }
        }
    }

    private func fail(_ upload: Upload, _ message: String) {
        upload.state = .failed(message)
        onChange?()
        onFailed?(upload)
    }

    private func watch(_ upload: Upload, _ story: TDObject) {
        let content = story.object("content")
        let files = (content?.object("photo")?.objects("sizes") ?? []).compactMap { $0.object("photo") } + [content?.object("video")?.object("video")].compactMap { $0 }
        for file in files { if let id = file.int("id"), id != 0, upload.files[id] == nil { upload.files[id] = 0 } }
    }

    /// Takes TDLib's updates about stories on their way.
    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateStory":
            guard let story = update.object("story"), story.bool("is_being_posted"), let chat = story.int("poster_chat_id"), let id = story.int("id").map({ Int($0) }) else { return }
            if let upload = uploads.first(where: { $0.chatId == chat && $0.story == id }) { watch(upload, story); return }
            // One of ours whose answer is still to come, else one begun before this start.
            guard !uploads.contains(where: { $0.chatId == chat && $0.story == nil && $0.state == .uploading }) else { return }
            let upload = Upload(chatId: chat, draft: nil)
            upload.state = .uploading
            upload.story = id
            watch(upload, story)
            uploads.append(upload)
            onChange?()
        case "updateStoryPostSucceeded":
            guard let story = update.object("story"), let chat = story.int("poster_chat_id"), let id = story.int("id") else { return }
            let old = Int(update.int("old_story_id") ?? 0)
            uploads.removeAll { $0.chatId == chat && $0.story == old }
            onChange?()
            onPosted?(chat, Int(id))
        case "updateStoryPostFailed":
            guard let story = update.object("story"), let chat = story.int("poster_chat_id"), let id = story.int("id").map({ Int($0) }),
                  let upload = uploads.first(where: { $0.chatId == chat && $0.story == id }) else { return }
            let kind = StoryPermission(update.object("error_type"))
            fail(upload, kind == .error ? update.object("error")?.string("message") ?? "" : kind.rawValue)
        case "updateFile":
            guard let file = update.object("file"), let id = file.int("id"), let remote = file.object("remote") else { return }
            for upload in uploads where upload.files[id] != nil {
                let total = Double(max(file.int("size") ?? 0, file.int("expected_size") ?? 0, 1))
                upload.files[id] = remote.bool("is_uploading_completed") ? 1 : min(1, Double(remote.int("uploaded_size") ?? 0) / total)
                onChange?()
            }
        default: break
        }
    }
}

extension StoryItem {
    /// Its caption with the formatting a person gave it.
    public var formattedCaption: FormattedText { FormattedText(caption, entities: entities).formatted }

    public func edited(caption: FormattedText) -> TDObject {
        TDObject("editStory", ["story_poster_chat_id": chatId, "story_id": id, "caption": caption.td])
    }
}
