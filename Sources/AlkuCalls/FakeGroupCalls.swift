import Foundation
import TDClient

/// Group media without media, for the demo and tests.
public final class FakeGroupEngine: GroupCallEngine {
    public final class Media: GroupCallMedia {
        public let config: GroupCallConfig
        public let source: UInt32
        public private(set) var response: String?
        /// As the real engine: closed until the first `setMuted(false)`.
        public private(set) var microphone = false
        public private(set) var described: [Int: [UInt32: Int64]] = [:]
        public private(set) var camera: CallCamera?
        public private(set) var volumes: [UInt32: Double] = [:]
        public private(set) var videos: [GroupVideoRequest] = []
        public private(set) var noiseSuppression: Bool
        public private(set) var stopped = false
        public private(set) var outputs: [String: CallFrames] = [:]
        private let onEvent: (GroupCallEngineEvent) -> Void

        init(_ config: GroupCallConfig, _ source: UInt32, _ onEvent: @escaping (GroupCallEngineEvent) -> Void) {
            self.config = config
            self.source = source
            noiseSuppression = config.noiseSuppression
            self.onEvent = onEvent
        }
        public func emit(_ event: GroupCallEngineEvent) { if !stopped { onEvent(event) } }
        public func requestPayload() { emit(.payload(source: source, json: "{\"ssrc\":\(Int32(bitPattern: source))}")) }
        public func join(_ response: String) { self.response = response }
        public func describe(request: Int, _ people: [(source: UInt32, peerId: Int64)]) {
            described[request] = Dictionary(people.map { ($0.source, $0.peerId) }) { a, _ in a }
        }
        public func setMuted(_ muted: Bool) { microphone = !muted }
        public func setNoiseSuppression(_ on: Bool) { noiseSuppression = on }
        public func setCamera(_ camera: CallCamera?) { self.camera = camera }
        public func setDevices(input: String?, output: String?) {}
        public func setVolume(source: UInt32, _ volume: Double) { volumes[source] = volume }
        public func requestVideos(_ videos: [GroupVideoRequest]) { self.videos = videos }
        public func frames(endpoint: String) -> CallFrames {
            if let frames = outputs[endpoint] { return frames }
            let frames = CallFrames()
            outputs[endpoint] = frames
            return frames
        }
        public func closeFrames(endpoint: String) { outputs[endpoint] = nil }
        public func stop() { stopped = true; microphone = false }
    }

    public private(set) var all: [Media] = []
    public var media: Media? { all.last }
    public init() {}
    public func startGroup(_ config: GroupCallConfig, onEvent: @escaping (GroupCallEngineEvent) -> Void) -> GroupCallMedia? {
        // Above Int32.max, as half of the real ones are.
        let media = Media(config, 4_000_000_000 + UInt32(all.count), onEvent)
        all.append(media)
        return media
    }
}

/// TDLib's side of a video chat, scripted; it never touches a network. People are changed with `person`, the call with `call`.
public final class ScriptedGroupServer {
    public private(set) var requests: [TDObject] = []
    public var onUpdate: ((TDObject) -> Void)?
    public var onRequest: ((TDObject) -> Void)?
    /// Errors by request type, used once each.
    public var refusals: [String: [String]] = [:]
    public let ownId: Int64
    /// Who the user may join as.
    public var speakers: [Int64] = []
    /// A stand-in for the stream key; `replaceVideoChatRtmpUrl` makes another.
    private var streamKey = 1
    public var call: [String: Any]
    public private(set) var people: [Int64: [String: Any]] = [:]
    /// Joined at once, with the engine connected: for the demo.
    public var onJoined: (() -> Void)?

    public init(id: Int64 = 5, ownId: Int64 = 1, title: String = "", canManage: Bool = false, stream: Bool = false, scheduled: Date? = nil) {
        self.ownId = ownId
        call = [
            "@type": "groupCall", "id": id, "unique_id": "0", "title": title, "invite_link": "", "paid_message_star_count": 0,
            "scheduled_start_date": Int64(scheduled?.timeIntervalSince1970 ?? 0), "enabled_start_notification": false, "is_active": scheduled == nil,
            "is_video_chat": true, "is_live_story": false, "is_rtmp_stream": stream, "is_joined": false, "need_rejoin": false, "is_owned": false,
            "can_be_managed": canManage, "participant_count": 0, "has_hidden_listeners": false, "loaded_all_participants": true,
            "recent_speakers": [], "is_my_video_enabled": false, "is_my_video_paused": false, "can_enable_video": true,
            "mute_new_participants": false, "can_toggle_mute_new_participants": canManage, "can_send_messages": true, "are_messages_allowed": true,
            "can_toggle_are_messages_allowed": canManage, "can_delete_messages": canManage, "record_duration": 0, "is_video_recorded": false, "duration": 0,
        ]
    }
    public var id: Int64 { TDObject(call).int("id") ?? 0 }

    /// Changes the call and tells the client.
    public func change(_ fields: [String: Any]) {
        call.merge(fields) { _, b in b }
        onUpdate?(TDObject("updateGroupCall", ["group_call": call]))
    }

    /// Someone comes or changes; an empty `order` takes them away.
    public func person(_ peerId: Int64, _ fields: [String: Any] = [:]) {
        let own = peerId == ownId || fields["is_current_user"] as? Bool == true
        let manage = TDObject(call).bool("can_be_managed")
        var person = people[peerId] ?? [
            "@type": "groupCallParticipant", "participant_id": GroupParticipant.sender(peerId), "audio_source_id": Int64(abs(peerId) % 100_000),
            "screen_sharing_audio_source_id": 0, "bio": "", "is_current_user": own, "is_speaking": false, "is_hand_raised": false,
            "can_be_muted_for_all_users": manage && !own, "can_be_unmuted_for_all_users": false, "can_be_muted_for_current_user": !manage && !own,
            "can_be_unmuted_for_current_user": false, "is_muted_for_all_users": false, "is_muted_for_current_user": false, "can_unmute_self": false,
            "volume_level": 10000, "order": String(format: "%06d", 500_000 - people.count),
        ]
        person.merge(fields) { _, b in b }
        people[peerId] = person["order"] as? String == "" ? nil : person
        call["participant_count"] = people.count
        onUpdate?(TDObject("updateGroupCallParticipant", ["group_call_id": id, "participant": person]))
    }

    public static func video(_ endpoint: String, base: Int64 = 9000, paused: Bool = false) -> [String: Any] {
        ["@type": "groupCallParticipantVideoInfo", "endpoint_id": endpoint, "is_paused": paused, "source_groups": [
            ["@type": "groupCallVideoSourceGroup", "semantics": "SIM", "source_ids": [base, base + 1, base + 2]],
            ["@type": "groupCallVideoSourceGroup", "semantics": "FID", "source_ids": [base, base + 10]],
        ] as [[String: Any]]]
    }

    public func send(_ request: TDObject, _ completion: ((TDObject) -> Void)?) {
        requests.append(request)
        onRequest?(request)
        if var messages = refusals[request.type], !messages.isEmpty {
            let message = messages.removeFirst()
            refusals[request.type] = messages
            completion?(TDObject("error", ["code": 400, "message": message]))
            return
        }
        switch request.type {
        case "getGroupCall": completion?(TDObject(call))
        case "createVideoChat":
            let start = request.int("start_date") ?? 0
            call["scheduled_start_date"] = start
            call["is_active"] = start == 0
            call["is_rtmp_stream"] = request.bool("is_rtmp_stream")
            call["title"] = request.string("title")
            call["can_be_managed"] = true
            completion?(TDObject("groupCallId", ["id": id]))
        case "joinVideoChat":
            change(["is_joined": true, "need_rejoin": false])
            let source = request.object("join_parameters")?.int("audio_source_id") ?? 0
            let sender = GroupParticipant.peer(request.object("participant_id"))
            person(sender, ["audio_source_id": source, "is_current_user": true,
                            "is_muted_for_all_users": request.object("join_parameters")?.bool("is_muted") ?? true, "can_unmute_self": !TDObject(call).bool("mute_new_participants")])
            completion?(TDObject("text", ["text": "{\"transport\":{}}"]))
            onJoined?()
        case "createGroupCall", "joinGroupCall":
            call.merge(["is_video_chat": false, "invite_link": "https://t.me/call/example", "is_owned": request.type == "createGroupCall", "title": ""]) { _, b in b }
            guard let parameters = request.object("join_parameters") else {
                completion?(TDObject("groupCallInfo", ["group_call_id": id, "join_payload": ""]))
                return
            }
            // TDLib tells of the call and its people before it answers.
            change(["is_joined": true, "need_rejoin": false])
            person(ownId, ["audio_source_id": parameters.int("audio_source_id") ?? 0, "is_current_user": true,
                           "is_muted_for_all_users": parameters.bool("is_muted"), "can_unmute_self": true])
            onUpdate?(TDObject("updateGroupCallVerificationState", ["group_call_id": id, "generation": 1, "emojis": ["🐳", "🎻", "🍋", "🚲"]]))
            completion?(TDObject("groupCallInfo", ["group_call_id": id, "join_payload": "{\"transport\":{}}"]))
            onJoined?()
        case "getGroupCallParticipants":
            completion?(TDObject("groupCallParticipants", ["total_count": max(speakers.count, people.count), "participant_ids": (people.isEmpty ? speakers : people.keys.sorted()).map(GroupParticipant.sender)]))
        case "inviteGroupCallParticipant":
            completion?(TDObject("inviteGroupCallParticipantResultSuccess", ["chat_id": request.int("user_id") ?? 0, "message_id": 1]))
        case "startScheduledVideoChat":
            completion?(TDObject("ok"))
            change(["scheduled_start_date": 0, "is_active": true])
        case "endGroupCall":
            completion?(TDObject("ok"))
            change(["is_active": false, "is_joined": false])
        case "leaveGroupCall":
            completion?(TDObject("ok"))
            change(["is_joined": false])
        case "toggleGroupCallParticipantIsMuted":
            let peer = GroupParticipant.peer(request.object("participant_id")), muted = request.bool("is_muted")
            let manage = TDObject(call).bool("can_be_managed"), own = TDObject(people[peer] ?? [:]).bool("is_current_user")
            if own || manage {
                person(peer, ["is_muted_for_all_users": muted || !own, "can_unmute_self": own || !muted, "can_be_muted_for_all_users": !own && !muted,
                              "can_be_unmuted_for_all_users": !own && muted])
            } else {
                person(peer, ["is_muted_for_current_user": muted, "can_be_muted_for_current_user": !muted, "can_be_unmuted_for_current_user": muted])
            }
            completion?(TDObject("ok"))
        case "toggleGroupCallParticipantIsHandRaised":
            person(GroupParticipant.peer(request.object("participant_id")), ["is_hand_raised": request.bool("is_hand_raised")])
            completion?(TDObject("ok"))
        case "setGroupCallParticipantVolumeLevel":
            person(GroupParticipant.peer(request.object("participant_id")), ["volume_level": request.int("volume_level") ?? 10000])
            completion?(TDObject("ok"))
        case "setGroupCallParticipantIsSpeaking":
            let source = request.int("audio_source") ?? 0
            let peer = people.first { source == 0 ? TDObject($0.value).bool("is_current_user") : TDObject($0.value).int("audio_source_id") == source }
            if let peer {
                person(peer.key, ["is_speaking": request.bool("is_speaking")])
                completion?(TDObject(GroupParticipant.sender(peer.key)))
            } else { completion?(TDObject("error", ["code": 404, "message": "Not Found"])) }
        case "toggleGroupCallIsMyVideoEnabled":
            let on = request.bool("is_my_video_enabled")
            if let own = people.first(where: { TDObject($0.value).bool("is_current_user") }) {
                person(own.key, ["video_info": on ? Self.video("own", base: 100) as Any : NSNull()])
            }
            change(["is_my_video_enabled": on])
            completion?(TDObject("ok"))
        case "sendGroupCallMessage":
            completion?(TDObject("ok"))
            onUpdate?(TDObject("updateNewGroupCallMessage", ["group_call_id": id, "message": [
                "@type": "groupCallMessage", "message_id": requests.count, "sender_id": GroupParticipant.sender(ownId), "date": 0,
                "text": request.fields["text"] ?? [:], "paid_message_star_count": 0, "is_from_owner": false, "can_be_deleted": true] as [String: Any]]))
        case "getVideoChatInviteLink":
            completion?(TDObject("httpUrl", ["url": "https://t.me/example?videochat" + (request.bool("can_self_unmute") ? "=speaker" : "")]))
        case "getVideoChatAvailableParticipants":
            completion?(TDObject("messageSenders", ["total_count": speakers.count, "senders": speakers.map(GroupParticipant.sender)]))
        case "getVideoChatRtmpUrl", "replaceVideoChatRtmpUrl":
            if request.type.hasPrefix("replace") { streamKey += 1 }
            completion?(TDObject("rtmpUrl", ["url": "rtmps://example.org/s/", "stream_key": "demo-stream-key-\(streamKey)"]))
        case "setVideoChatTitle": completion?(TDObject("ok")); change(["title": request.string("title") ?? ""])
        case "toggleVideoChatMuteNewParticipants": completion?(TDObject("ok")); change(["mute_new_participants": request.bool("mute_new_participants")])
        case "toggleGroupCallAreMessagesAllowed": completion?(TDObject("ok")); change(["are_messages_allowed": request.bool("are_messages_allowed")])
        case "startGroupCallRecording": completion?(TDObject("ok")); change(["record_duration": 1, "is_video_recorded": request.bool("record_video")])
        case "endGroupCallRecording": completion?(TDObject("ok")); change(["record_duration": 0])
        default: completion?(TDObject("ok"))
        }
    }
}
