import Foundation
import TDClient

/// Video chats: one at a time, between TDLib (which joins, lists people and carries what they may do) and a
/// `GroupCallEngine` (the media). Main queue only.
///
/// Nothing here joins by itself: `join` and `create` are what a click calls. Joining starts muted, and the microphone
/// opens only in `toggleMute`; the server can close it, never open it.
public final class GroupCallController {
    public enum Problem: Equatable {
        case noEngine(String)
        case noCamera
        /// A request failed: TDLib's error message.
        case refused(String)
    }
    public enum Sound: Equatable { case joined, left, unmuted, reconnecting, recording }

    /// Makes the media; nil without a library that has group calls.
    public let engine: GroupCallEngine?
    private let cameras: CallEngine?
    private let engineProblem: String
    private let send: (TDObject, ((TDObject) -> Void)?) -> Void
    /// False in silent runs (shots of the real account): joining, starting and changing calls are refused.
    public var isAllowed = true

    /// The call on show; nil closes the window.
    public private(set) var state: GroupCallState? {
        didSet { if state != oldValue { onChange?(state) } }
    }
    public var onChange: ((GroupCallState?) -> Void)?
    /// The levels of who is heard, by peer, ten times a second.
    public var onLevels: (([Int64: Float]) -> Void)?
    public var onSound: ((Sound) -> Void)?
    public var onProblem: ((Problem) -> Void)?
    /// The user joins another call during this one: ask, then `proceed` leaves the current one.
    public var onReplace: ((_ current: Int64, _ next: Int64, _ proceed: @escaping () -> Void) -> Void)?
    /// A live stream was joined or left: what plays it (`nil` when there is none).
    public var onStream: ((_ groupCallId: Int64?) -> Void)?

    public var inputDevice = "", outputDevice = "", cameraDevice: String?
    /// Fills the three from the settings before a call uses them.
    public var chosenDevices: (() -> (input: String, output: String, camera: String?))?
    private func takeDevices() { if let chosen = chosenDevices?() { (inputDevice, outputDevice, cameraDevice) = chosen } }
    public private(set) var noiseSuppression = true
    public var customEngine = false
    /// How long a message in the call stays.
    public var messageLife: TimeInterval = 10

    public private(set) var media: GroupCallMedia?
    public private(set) var camera: CallCamera?
    /// Tells a call, and each of its connections, apart from the next in late answers.
    private var serial = 0
    private var inviteHash = ""
    /// How the conference call on show was opened, and what encrypts it.
    private var conference: (source: ConferenceSource, cipher: ConferenceCipher)?
    /// TDLib's requests for a conference call's frames, on any thread.
    public var answer: ((TDObject) -> TDObject?)?
    /// What TDLib told of a call before its number was known here.
    private var early: [TDObject] = []
    private var ownId: Int64
    private var ownSource: UInt32 = 0
    private var people: [Int64: GroupParticipant] = [:]
    private var volumes: [UInt32: Double] = [:]
    private var wishes: [GroupVideoWish] = []
    private var requested: [GroupVideoRequest] = []
    private var speaking = Set<UInt32>()
    /// The microphone is open because a key is held.
    public private(set) var holdsToTalk = false
    private var lastVoice: [UInt32: Date] = [:]
    /// Sources TDLib did not know, not asked about again.
    private var waiting: [Int: [UInt32]] = [:]
    private var retries = 0
    private var chatOfNew: [Int64: Int64] = [:]
    /// Runs once the conference call is joined.
    private var onConference: (() -> Void)?

    public init(engine: GroupCallEngine?, cameras: CallEngine? = nil, engineProblem: String = "", ownId: Int64 = 0,
                send: @escaping (TDObject, ((TDObject) -> Void)?) -> Void) {
        self.engine = engine
        self.cameras = cameras
        self.engineProblem = engineProblem
        self.ownId = ownId
        self.send = send
    }

    public func setOwnId(_ id: Int64) { ownId = id }

    // MARK: Joining

    /// Opens a chat's video chat: joins it, or shows when it is planned. `joinAs` is the user or a chat they may speak for.
    public func join(chatId: Int64, groupCallId: Int64, joinAs: Int64? = nil, inviteHash: String = "") {
        guard isAllowed, groupCallId != 0 else { return }
        if let current = state, current.end == nil {
            guard current.info.id != groupCallId else { onChange?(current); return }
            onReplace?(current.chatId, chatId) { [weak self] in
                self?.leave()
                self?.open(chatId, groupCallId, joinAs, inviteHash)
            }
            return
        }
        open(chatId, groupCallId, joinAs, inviteHash)
    }

    /// Joins a conference call, or makes one.
    public func join(_ source: ConferenceSource, then: (() -> Void)? = nil) {
        guard isAllowed else { return }
        guard let engine else { onProblem?(.noEngine(engineProblem)); return }
        guard engine.encrypts, let answer else { onProblem?(.noEngine("the call library has no encryption for conference calls: build it anew")); return }
        let open = { [weak self] in
            guard let self else { return }
            self.reset()
            self.conference = (source, ConferenceCipher(answer))
            self.onConference = then
            var state = GroupCallState(chatId: 0, info: GroupCallInfo(id: 0), phase: .connecting, joinAs: self.ownId)
            state.isConference = true
            self.state = state
            self.connect()
        }
        guard let current = state, current.end == nil else { open(); return }
        if case let .message(_, _, id) = source, id != 0, id == current.info.uniqueId { onChange?(current); return }
        if case let .link(link) = source, link == current.info.link { onChange?(current); return }
        onReplace?(current.chatId, 0) { [weak self] in self?.leave(); open() }
    }

    private func open(_ chatId: Int64, _ groupCallId: Int64, _ joinAs: Int64?, _ inviteHash: String) {
        reset()
        self.inviteHash = inviteHash
        let serial = serial
        state = GroupCallState(chatId: chatId, info: GroupCallInfo(id: groupCallId), phase: .connecting, joinAs: joinAs ?? ownId)
        send(TDObject("getGroupCall", ["group_call_id": groupCallId])) { [weak self] answer in
            guard let self, self.serial == serial, self.state?.end == nil else { return }
            guard answer.type == "groupCall" else { self.finish(.failed(answer.string("message") ?? "")); return }
            let info = GroupCallInfo(answer)
            self.state?.info = info
            if !info.isActive, info.scheduled == nil { self.finish(.finished) }
            else if info.scheduled != nil { self.state?.phase = .scheduled }
            else { self.connect() }
        }
    }

    /// Starts the media, muted, and joins with what it says. `muted` stays as it was when the server asks to join again.
    private func connect() {
        guard var next = state else { return }
        guard let engine else {
            finish(.failed(""))
            onProblem?(.noEngine(engineProblem))
            return
        }
        serial += 1
        let serial = serial
        media?.stop()
        requested = []
        volumes = [:]
        waiting = [:]
        speaking = []
        ownSource = 0
        next.phase = .connecting
        state = next
        takeDevices()
        var config = GroupCallConfig(inputDevice: inputDevice, outputDevice: outputDevice, noiseSuppression: noiseSuppression, customEngine: customEngine)
        config.crypt = conference?.cipher.crypt
        let media = engine.startGroup(config) { [weak self] event in
            guard let self, self.serial == serial else { return }
            self.engineSays(event)
        }
        guard let media else { finish(.failed("")); return }
        self.media = media
        if !next.muted { media.setMuted(false) }
        if let camera { media.setCamera(camera) }
        media.requestPayload()
    }

    private func sendJoin(_ source: UInt32, _ json: String) {
        guard let state, state.phase == .connecting else { return }
        ownSource = source
        let serial = serial
        if let conference { sendConferenceJoin(conference.source, source, json); return }
        send(TDObject("joinVideoChat", [
            "group_call_id": state.info.id, "participant_id": GroupParticipant.sender(state.joinAs), "invite_hash": inviteHash,
            "join_parameters": ["@type": "groupCallJoinParameters", "audio_source_id": Int32(bitPattern: source), "payload": json,
                                "is_muted": state.muted, "is_my_video_enabled": camera != nil] as [String: Any],
        ])) { [weak self] answer in
            guard let self, self.serial == serial, let state = self.state, state.end == nil else { return }
            guard answer.type == "text", let response = answer.string("text") else {
                let message = answer.string("message") ?? ""
                // The audio source was taken by someone else: another engine has another one.
                if message.contains("SSRC_DUPLICATE"), self.retries < 3 {
                    self.retries += 1
                    self.connect()
                } else {
                    self.finish(.failed(message))
                }
                return
            }
            self.retries = 0
            self.send(TDObject("loadGroupCallParticipants", ["group_call_id": state.info.id, "limit": 100]), nil)
            if state.info.isStream {
                // A live stream comes in parts from Telegram's servers, not through the engine.
                self.media?.stop()
                self.media = nil
                self.state?.phase = .connected
                self.onStream?(state.info.id)
            } else {
                self.media?.join(response)
                self.applyVolumes()
                self.applyVideos()
            }
        }
    }

    private func sendConferenceJoin(_ source: ConferenceSource, _ audio: UInt32, _ json: String) {
        guard let state else { return }
        let serial = serial
        // A call made here is joined again with its link.
        let input = source.input ?? (state.info.link.isEmpty ? nil : ["@type": "inputGroupCallLink", "link": state.info.link])
        let parameters: [String: Any] = ["@type": "groupCallJoinParameters", "audio_source_id": Int32(bitPattern: audio), "payload": json,
                                         "is_muted": state.muted, "is_my_video_enabled": camera != nil]
        let request = input.map { TDObject("joinGroupCall", ["input_group_call": $0, "join_parameters": parameters]) } ?? TDObject("createGroupCall", ["join_parameters": parameters])
        send(request) { [weak self] answer in
            guard let self else { return }
            guard self.serial == serial, self.state?.end == nil else {
                // Closed while it was joining.
                if self.state?.isConference != true, let id = answer.int("group_call_id") { self.send(TDObject("leaveGroupCall", ["group_call_id": id]), nil) }
                return
            }
            guard answer.type == "groupCallInfo", let id = answer.int("group_call_id"), let response = answer.string("join_payload") else {
                let message = answer.string("message") ?? ""
                if message.contains("SSRC_DUPLICATE"), self.retries < 3 { self.retries += 1; self.connect() } else { self.finish(.failed(message)) }
                return
            }
            self.retries = 0
            self.state?.info.id = id
            self.conference?.cipher.groupCallId = id
            let early = self.early
            self.early = []
            for update in early { self.handle(update) }
            self.send(TDObject("getGroupCall", ["group_call_id": id])) { [weak self] answer in
                guard let self, self.serial == serial, answer.type == "groupCall" else { return }
                self.changed(GroupCallInfo(answer))
                let then = self.onConference
                self.onConference = nil
                then?()
            }
            self.send(TDObject("loadGroupCallParticipants", ["group_call_id": id, "limit": 100]), nil)
            self.media?.join(response)
            self.applyVolumes()
            self.applyVideos()
        }
    }

    private func engineSays(_ event: GroupCallEngineEvent) {
        guard let state, state.end == nil else { return }
        switch event {
        case let .payload(source, json): sendJoin(source, json)
        case let .network(connected):
            if connected, state.phase == .connecting {
                self.state?.phase = .connected
                onSound?(.joined)
            } else if !connected, state.phase == .connected {
                self.state?.phase = .connecting
                onSound?(.reconnecting)
            }
        case let .levels(levels): hear(levels)
        case let .unknown(request, sources): describe(request, sources)
        }
    }

    // MARK: Leaving and ending

    /// Leaves; with `endForAll` an administrator ends the video chat.
    public func leave(endForAll: Bool = false) {
        guard let state else { return }
        guard state.end == nil else { close(); return }
        if endForAll {
            guard isAllowed else { return }
            send(TDObject("endGroupCall", ["group_call_id": state.info.id]), report())
        } else if state.phase != .scheduled, state.info.id != 0 {
            send(TDObject("leaveGroupCall", ["group_call_id": state.info.id]), nil)
        }
        finish(.left)
        close()
    }

    /// Takes the ended call's window away.
    public func close() {
        guard state != nil else { return }
        if state?.end == nil { leave(); return }
        state = nil
    }

    private func finish(_ end: GroupCallState.End) {
        let wasStream = state?.info.isStream == true
        let heard = state?.phase == .connected
        stopMedia()
        state?.muted = true
        state?.videoOn = false
        state?.phase = .ended(end)
        if wasStream { onStream?(nil) }
        if heard { onSound?(.left) }
    }

    private func stopMedia() {
        serial += 1
        media?.stop()
        media = nil
        camera = nil
    }

    private func reset() {
        stopMedia()
        people = [:]
        wishes = []
        requested = []
        lastVoice = [:]
        holdsToTalk = false
        retries = 0
        conference = nil
        onConference = nil
        early = []
        state = nil
    }

    // MARK: Creating

    /// Starts a video chat in a chat, or plans it (`start`), or opens a live stream (`stream`), then joins it.
    public func create(chatId: Int64, title: String = "", start: Date? = nil, stream: Bool = false, joinAs: Int64? = nil) {
        guard isAllowed else { return }
        guard engine != nil else { onProblem?(.noEngine(engineProblem)); return }
        let create = { [weak self] in
            guard let self else { return }
            self.send(TDObject("createVideoChat", ["chat_id": chatId, "title": title, "start_date": start.map { Int64($0.timeIntervalSince1970) } ?? 0,
                                                   "is_rtmp_stream": stream])) { [weak self] answer in
                guard let self else { return }
                guard let id = answer.int("id"), answer.type == "groupCallId" else { self.onProblem?(.refused(answer.string("message") ?? "")); return }
                self.join(chatId: chatId, groupCallId: id, joinAs: joinAs)
            }
        }
        // The server creates the call as the chat's default participant.
        if let joinAs, joinAs != ownId {
            send(TDObject("setVideoChatDefaultParticipant", ["chat_id": chatId, "default_participant_id": GroupParticipant.sender(joinAs)])) { [weak self] answer in
                if answer.type == "error" { self?.onProblem?(.refused(answer.string("message") ?? "")) } else { create() }
            }
        } else { create() }
    }

    /// Starts a planned video chat now.
    public func startScheduled() {
        guard isAllowed, let state, state.phase == .scheduled, state.info.canManage else { return }
        send(TDObject("startScheduledVideoChat", ["group_call_id": state.info.id]), report())
    }

    public func toggleReminder() {
        guard isAllowed, let state, state.phase == .scheduled else { return }
        self.state?.info.remind.toggle()
        send(TDObject("toggleVideoChatEnabledStartNotification", ["group_call_id": state.info.id, "enabled_start_notification": !state.info.remind]), report())
    }

    // MARK: The own microphone, hand and camera

    /// Opens or closes the microphone. Someone who may not speak raises their hand instead.
    public func toggleMute() {
        guard isAllowed, let state, state.phase == .connected, !state.info.isStream, let media else { return }
        guard state.canUnmute else { setHand(true); return }
        holdsToTalk = false
        setMicrophone(open: state.muted, media, state.joinAs)
        if state.muted { onSound?(.unmuted) }
    }

    private func setMicrophone(open: Bool, _ media: GroupCallMedia, _ joinAs: Int64) {
        state?.muted = !open
        media.setMuted(!open)
        if !open { lastVoice[0] = nil; setSpeaking(0, false) }
        muteOnServer(joinAs, !open)
    }

    /// Push to talk (the Mac's pushToTalkTransition): the microphone is open while the key is held. A key pressed while it
    /// is open anyway, or by someone who may not speak, does nothing.
    public func holdToTalk(_ down: Bool) {
        if !down {
            guard holdsToTalk else { return }
            holdsToTalk = false
            if let state, state.phase == .connected, !state.muted, let media { setMicrophone(open: false, media, state.joinAs) }
            return
        }
        guard isAllowed, let state, state.phase == .connected, !state.info.isStream, state.muted, state.canUnmute, let media else { return }
        holdsToTalk = true
        setMicrophone(open: true, media, state.joinAs)
    }

    public func setHand(_ raised: Bool) {
        guard isAllowed, let state, state.end == nil, state.phase != .scheduled else { return }
        self.state?.handRaised = raised
        send(TDObject("toggleGroupCallParticipantIsHandRaised", ["group_call_id": state.info.id, "participant_id": GroupParticipant.sender(state.joinAs),
                                                                 "is_hand_raised": raised]), report())
    }

    public func toggleCamera() {
        guard isAllowed, let state, state.phase == .connected, let media else { return }
        if camera != nil {
            media.setCamera(nil)
            camera = nil
        } else {
            guard state.info.canEnableVideo else { return }
            takeDevices()
            guard let opened = cameras?.openCamera(cameraDevice, onFailure: { [weak self] in
                guard let self, self.camera != nil else { return }
                self.toggleCamera()
                self.onProblem?(.noCamera)
            }) else { onProblem?(.noCamera); return }
            camera = opened
            media.setCamera(opened)
        }
        let on = camera != nil
        self.state?.videoOn = on
        send(TDObject("toggleGroupCallIsMyVideoEnabled", ["group_call_id": state.info.id, "is_my_video_enabled": on]), report())
    }

    public func setDevices(input: String? = nil, output: String? = nil, camera device: String? = nil) {
        if let input { inputDevice = input }
        if let output { outputDevice = output }
        if input != nil || output != nil { media?.setDevices(input: input, output: output) }
        if let device {
            cameraDevice = device.isEmpty ? nil : device
            if camera != nil, let opened = cameras?.openCamera(cameraDevice, onFailure: {}) {
                camera = opened
                media?.setCamera(opened)
            }
        }
    }

    public func setNoiseSuppression(_ on: Bool) {
        noiseSuppression = on
        media?.setNoiseSuppression(on)
    }

    // MARK: Other people

    /// Mutes someone or lets them speak: for all when the user manages the call, otherwise only for themselves.
    public func setMuted(_ peerId: Int64, _ muted: Bool) {
        guard isAllowed, let person = people[peerId], !person.isSelf else { return }
        guard muted ? person.canMuteForAll || person.canMuteForMe : person.canUnmuteForAll || person.canUnmuteForMe else { return }
        muteOnServer(peerId, muted)
    }

    private func muteOnServer(_ peerId: Int64, _ muted: Bool) {
        guard let state else { return }
        send(TDObject("toggleGroupCallParticipantIsMuted", ["group_call_id": state.info.id, "participant_id": GroupParticipant.sender(peerId), "is_muted": muted]), report())
    }

    /// Someone's volume, 0 to 2 (0 mutes them). While the slider moves only the engine hears of it; `final` tells the server.
    public func setVolume(_ peerId: Int64, _ volume: Double, final: Bool) {
        guard isAllowed, let state, let person = people[peerId], !person.isSelf else { return }
        let volume = min(2, max(0, volume))
        for source in [person.source, person.screenSource] where source != 0 {
            volumes[source] = volume
            media?.setVolume(source: source, volume)
        }
        guard final else { return }
        if volume == 0 { setMuted(peerId, true); return }
        send(TDObject("setGroupCallParticipantVolumeLevel", ["group_call_id": state.info.id, "participant_id": GroupParticipant.sender(peerId),
                                                             "volume_level": max(1, Int(volume * 10000))]), report())
    }

    private func applyVolumes() {
        guard let media else { return }
        for person in people.values where !person.isSelf {
            let volume = person.isMutedForMe ? 0 : Double(person.volume) / 10000
            for source in [person.source, person.screenSource] where source != 0 && volumes[source] ?? 1 != volume {
                volumes[source] = volume
                media.setVolume(source: source, volume)
            }
        }
    }

    public func invite(_ userIds: [Int64], completion: ((TDObject) -> Void)? = nil) {
        guard isAllowed, let state else { return }
        if state.isConference {
            for user in userIds {
                send(TDObject("inviteGroupCallParticipant", ["group_call_id": state.info.id, "user_id": user, "is_video": camera != nil])) { [weak self] answer in
                    if answer.type == "error" { self?.onProblem?(.refused(answer.string("message") ?? "")) }
                    completion?(answer)
                }
            }
            return
        }
        send(TDObject("inviteVideoChatParticipants", ["group_call_id": state.info.id, "user_ids": userIds])) { [weak self] answer in
            if answer.type == "error" { self?.onProblem?(.refused(answer.string("message") ?? "")) }
            completion?(answer)
        }
    }

    /// A link to the call; with `speaker` it lets whoever opens it speak.
    public func link(speaker: Bool, _ completion: @escaping (String?) -> Void) {
        guard isAllowed, let state else { return }
        if state.isConference { completion(state.info.link.isEmpty ? nil : state.info.link); return }
        send(TDObject("getVideoChatInviteLink", ["group_call_id": state.info.id, "can_self_unmute": speaker])) { [weak self] answer in
            if answer.type == "error" { self?.onProblem?(.refused(answer.string("message") ?? "")) }
            completion(answer.string("url"))
        }
    }

    /// Takes someone out of a conference call the user made.
    public func ban(_ userId: Int64) {
        guard isAllowed, let state, state.isConference, state.info.isOwned else { return }
        send(TDObject("banGroupCallParticipants", ["group_call_id": state.info.id, "user_ids": [String(userId)]]), report())
    }

    public func loadMore() {
        guard let state, state.info.isJoined, !state.info.loadedAll else { return }
        send(TDObject("loadGroupCallParticipants", ["group_call_id": state.info.id, "limit": 100]), nil)
    }

    // MARK: The call's settings

    /// Sends a change of the call; the answer comes back as `updateGroupCall`.
    private func change(_ type: String, _ fields: [String: Any]) {
        guard isAllowed, let state else { return }
        send(TDObject(type, fields.merging(["group_call_id": state.info.id]) { a, _ in a }), report())
    }
    public func setTitle(_ title: String) { change("setVideoChatTitle", ["title": title]) }
    public func setMutesNew(_ on: Bool) { change("toggleVideoChatMuteNewParticipants", ["mute_new_participants": on]) }
    public func setMessagesAllowed(_ on: Bool) { change("toggleGroupCallAreMessagesAllowed", ["are_messages_allowed": on]) }
    public func revokeLinks() { change("revokeGroupCallInviteLink", [:]) }
    public func startRecording(title: String, video: Bool, portrait: Bool) {
        change("startGroupCallRecording", ["title": title, "record_video": video, "use_portrait_orientation": portrait])
        onSound?(.recording)
    }
    public func stopRecording() { change("endGroupCallRecording", [:]) }
    public func sendMessage(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, state?.info.canSendMessages == true else { return }
        change("sendGroupCallMessage", ["text": ["@type": "formattedText", "text": text, "entities": []] as [String: Any], "paid_message_star_count": 0])
    }

    /// Goes on as someone else: leaves the media and joins again.
    public func setJoinAs(_ peerId: Int64) {
        guard isAllowed, let state, state.joinAs != peerId, state.end == nil else { return }
        self.state?.joinAs = peerId
        if state.phase == .scheduled {
            send(TDObject("setVideoChatDefaultParticipant", ["chat_id": state.chatId, "default_participant_id": GroupParticipant.sender(peerId)]), report())
            return
        }
        self.state?.muted = true
        people = [:]
        self.state?.participants = []
        connect()
    }

    private func report() -> (TDObject) -> Void {
        { [weak self] answer in
            guard answer.type == "error", let message = answer.string("message") else { return }
            self?.onProblem?(.refused(message))
        }
    }

    // MARK: Video

    /// The cameras and screens the window shows. The user's own is never asked for.
    public func show(_ wishes: [GroupVideoWish]) {
        guard wishes != self.wishes else { return }
        self.wishes = wishes
        applyVideos()
    }

    /// The pictures of an endpoint; the own camera's come from the camera.
    public func frames(_ endpoint: String) -> CallFrames? {
        if let own = state?.own, own.camera?.endpoint == endpoint { return camera?.frames }
        return media?.frames(endpoint: endpoint)
    }

    private func applyVideos() {
        guard let media, state?.phase != .scheduled else { return }
        var list: [GroupVideoRequest] = []
        for wish in wishes {
            for person in people.values where !person.isSelf {
                for (video, source) in [(person.camera, person.source), (person.screen, person.screenSource)] {
                    guard let video, video.endpoint == wish.endpoint, !video.sources.isEmpty else { continue }
                    list.append(GroupVideoRequest(audioSource: source == 0 ? person.source : source, peerId: person.peerId, endpoint: video.endpoint,
                                                  sources: video.sources, minimum: wish.minimum, maximum: wish.maximum))
                }
            }
        }
        guard list != requested else { return }
        for old in requested where !list.contains(where: { $0.endpoint == old.endpoint }) { media.closeFrames(endpoint: old.endpoint) }
        requested = list
        media.requestVideos(list)
    }

    // MARK: Hearing

    private static let threshold: Float = 0.1
    /// Someone who pauses for a moment still speaks.
    private static let pause: TimeInterval = 0.7

    private func hear(_ levels: [GroupCallLevel]) {
        let now = Date()
        var byPeer: [Int64: Float] = [:]
        for level in levels {
            if level.voice, level.level > Self.threshold {
                lastVoice[level.source] = now
                setSpeaking(level.source, true)
            }
            if let peer = peer(of: level.source) { byPeer[peer] = max(byPeer[peer] ?? 0, level.level) }
        }
        for source in speaking where now.timeIntervalSince(lastVoice[source] ?? .distantPast) > Self.pause { setSpeaking(source, false) }
        onLevels?(byPeer)
    }

    private func setSpeaking(_ source: UInt32, _ on: Bool) {
        guard speaking.contains(source) != on, let state else { return }
        if on { speaking.insert(source) } else { speaking.remove(source) }
        // Tells only this TDLib, which then moves them up the list and answers with an update.
        send(TDObject("setGroupCallParticipantIsSpeaking", ["group_call_id": state.info.id, "audio_source": Int32(bitPattern: source), "is_speaking": on]), nil)
    }

    private func peer(of source: UInt32) -> Int64? {
        if source == 0 || source == ownSource { return state?.joinAs }
        return people.values.first { $0.source == source || $0.screenSource == source }?.peerId
    }

    /// Answers the engine about sources it doesn't know, asking TDLib about those not loaded yet.
    private func describe(_ request: Int, _ sources: [UInt32]) {
        waiting[request] = sources
        answerWaiting()
        guard waiting[request] != nil, let state else { return }
        for source in sources where peer(of: source) == nil {
            send(TDObject("setGroupCallParticipantIsSpeaking", ["group_call_id": state.info.id, "audio_source": Int32(bitPattern: source), "is_speaking": true]), nil)
        }
        let serial = serial
        // Hearing someone unnamed is better than not hearing them.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.serial == serial else { return }
            self.answerWaiting(final: request)
        }
    }

    private func answerWaiting(final: Int? = nil) {
        for (request, sources) in waiting {
            let known = sources.compactMap { source in peer(of: source).map { (source: source, peerId: $0) } }
            guard known.count == sources.count || request == final else { continue }
            waiting[request] = nil
            media?.describe(request: request, sources.map { source in (source: source, peerId: peer(of: source) ?? 0) })
        }
    }

    // MARK: TDLib's side

    /// Every update of TDLib's; the others are ignored.
    public func handle(_ update: TDObject) {
        if state?.isConference == true, state?.info.id == 0, state?.end == nil, update.type.hasPrefix("updateGroupCall") || update.type == "updateNewGroupCallMessage" {
            early.append(update)
            return
        }
        switch update.type {
        case "updateGroupCall":
            guard let call = update.object("group_call"), call.int("id") == state?.info.id else { return }
            changed(GroupCallInfo(call))
        case "updateGroupCallParticipant":
            guard update.int("group_call_id") == state?.info.id, let value = update.object("participant") else { return }
            changed(GroupParticipant(value))
        case "updateGroupCallParticipants":
            guard update.int("group_call_id") == state?.info.id, state?.isConference == true else { return }
            state?.keyHolders = update.ints("participant_user_ids")
        case "updateGroupCallVerificationState":
            guard update.int("group_call_id") == state?.info.id, state?.isConference == true else { return }
            state?.emojis = update.fields["emojis"] as? [String] ?? []
        case "updateNewGroupCallMessage":
            guard let id = state?.info.id, update.int("group_call_id") == id, let message = update.object("message") else { return }
            let new = GroupCallMessage(id: message.int("message_id") ?? 0, peerId: GroupParticipant.peer(message.object("sender_id")),
                                       text: message.object("text")?.string("text") ?? "", date: Date())
            state?.messages.append(new)
            let serial = serial
            DispatchQueue.main.asyncAfter(deadline: .now() + messageLife) { [weak self] in
                if self?.serial == serial { self?.state?.messages.removeAll { $0.id == new.id } }
            }
        case "updateGroupCallMessageSendFailed":
            guard update.int("group_call_id") == state?.info.id else { return }
            state?.messages.removeAll { $0.id == update.int("message_id") }
            onProblem?(.refused(update.object("error")?.string("message") ?? ""))
        case "updateGroupCallMessagesDeleted":
            guard update.int("group_call_id") == state?.info.id else { return }
            let ids = Set(update.ints("message_ids"))
            state?.messages.removeAll { ids.contains($0.id) }
        default: break
        }
    }

    private func changed(_ info: GroupCallInfo) {
        guard let old = state, old.end == nil else { return }
        state?.info = info
        if !info.isActive, info.scheduled == nil {
            finish(.finished)
        } else if old.phase == .scheduled, info.scheduled == nil {
            // The user chose to wait in the window; it goes on, muted.
            connect()
        } else if info.needsRejoin, !old.info.needsRejoin, old.phase != .scheduled {
            connect()
        }
    }

    private func changed(_ person: GroupParticipant) {
        guard var next = state, next.end == nil else { return }
        if person.order.isEmpty { people[person.peerId] = nil } else { people[person.peerId] = person }
        next.participants = people.values.sorted { ($0.order, $0.peerId) > ($1.order, $1.peerId) }
        if person.isSelf {
            // Nobody but the user opens the microphone: "unmuted" from the server changes only what is allowed.
            next.canUnmute = !person.isMuted || person.canUnmuteSelf
            next.handRaised = person.handRaised
            if person.isMuted, !next.muted {
                next.muted = true
                media?.setMuted(true)
            }
        }
        state = next
        applyVolumes()
        applyVideos()
        answerWaiting()
    }
}
