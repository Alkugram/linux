import AlkuCore
import Foundation
import TDClient

/// One voice message, round message or song of a chat.
public struct PlayerTrack: Equatable {
    public var chatId: Int64
    public var messageId: Int64
    /// messageVoiceNote, messageVideoNote or messageAudio.
    public var type: String
    public var title: String
    public var artist: String
    public var duration: Double
    public var file: TDObject?
    /// The album's picture (a TDLib `audio` with its album_cover_thumbnail and album_cover_minithumbnail).
    public var audio: TDObject?
    /// It is gone after playing: such a message is played alone.
    public var once = false

    public var id: String { "\(chatId):\(messageId)" }
    public var isMusic: Bool { type == "messageAudio" }

    public static func == (a: PlayerTrack, b: PlayerTrack) -> Bool { a.id == b.id && a.title == b.title && a.artist == b.artist && a.duration == b.duration }

    /// nil for content without sound to play. `name` is a voice's author (APSongItem: "You", the original author of a
    /// forwarded one).
    public init?(chatId: Int64, messageId: Int64, content: TDObject, name: String, strings: Strings) {
        self.chatId = chatId
        self.messageId = messageId
        type = content.type
        switch type {
        case "messageVoiceNote":
            let note = content.object("voice_note")
            title = name
            artist = strings("AudioController.voiceMessage")
            duration = Double(note?.int("duration") ?? 0)
            file = note?.object("voice")
        case "messageVideoNote":
            let note = content.object("video_note")
            title = name
            artist = strings("AudioController.videoMessage")
            duration = Double(note?.int("duration") ?? 0)
            file = note?.object("video")
        case "messageAudio":
            let song = content.object("audio")
            let named = song?.string("title") ?? "", by = song?.string("performer") ?? "", fileName = song?.string("file_name") ?? ""
            title = !named.isEmpty ? named : by.isEmpty ? "" : strings("Audio.UntitledSong")
            artist = !by.isEmpty ? by : !fileName.isEmpty ? fileName : strings("Audio.UnknownArtist")
            duration = Double(song?.int("duration") ?? 0)
            file = song?.object("audio")
            audio = song
        default: return nil
        }
    }
}

/// What plays after what (APController): the chat's songs, or its voice and round messages together, newest first as the
/// playlist shows them. In the normal order "next" is the newer one.
public final class PlayerQueue {
    public enum Order: String { case normal, reversed, random }
    public enum Repeat: String { case none, circle, one }
    public enum End: Equatable { case play, stop }

    public private(set) var tracks: [PlayerTrack] = []
    public private(set) var index = 0
    public var order = Order.normal { didSet { if order != oldValue { played = [] } } }
    public var repeats = Repeat.none
    /// Whether the chat has more of them on either side.
    public var hasEarlier = false, hasLater = false
    private var played: [String] = []
    /// Whose profile the songs are from; nil for a chat's. They keep the profile's order, the first one last here (it is the oldest
    /// to `next`), and have no messages: a track's `messageId` is its file's id below zero.
    public private(set) var profile: Int64?

    public init() {}

    public var current: PlayerTrack? { tracks.indices.contains(index) ? tracks[index] : nil }
    public var isMusic: Bool { current?.isMusic ?? false }

    public func start(_ tracks: [PlayerTrack], at id: String) {
        profile = nil
        self.tracks = tracks.sorted { $0.messageId > $1.messageId }
        index = self.tracks.firstIndex { $0.id == id } ?? 0
        played = []
        hasEarlier = false
        hasLater = false
    }

    /// A profile's songs, in its order.
    public func start(profile user: Int64, _ songs: [PlayerTrack], at id: String) {
        start([], at: id)
        profile = user
        tracks = songs.reversed()
        index = tracks.firstIndex { $0.id == id } ?? max(0, tracks.count - 1)
    }

    /// The profile's songs as they are now; what plays stays while it is among them.
    public func setProfile(_ songs: [PlayerTrack]) {
        guard profile != nil, let current, !songs.isEmpty else { return }
        tracks = songs.reversed()
        index = tracks.firstIndex { $0.id == current.id } ?? min(index, tracks.count - 1)
    }

    /// Adds what was loaded or has come since; what plays stays.
    public func merge(_ more: [PlayerTrack]) {
        guard let current, profile == nil else { return }
        var byId = Dictionary(tracks.map { ($0.messageId, $0) }, uniquingKeysWith: { $1 })
        for track in more where track.chatId == current.chatId && track.isMusic == current.isMusic && (!track.once || track.id == current.id) { byId[track.messageId] = track }
        tracks = byId.values.sorted { $0.messageId > $1.messageId }
        index = tracks.firstIndex { $0.id == current.id } ?? 0
    }

    /// Messages were deleted; true when the one that plays is among them.
    public func remove(_ ids: Set<Int64>) -> Bool {
        guard let current else { return false }
        if ids.contains(current.messageId) { return true }
        tracks.removeAll { ids.contains($0.messageId) }
        index = tracks.firstIndex { $0.id == current.id } ?? 0
        return false
    }

    /// A sent message got its lasting id.
    public func rename(_ old: Int64, to new: PlayerTrack) {
        guard let at = tracks.firstIndex(where: { $0.messageId == old && $0.chatId == new.chatId }) else { return }
        let current = at == index ? new.id : self.current?.id
        tracks[at] = new
        tracks.sort { $0.messageId > $1.messageId }
        index = tracks.firstIndex { $0.id == current } ?? 0
    }

    public func select(_ id: String) -> Bool {
        guard let at = tracks.firstIndex(where: { $0.id == id }) else { return false }
        index = at
        return true
    }

    // Songs go round at the ends; voice messages do not.
    public var nextEnabled: Bool { isMusic ? tracks.count > 1 : index > 0 }
    public var previousEnabled: Bool { isMusic ? tracks.count > 1 : index < tracks.count - 1 }

    @discardableResult
    public func next() -> Bool {
        guard nextEnabled else { return false }
        switch isMusic ? order : .normal {
        case .normal: index = index == 0 ? tracks.count - 1 : index - 1
        case .reversed: index = index == tracks.count - 1 ? 0 : index + 1
        case .random:
            let others = tracks.indices.filter { $0 != index }, fresh = others.filter { !played.contains(tracks[$0].id) }
            if fresh.isEmpty { played = [] }
            guard let pick = (fresh.isEmpty ? others : fresh).randomElement() else { return false }
            played.append(tracks[index].id)
            index = pick
        }
        return true
    }

    @discardableResult
    public func previous() -> Bool {
        guard previousEnabled else { return false }
        switch isMusic ? order : .normal {
        case .normal: index = index == tracks.count - 1 ? 0 : index + 1
        case .reversed: index = index == 0 ? tracks.count - 1 : index - 1
        case .random:
            while let last = played.popLast() { if select(last) { return true } }
            index = tracks.indices.filter { $0 != index }.randomElement() ?? index
        }
        return true
    }

    /// The track played to its end: what now.
    public func finished() -> End {
        guard current?.once != true else { return .stop }
        if isMusic, repeats == .one { return .play }
        if isMusic, repeats == .circle { next(); return .play }
        let atEnd: Bool
        switch isMusic ? order : .normal {
        case .normal: atEnd = index == 0
        case .reversed: atEnd = index == tracks.count - 1
        case .random: atEnd = played.count >= tracks.count - 1
        }
        return !atEnd && next() ? .play : .stop
    }
}
