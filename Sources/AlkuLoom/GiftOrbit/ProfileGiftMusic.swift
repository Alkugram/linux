import Foundation
import LoomUICore

/// The music of the profile's song at each frame (the Mac's ProfileGiftMusic): the gifts dance to it, and a coloured page
/// goes dark for it.
final class ProfileGiftMusic {
    let analysis = ProfileMusicLiveAnalysis(framesPerSecond: SoundPlayer.tapRate / 512)
    private let extractor = AudioFeatureExtractor(sampleRate: SoundPlayer.tapRate)
    private(set) var player: SoundPlayer?
    private var level = 0.0
    private var lastAnalysisTime: Double?
    private(set) var club = 0.0
    private(set) var lightingPulse = ProfileOrbitPulse(on: 1)
    private var clubVelocity = 0.0

    func setPlayer(_ player: SoundPlayer?) {
        guard player !== self.player else { return }
        self.player?.tap(false)
        self.player = player
        analysis.reset()
        lastAnalysisTime = nil
        player?.tap(true)
    }

    func reset() {
        setPlayer(nil)
        level = 0
        club = 0
        lightingPulse = ProfileOrbitPulse(on: 1)
        clubVelocity = 0
    }

    /// Something of it is still to be seen, so the frames go on.
    var isActive: Bool { player?.isPlaying == true || club != 0 || level > 0.001 }

    func step(dt: Double, now: Double) -> ProfileOrbitPulse {
        let playing = player?.isPlaying ?? false
        if playing, let player, let extractor {
            let frames = player.tapped { samples, time, fresh -> [AudioFeatureFrame] in
                if fresh {
                    analysis.reset()
                    extractor.reset(at: time)
                }
                return extractor.append(samples)
            }
            if let frames { analysis.append(frames) }
        }
        let music = player.flatMap { player -> ProfileMusicPulse? in
            // What is heard, but no newer than what was analysed: this player decodes just ahead of the sound.
            let position = player.position
            guard let newest = analysis.newest, position < newest + 0.25 else { return nil }
            return analysis.sample(at: min(position, newest))
        }
        return step(playing: playing, music: music, dt: dt, now: now)
    }

    func step(playing: Bool, music: ProfileMusicPulse?, dt: Double, now: Double) -> ProfileOrbitPulse {
        let target: Double = playing && music != nil ? 1 : 0
        let dt = min(max(dt, 0), 0.05)
        level += (target - level) * (1 - exp(-dt / 0.35))
        if !playing {
            lastAnalysisTime = nil
        } else if music != nil {
            lastAnalysisTime = now
        }
        let clubTarget: Double = lastAnalysisTime.map { now - $0 <= 0.25 } == true ? 1 : 0
        let omega = 2 * Double.pi / (clubTarget > 0 ? 0.9 : 0.6)
        clubVelocity += (omega * omega * (clubTarget - club) - 2 * omega * clubVelocity) * dt
        club += clubVelocity * dt
        if abs(club - clubTarget) < 0.001 && abs(clubVelocity) < 0.001 {
            club = clubTarget
            clubVelocity = 0
        }
        let lightingLevel = playing ? level : 0
        let lightingBlend = 1 - exp(-dt / 0.12)
        lightingPulse.beat += ((music?.beat ?? 0) * lightingLevel - lightingPulse.beat) * lightingBlend
        lightingPulse.bass += ((music?.bass ?? 0) * lightingLevel - lightingPulse.bass) * lightingBlend
        guard level > 0.001, let music else { return .silence }
        return ProfileOrbitPulse(on: level, beat: music.beat, bass: music.bass, energy: music.energy,
                                 recent: music.recent.map { .init(since: $0.since, accent: $0.accent) })
    }

    deinit { player?.tap(false) }
}

/// A press on the orbits: where it began, whether it became a drag, and how fast it goes (the last tenth of a second).
struct ProfileGiftDrag {
    let start: CGPoint
    var dragged = false
    private var samples: [(point: CGPoint, time: TimeInterval)]

    init(at point: CGPoint, time: TimeInterval) {
        start = point
        samples = [(point, time)]
    }

    mutating func record(_ point: CGPoint, at time: TimeInterval) -> CGSize {
        samples.append((point, time))
        samples.removeAll { time - $0.time > 0.1 }
        guard let first = samples.first, time - first.time > 0.001 else { return .zero }
        let duration = time - first.time
        return CGSize(width: (point.x - first.point.x) / duration, height: (point.y - first.point.y) / duration)
    }
}

extension CGVector {
    static let zero = CGVector(dx: 0, dy: 0)
}
