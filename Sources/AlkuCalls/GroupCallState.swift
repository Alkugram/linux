import Foundation
import TDClient

/// TDLib's `groupCall` of a video chat.
public struct GroupCallInfo: Equatable {
    public var id: Int64
    public var title = ""
    /// When it is planned to start; nil once it runs.
    public var scheduled: Date?
    /// The user asked to be told of the start.
    public var remind = false
    public var isActive = true
    public var isStream = false
    public var isJoined = false
    /// The user made the conference call; the link others join it with.
    public var isOwned = false, link = ""
    public var uniqueId: Int64 = 0
    public var needsRejoin = false
    public var canManage = false
    public var participantCount = 0
    public var hasHiddenListeners = false
    public var loadedAll = false
    public var canEnableVideo = false
    public var mutesNew = false, canChangeMutesNew = false
    public var canSendMessages = false, messagesAllowed = false, canChangeMessages = false
    public var recordDuration = 0
    public var recordsVideo = false
    /// Seconds it lasted, once ended.
    public var duration = 0

    public init(id: Int64) { self.id = id }

    public init(_ call: TDObject) {
        id = call.int("id") ?? 0
        title = call.string("title") ?? ""
        let start = call.int("scheduled_start_date") ?? 0
        scheduled = start > 0 ? Date(timeIntervalSince1970: Double(start)) : nil
        remind = call.bool("enabled_start_notification")
        isActive = call.bool("is_active")
        isStream = call.bool("is_rtmp_stream")
        isJoined = call.bool("is_joined")
        isOwned = call.bool("is_owned")
        uniqueId = call.int("unique_id") ?? 0
        link = call.string("invite_link") ?? ""
        needsRejoin = call.bool("need_rejoin")
        canManage = call.bool("can_be_managed")
        participantCount = Int(call.int("participant_count") ?? 0)
        hasHiddenListeners = call.bool("has_hidden_listeners")
        loadedAll = call.bool("loaded_all_participants")
        canEnableVideo = call.bool("can_enable_video")
        mutesNew = call.bool("mute_new_participants")
        canChangeMutesNew = call.bool("can_toggle_mute_new_participants")
        canSendMessages = call.bool("can_send_messages")
        messagesAllowed = call.bool("are_messages_allowed")
        canChangeMessages = call.bool("can_toggle_are_messages_allowed")
        recordDuration = Int(call.int("record_duration") ?? 0)
        recordsVideo = call.bool("is_video_recorded")
        duration = Int(call.int("duration") ?? 0)
    }
}

/// Someone in a group call.
public struct GroupParticipant: Equatable {
    public struct Video: Equatable {
        public var endpoint: String
        public var sources: [GroupVideoRequest.Sources]
        public var isPaused: Bool
        public init(endpoint: String, sources: [GroupVideoRequest.Sources] = [], isPaused: Bool = false) {
            self.endpoint = endpoint
            self.sources = sources
            self.isPaused = isPaused
        }
    }
    /// A user's id, or a chat's (negative) when someone joined as a group or channel.
    public var peerId: Int64
    public var source: UInt32 = 0, screenSource: UInt32 = 0
    public var camera: Video?, screen: Video?
    public var bio = ""
    public var isSelf = false
    public var isSpeaking = false
    public var handRaised = false
    /// Muted by an administrator or themselves; `canUnmuteSelf` tells which.
    public var isMuted = false
    public var canUnmuteSelf = false
    public var isMutedForMe = false
    public var canMuteForAll = false, canUnmuteForAll = false, canMuteForMe = false, canUnmuteForMe = false
    /// 1 to 20000; 10000 is as sent.
    public var volume = 10000
    public var order = ""

    public init(peerId: Int64) { self.peerId = peerId }

    public init(_ p: TDObject) {
        peerId = Self.peer(p.object("participant_id"))
        source = Self.source(p.int("audio_source_id"))
        screenSource = Self.source(p.int("screen_sharing_audio_source_id"))
        camera = Self.video(p.object("video_info"))
        screen = Self.video(p.object("screen_sharing_video_info"))
        bio = p.string("bio") ?? ""
        isSelf = p.bool("is_current_user")
        isSpeaking = p.bool("is_speaking")
        handRaised = p.bool("is_hand_raised")
        isMuted = p.bool("is_muted_for_all_users")
        canUnmuteSelf = p.bool("can_unmute_self")
        isMutedForMe = p.bool("is_muted_for_current_user")
        canMuteForAll = p.bool("can_be_muted_for_all_users")
        canUnmuteForAll = p.bool("can_be_unmuted_for_all_users")
        canMuteForMe = p.bool("can_be_muted_for_current_user")
        canUnmuteForMe = p.bool("can_be_unmuted_for_current_user")
        volume = Int(p.int("volume_level") ?? 10000)
        order = p.string("order") ?? ""
    }

    public static func peer(_ sender: TDObject?) -> Int64 { sender?.int("user_id") ?? sender?.int("chat_id") ?? 0 }
    public static func sender(_ peerId: Int64) -> [String: Any] {
        peerId > 0 ? ["@type": "messageSenderUser", "user_id": peerId] : ["@type": "messageSenderChat", "chat_id": peerId]
    }
    /// TDLib writes the unsigned audio sources as signed numbers.
    static func source(_ value: Int64?) -> UInt32 { UInt32(truncatingIfNeeded: value ?? 0) }
    private static func video(_ info: TDObject?) -> Video? {
        guard let info, let endpoint = info.string("endpoint_id"), !endpoint.isEmpty else { return nil }
        return Video(endpoint: endpoint, sources: info.objects("source_groups").map {
            GroupVideoRequest.Sources(semantics: $0.string("semantics") ?? "", ids: $0.ints("source_ids").map { source($0) })
        }, isPaused: info.bool("is_paused"))
    }
}

/// A message written in the call; it goes away after a while.
public struct GroupCallMessage: Equatable {
    public var id: Int64
    public var peerId: Int64
    public var text: String
    public var date: Date
}

/// The group call on show.
public struct GroupCallState: Equatable {
    public enum End: Equatable {
        case left
        /// Ended for everyone.
        case finished
        /// TDLib's error message ("GROUPCALL_FORBIDDEN").
        case failed(String)
    }
    public enum Phase: Equatable {
        /// Planned: nobody can talk yet.
        case scheduled
        case connecting
        case connected
        case ended(End)
    }

    public var chatId: Int64
    public var info: GroupCallInfo
    public var phase: Phase
    /// Who the user is in the call: their own id, or a chat they speak for.
    public var joinAs: Int64
    /// The own microphone, closed or open.
    public var muted = true
    /// False: only an administrator can let the user speak.
    public var canUnmute = true
    public var handRaised = false
    public var videoOn = false
    /// Highest first.
    public var participants: [GroupParticipant] = []
    public var messages: [GroupCallMessage] = []
    /// A group call of its own, end-to-end encrypted; `chatId` is 0.
    public var isConference = false
    /// The four that stand for the key; empty until everyone has it.
    public var emojis: [String] = []
    /// Everyone who has the key, known from the call's list or not.
    public var keyHolders: [Int64] = []

    public init(chatId: Int64, info: GroupCallInfo, phase: Phase, joinAs: Int64) {
        self.chatId = chatId
        self.info = info
        self.phase = phase
        self.joinAs = joinAs
    }

    public var end: End? {
        if case let .ended(end) = phase { return end }
        return nil
    }
    public var own: GroupParticipant? { participants.first(where: \.isSelf) }
}

/// A camera or a screen to show, and how large.
public struct GroupVideoWish: Equatable {
    public var endpoint: String
    public var minimum: GroupVideoQuality
    public var maximum: GroupVideoQuality
    public init(endpoint: String, minimum: GroupVideoQuality = .thumbnail, maximum: GroupVideoQuality) {
        self.endpoint = endpoint
        self.minimum = minimum
        self.maximum = maximum
    }
}
