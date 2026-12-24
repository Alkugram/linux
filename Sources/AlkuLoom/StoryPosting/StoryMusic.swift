import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// The sound put under a story: a part of an audio file (the Mac's StoryCreationAudioTrack). It is mixed into the
/// story's video; a photo becomes a video as long as the part.
public struct StoryMusic: Equatable, Codable {
    public var path: String
    public var title: String
    public var performer: String
    public var duration: Double
    public var start = 0.0
    public var end: Double
    public var length: Double { max(0, end - start) }
    /// How loud it is and how loud the video's own sound is beside it, 0 to 1.5 (StoryCreationAudioTrack.volume). Left
    /// out while they are as they are: older drafts have neither.
    private var loudness: Double?
    private var ownLoudness: Double?
    public var volume: Double { get { Self.kept(loudness) } set { loudness = newValue == 1 ? nil : Self.kept(newValue) } }
    public var ownVolume: Double { get { Self.kept(ownLoudness) } set { ownLoudness = newValue == 1 ? nil : Self.kept(newValue) } }
    private static func kept(_ volume: Double?) -> Double { volume.map { $0.isFinite ? min(1.5, max(0, $0)) : 1 } ?? 1 }

    /// nil when the file has no sound that can be read. `length`: as much as the story takes.
    public init?(path: String, length: Double) {
        guard let player = SoundPlayer(path: path), player.duration >= 0.5 else { return nil }
        let file = OutgoingFile(path: path)
        self.path = path
        title = file.flatMap { $0.title.isEmpty ? nil : $0.title } ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        performer = file?.performer ?? ""
        duration = player.duration
        end = min(player.duration, max(0.5, length))
    }
}

/// The window that chooses which part of the file is heard.
public final class StoryMusicPage {
    private let editors: PhotoEditors, strings: Strings
    private let strip = VideoTrimTimeline(id: "music")
    private let limit: Double
    /// The video under it has a sound of its own, which stays.
    private let own: Bool
    public private(set) var music: StoryMusic
    private let player: SoundPlayer?
    private var clock: Timer?
    public private(set) weak var modal: Modal?

    /// `limit`: how long the part may be.
    public init(_ music: StoryMusic, limit: Double, own: Bool = false, editors: PhotoEditors, strings: Strings) {
        self.music = music
        self.own = own
        self.limit = max(0.5, limit)
        self.editors = editors
        self.strings = strings
        player = SoundPlayer(path: music.path)
        player?.setVolume(music.volume.squareRoot())
        if music.length > self.limit { self.music.end = music.start + self.limit }
    }

    public func open(_ done: @escaping (StoryMusic?) -> Void) {
        strip.limit(least: min(1, music.duration, limit), most: limit)
        strip.update(duration: music.duration, trimStart: music.start, trimEnd: music.end, position: music.start)
        strip.onTrim = { [weak self] start, end, isRight in self?.trim(start, end, isRight) }
        strip.onEndTrimming = { [weak self] in self?.play() }
        strip.onSeek = { [weak self] in self?.player?.seek($0) }
        strip.onEndSeeking = { [weak self] in self?.resume() }
        editors.coverTrims = strip
        modal = editors.modals.open("alkugram.story.music", title: strings("StoryCreationController.EditAudio"), button: strings("Modal.Done"),
                                    libraries: ["videoTrim"], implement: { [strip] in strip.install(into: $0) }) { [self] value in
            clock?.invalidate()
            player?.pause()
            done(value?.isTruthy == true ? music : nil)
        }
        modal?.onPrimary = { [weak self] in self?.modal?.finish(.bool(true)); return true }
        modal?.onEmit = { [weak self] name, args in
            switch name {
            case "play": self?.toggle()
            case "loudness": if args.count > 1, let to = args[1].asDouble { self?.setVolume(to, own: args[0].asString == "own") }
            default: break
            }
        }
        publish()
        modal?.view.updateNow()
        clock = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] timer in if let self { self.tick() } else { timer.invalidate() } }
        play()
    }

    /// What the handles did; a handle that reaches the limit takes the other along.
    func trim(_ start: Double, _ end: Double, _ isRight: Bool) {
        (music.start, music.end) = isRight ? (max(start, end - limit), end) : (start, min(end, start + limit))
        player?.seek(isRight ? max(music.start, music.end - 1) : music.start)
        publish()
    }

    /// The video's own sound is not heard in this window; the composer plays both.
    func setVolume(_ volume: Double, own: Bool = false) {
        if own { music.ownVolume = volume } else { music.volume = volume; player?.setVolume(music.volume.squareRoot()) }
        publish()
    }

    private func play() { player?.seek(music.start); resume() }
    private func resume() {
        player?.play()
        strip.play(from: player?.position ?? music.start)
        publish()
    }

    func toggle() {
        guard let player else { return }
        if player.isPlaying { player.pause(); strip.setPosition(player.position); publish() } else { resume() }
    }

    private func tick() {
        guard let player, player.isPlaying || player.ended else { return }
        if player.ended || player.position >= music.end - 0.03 { play() }
    }

    private func publish() {
        modal?.view.runtime.set("s", .record(["title": .string(music.title), "performer": .string(music.performer), "playing": .bool(player?.isPlaying == true), "volume": .double(music.volume), "own": own ? .double(music.ownVolume) : .null,
                                              "length": .string(ChatHistoryLibrary.duration(Int(music.length.rounded())))]))
    }
}
