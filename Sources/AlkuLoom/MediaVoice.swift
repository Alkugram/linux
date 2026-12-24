import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUICore
import TDClient

/// The app's sound player: voice messages, round messages' sound and songs, one at a time, with the rest of the chat's
/// queued after it (PlayerQueue). It fills the history's rows as ChatLoomDrawnAudioLive does (the play button turns into
/// pause, the waveform fills, the duration counts; a song shows bars) and tells the player bar (`onChange`).
/// The file is downloaded first (a read); `onStart` is where the host marks a message listened.
public final class VoicePlayback {
    public enum Status: Equatable { case stopped, loading, playing, paused }

    let account: Account
    unowned let history: ChatHistoryLibrary
    let strings: Strings
    let settings: LocalSettings
    public var loadsFromServer = true
    /// The history document's `live` state: row key → live record.
    public var onLive: ((Value) -> Void)?
    /// A message starts playing (not a resume): the host marks it listened.
    public var onStart: ((Int64, Int64) -> Void)?
    /// Another track, status, speed or place.
    public var onChange: (() -> Void)?
    /// A file for a track that has none, in demo mode.
    public var demoFile: ((PlayerTrack) -> String?)?
    /// Plays one that can be played once, in a viewer of its own (SingleTimeMedia).
    public var onOnce: ((HistoryMessage) -> Void)?
    /// The open topic, for finding the rest of its messages.
    public var topic: (Int64) -> SendOptions.Topic? = { _ in nil }

    public let queue = PlayerQueue()
    public private(set) var status = Status.stopped
    /// How much of the file is here while it loads, 0 to 1.
    public private(set) var fetched = 0.0
    public internal(set) var player: SoundPlayer?
    private var pendingDownload: Int64?
    private var lastPublish: CFTimeInterval = 0
    private var paging = false
    private var request = 0

    public init(account: Account, history: ChatHistoryLibrary, strings: Strings, settings: LocalSettings = .shared) {
        self.account = account
        self.history = history
        self.strings = strings
        self.settings = settings
        queue.order = settings.value("player.order").flatMap { $0 as? String }.flatMap(PlayerQueue.Order.init) ?? .normal
        queue.repeats = settings.value("player.repeat").flatMap { $0 as? String }.flatMap(PlayerQueue.Repeat.init) ?? .none
    }

    public var track: PlayerTrack? { status == .stopped ? nil : queue.current }
    public var playing: (chatId: Int64, messageId: Int64)? { track.map { ($0.chatId, $0.messageId) } }
    public var isPlaying: Bool { status == .playing }
    public var duration: Double { player.map { $0.duration > 0 ? $0.duration : track?.duration ?? 0 } ?? track?.duration ?? 0 }
    public var position: Double { min(duration, player?.position ?? 0) }
    public var progress: Double { duration > 0 ? min(1, position / duration) : 0 }

    // MARK: Speed and volume (kept on this device; voice messages and songs have a speed each)

    private var rateKey: String { queue.isMusic ? "player.rate.music" : "player.rate.voice" }
    public var rate: Double {
        get { min(2.5, max(0.2, settings.number(rateKey) ?? 1)) }
        set {
            settings.set(rateKey, min(2.5, max(0.2, (newValue * 10).rounded() / 10)))
            player?.setRate(rate)
            changed()
        }
    }
    public var volume: Double {
        get { min(1, max(0, settings.number("player.volume") ?? 1)) }
        set {
            settings.set("player.volume", min(1, max(0, newValue)))
            player?.setVolume(volume)
            changed()
        }
    }
    public func toggleMute() { volume = volume > 0 ? 0 : 1 }

    public func nextOrder() {
        queue.order = queue.order == .normal ? .reversed : queue.order == .reversed ? .random : .normal
        settings.set("player.order", queue.order.rawValue)
        changed()
    }
    public func nextRepeat() {
        queue.repeats = queue.repeats == .none ? .circle : queue.repeats == .circle ? .one : .none
        settings.set("player.repeat", queue.repeats.rawValue)
        changed()
    }

    // MARK: Playing

    /// The voice row's `chatAudio(id, "button")`: play, pause or resume. `id` is "chat:message".
    public func toggle(_ id: String) {
        let parts = id.split(separator: ":").compactMap { Int64($0) }
        guard parts.count == 2 else { return }
        toggle(chatId: parts[0], messageId: parts[1])
    }

    /// `found`: the message, when it may not be in the loaded history (a profile's shared media, its song).
    public func toggle(chatId: Int64, messageId: Int64, found: HistoryMessage? = nil) {
        if let playing, playing == (chatId, messageId) {
            if player == nil { stop() } else { togglePause() }
            return
        }
        let messages = account.history.messages(chatId)
        if let once = messages.first(where: { $0.id == messageId }) ?? found, let onOnce, SingleTimeMedia.plays(once) {
            pause()
            onOnce(once)
            return
        }
        guard let message = messages.first(where: { $0.id == messageId }) ?? found, let first = make(message) else {
            // One of the playlist that the history has not loaded.
            if status != .stopped, queue.select("\(chatId):\(messageId)") { play() }
            return
        }
        if status == .stopped || !(queue.current?.chatId == chatId && queue.isMusic == first.isMusic && queue.select(first.id)) {
            stop()
            let loaded = messages.contains { $0.id == messageId }
            queue.start(first.once || !loaded ? [first] : messages.compactMap { make($0) }.filter { $0.isMusic == first.isMusic && (!$0.once || $0.id == first.id) }, at: first.id)
            play()
            if !first.once { load(around: true) }
        } else {
            play()
        }
    }

    // MARK: A profile's songs

    /// The songs on a user's profile (getUserProfileAudios), from the first; again, it pauses them. `first` starts before the list is here.
    public func toggleProfile(_ user: Int64, first: TDObject) {
        if status != .stopped, queue.profile == user {
            if player == nil { stop() } else { togglePause() }
            return
        }
        guard let song = song(first, of: user) else { return }
        stop()
        queue.start(profile: user, [song], at: song.id)
        play()
        loadProfile(user)
    }

    public func loadProfile(_ user: Int64) {
        guard loadsFromServer || demoFile != nil else { return }
        Task { @MainActor in
            var songs: [PlayerTrack] = []
            for _ in 0..<10 {
                guard let page = try? await self.account.client.request(TDObject("getUserProfileAudios", ["user_id": user, "offset": songs.count, "limit": 100])), page.type == "audios" else { break }
                let more = page.objects("audios").compactMap { self.song($0, of: user) }
                songs += more
                if more.isEmpty || songs.count >= Int(page.int("total_count") ?? 0) { break }
            }
            guard self.status != .stopped, self.queue.profile == user else { return }
            self.setProfileSongs(songs)
        }
    }

    /// Another order, or one of them gone.
    public func setProfileSongs(_ songs: [PlayerTrack]) {
        let before = queue.current?.id
        queue.setProfile(songs)
        if queue.current?.id != before { play() } else { changed() }
    }

    private func song(_ audio: TDObject, of user: Int64) -> PlayerTrack? {
        PlayerTrack(chatId: user, messageId: -(audio.object("audio")?.int("id") ?? 1), content: TDObject("messageAudio", ["audio": audio.fields]), name: "", strings: strings)
    }

    private func make(_ message: HistoryMessage) -> PlayerTrack? {
        guard ["messageVoiceNote", "messageVideoNote", "messageAudio"].contains(message.contentType), message.deletedAt == nil, let content = message.content else { return nil }
        let name: String
        if let forward = message.forward { name = forward.hiddenName ?? forward.userId.flatMap { account.store.users[$0]?.name } ?? forward.chatId.flatMap { account.store.chats[$0]?.title } ?? "" }
        else { name = message.isOutgoing ? strings("You") : self.name(user: message.senderUserId, chat: message.senderChatId) }
        var track = PlayerTrack(chatId: message.chatId, messageId: message.id, content: content, name: name, strings: strings)
        track?.once = message.isOnce
        return track
    }

    private func name(user: Int64?, chat: Int64?) -> String {
        if let user { return user == account.store.myId ? strings("You") : account.store.users[user]?.name ?? "" }
        return chat.flatMap { account.store.chats[$0]?.title } ?? ""
    }

    private func make(_ raw: TDObject) -> PlayerTrack? { make(HistoryMessage(raw)) }

    public func togglePause() {
        guard let player else { return }
        if player.isPlaying { player.pause(); status = .paused } else { player.play(); status = .playing }
        publish(force: true)
    }

    /// One that is still loading would start by itself later: it is stopped.
    public func pause() { if isPlaying { togglePause() } else if status == .loading { stop() } }

    public func next() { if queue.next() { play() } }
    public func previous() { if queue.previous() { play() } }

    /// Starts the queue's current track from its beginning.
    private func play() {
        release()
        guard let track = queue.current else { stop(); return }
        fetched = 0
        request += 1
        let request = request
        if let path = localPath(track.file) {
            start(path)
        } else if let path = demoFile?(track) {
            start(path)
        } else if let id = track.file?.int("id"), loadsFromServer {
            status = .loading
            pendingDownload = id
            publish(force: true)
            account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 32, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
                guard let self, self.request == request, self.pendingDownload == id else { return }
                self.pendingDownload = nil
                guard let path = self.localPath(file) else { self.stop(); return }
                self.start(path)
            }
        } else {
            stop()
        }
        if queue.index < 5, queue.hasLater { page("top") } else if queue.index >= queue.tracks.count - 5, queue.hasEarlier { page("bottom") }
    }

    /// TDLib can call a file complete that was deleted since; then it is downloaded again.
    func localPath(_ file: TDObject?) -> String? {
        guard let local = file?.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty,
              FileManager.default.fileExists(atPath: path) else { return nil }
        return path
    }

    /// A song's album picture, when its file is here.
    public func cover(_ track: PlayerTrack) -> String? { localPath(track.audio?.object("album_cover_thumbnail")?.object("file")) }

    private func start(_ path: String) {
        guard let track = queue.current, let player = SoundPlayer(path: path) else {
            print("alkugram: player: cannot decode the file")
            stop()
            return
        }
        self.player = player
        player.setRate(rate)
        player.setVolume(volume)
        player.play()
        status = .playing
        onStart?(track.chatId, track.messageId)
        MediaClock.shared.add(self) { [weak self] now in self?.tick(now) }
        publish(force: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.player === player, !player.hasOutput else { return }
            print("alkugram: player: no sound server: silent, clock only")
        }
    }

    private func release() {
        player?.pause()
        player = nil
        if let id = pendingDownload {
            pendingDownload = nil
            account.client.send(TDObject("cancelDownloadFile", ["file_id": id, "only_if_pending": false]))
        }
        MediaClock.shared.remove(self)
    }

    /// Ends playback and closes the player bar.
    public func stop() {
        release()
        request += 1
        guard status != .stopped else { return }
        status = .stopped
        onLive?(.record([:]))
        onChange?()
    }

    /// `chatAudioScrub(id, fraction, ended)`: moves the playing voice.
    public func scrub(_ id: String, fraction: Double) { if track?.id == id { seek(fraction) } }

    public func seek(_ fraction: Double) {
        guard let player, player.duration > 0 else { return }
        player.seek(max(0, min(1, fraction)) * player.duration)
        publish(force: true)
    }

    // MARK: The rest of the chat

    /// More of the chat's tracks: "top" newer ones, "bottom" earlier ones.
    public func page(_ direction: String) {
        guard direction == "top" ? queue.hasLater : queue.hasEarlier else { return }
        load(around: false, newer: direction == "top")
    }

    private func load(around: Bool, newer: Bool = false) {
        // Below zero: a profile's song, in no chat.
        guard loadsFromServer, let track = queue.current, track.messageId > 0, !paging, let edge = around ? track.messageId : (newer ? queue.tracks.first : queue.tracks.last)?.messageId else { return }
        paging = true
        let request = request, size = 50
        var query = TDObject("searchChatMessages", [
            "chat_id": track.chatId, "query": "", "from_message_id": edge, "offset": around ? -size : newer ? -size : 0, "limit": around ? size * 2 : size,
            "filter": ["@type": track.isMusic ? "searchMessagesFilterAudio" : "searchMessagesFilterVoiceAndVideoNote"],
        ])
        if let topic = topic(track.chatId) { query["topic_id"] = topic.td }
        account.client.send(query) { [weak self] result in
            guard let self else { return }
            self.paging = false
            guard let now = self.queue.current, now.chatId == track.chatId, now.isMusic == track.isMusic, self.status != .stopped, request <= self.request else { return }
            let found = result.objects("messages")
            self.queue.merge(found.compactMap { self.make($0) })
            let ids = found.compactMap { $0.int("id") }
            if around || newer { self.queue.hasLater = ids.filter { $0 > edge }.count >= size - 1 }
            if around || !newer { self.queue.hasEarlier = ids.filter { $0 < edge }.count >= size - 1 }
            self.changed()
        }
    }

    public func handle(_ update: TDObject) {
        guard status != .stopped, let track = queue.current else { return }
        switch update.type {
        case "updateFile":
            guard let file = update.object("file"), file.int("id") == pendingDownload, let local = file.object("local") else { return }
            let size = max(file.int("size") ?? 0, file.int("expected_size") ?? 0)
            guard size > 0 else { return }
            fetched = min(1, Double(local.int("downloaded_size") ?? 0) / Double(size))
            publish(force: true)
        case "updateNewMessage":
            guard let message = update.object("message"), message.int("chat_id") == track.chatId, queue.profile == nil, !queue.hasLater, !track.once, let new = make(message) else { return }
            queue.merge([new])
            changed()
        case "updateMessageSendSucceeded":
            guard let message = update.object("message"), let old = update.int("old_message_id"), let new = make(message) else { return }
            queue.rename(old, to: new)
            changed()
        case "updateDeleteMessages":
            guard update.int("chat_id") == track.chatId, update.bool("is_permanent"), !update.bool("from_cache") else { return }
            let ids = Set((update["message_ids"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value ?? ($0 as? Int64) ?? ($0 as? Int).map(Int64.init) })
            if queue.remove(ids) { stop() } else { changed() }
        default: break
        }
    }

    // MARK: What is shown

    private func tick(_ now: CFTimeInterval) {
        guard now - lastPublish > 0.1 else { return }
        if player?.ended == true {
            if queue.finished() == .play { play() } else { stop() }
            return
        }
        publish(force: false)
    }

    private func changed() { publish(force: true) }

    /// The history's rows were built again: the playing one is told its state again.
    public func republish() { if status != .stopped { publish(force: true) } }

    func publish(force: Bool) {
        lastPublish = MediaClock.now()
        guard let track else { return }
        var live: [String: Value] = [:]
        for (key, value) in history.presentations {
            guard case let .record(row) = value, case let .record(audio)? = row["audio"] else { continue }
            let incoming = (row["bubble"].flatMap { value -> String? in
                if case let .record(b) = value { return b["fill"]?.asString } else { return nil }
            } ?? "") == "bubble:incoming"
            if case let .list(slots)? = audio["slots"] {
                // An album's songs have a record each, by their own name.
                for case let .record(slot) in slots where slot["id"]?.asString == track.id { live[track.id] = record(slot, group: audio["g"], incoming: incoming) }
            } else if audio["id"]?.asString == track.id {
                live["\(key)"] = record(audio, group: audio["g"], incoming: incoming)
            }
        }
        onLive?(.record(LoomRecord(live)))
        onChange?()
    }

    /// A song's four bars move while it plays and fall from where they are when it is paused (barPhases).
    private var barsMoved: (id: String, since: Double, from: [Value]?)?

    private func bars(into fields: inout [String: Value], _ audio: LoomRecord) {
        guard let id = audio["id"]?.asString else { return }
        let now = LoomCACurrentMediaTime()
        fields["bars"] = .string(isPlaying ? "playing" : "paused")
        if isPlaying {
            if barsMoved?.id != id || barsMoved?.from != nil { barsMoved = (id, now, nil) }
        } else if let moved = barsMoved, moved.id == id, moved.from == nil, case let .list(lengths)? = audio["bd"] {
            // From 1 to 4 and back, eased in (ChatLoomDrawnAudio.barScale).
            barsMoved = (id, now, lengths.map { length in
                let turn = ((now - moved.since) / max(0.01, length.asDouble ?? 0.3)).truncatingRemainder(dividingBy: 2), x = turn > 1 ? 2 - turn : turn
                return .num(1 + 3 * pow(x, 1.7))
            })
        }
        guard let moved = barsMoved, moved.id == id else { return }
        fields["bs"] = .num(moved.since)
        if let from = moved.from, now - moved.since < 0.25 { fields["bf"] = .list(from) }
    }

    /// Where the sound of the video message `key` ("chat:message") is, while it plays or is paused.
    public func sound(of key: String) -> Double? { player != nil && track?.id == key ? player?.position : nil }

    private func record(_ audio: LoomRecord, group: Value?, incoming: Bool) -> Value? {
        var fields: [String: Value] = ["g": group ?? .null]
        if status == .loading { fields["st"] = .string("fetching"); fields["p"] = .double(max(0.03, fetched)) }
        switch audio["kind"]?.asString {
        case "voice":
            guard let ww = audio["ww"]?.asDouble else { return nil }
            if status != .loading {
                fields["st"] = .string("icon"); fields["p"] = .num(0)
                fields["ic"] = .string(isPlaying ? (incoming ? "icon.audioPauseIn" : "icon.audioPauseOut") : (incoming ? "icon.audioPlayIn" : "icon.audioPlayOut"))
                fields["io"] = .num(isPlaying ? 0 : 1)
            }
            fields["cur"] = .bool(true); fields["w"] = .num(ww * progress); fields["sc"] = .bool(false)
            fields["d"] = .string(ChatHistoryLibrary.duration(Int(position.rounded())))
            if case let .record(rest)? = audio["l"], let badge = rest["badge"] { fields["badge"] = badge; fields["bi"] = rest["bi"] ?? .null }
        case "round":
            guard case let .record(rest)? = audio["l"] else { return nil }
            fields["unread"] = rest["unread"] ?? .null
            // A one-time video stays covered.
            if rest["badge"] != nil { for name in ["st", "badge", "bi"] { fields[name] = rest[name] ?? .null } }
            fields["mute"] = .bool(!isPlaying)
            if status == .loading {
                fields["d"] = rest["d"] ?? .null
            } else {
                fields["d"] = .string(ChatHistoryLibrary.duration(Int(position)))
                fields["ring"] = .num(progress)
                fields["ringForce"] = .bool(!isPlaying)
            }
        case "music":
            if status == .loading { fields["prog"] = .bool(true) } else { bars(into: &fields, audio) }
        default: return nil
        }
        return .record(LoomRecord(fields))
    }
}
