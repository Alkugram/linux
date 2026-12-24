import Foundation
import LoomCore

/// What stands under the name in the bar once the shared media are pinned there: how many the chosen tab has, instead of
/// the person's status (the Mac's ProfileSubtitleTransition, with its numbers).
struct ProfileSubtitleTransition {
    struct Frame: Equatable {
        let showsPane: Bool
        let opacity: CGFloat
        let offsetY: CGFloat
    }

    private static let duration = 0.24
    private var showsPane = false
    private var animation: (from: CGFloat, start: TimeInterval)?

    mutating func update(distanceToPin: CGFloat?, at time: TimeInterval, animated: Bool) {
        let target = distanceToPin.map { showsPane ? $0 < 4 : $0 <= 0 } ?? false
        if !animated || distanceToPin == nil {
            showsPane = target
            animation = nil
        } else if target != showsPane {
            let current = progress(at: time)
            showsPane = target
            animation = current == (target ? 1 : 0) ? nil : (current, time)
        } else if !isAnimating(at: time) {
            animation = nil
        }
    }

    func isAnimating(at time: TimeInterval) -> Bool {
        return animation.map { time - $0.start < Self.duration } ?? false
    }

    func frame(at time: TimeInterval, sameText: Bool) -> Frame {
        let progress = progress(at: time)
        if sameText {
            return Frame(showsPane: progress >= 0.5, opacity: 1, offsetY: 0)
        }
        let showsPane = progress > 0.5
        return Frame(showsPane: showsPane, opacity: abs(2 * progress - 1), offsetY: showsPane ? (1 - progress) * 5 : 0)
    }

    private func progress(at time: TimeInterval) -> CGFloat {
        let target: CGFloat = showsPane ? 1 : 0
        guard let animation, isAnimating(at: time) else { return target }
        let elapsed = max(0, time - animation.start) / Self.duration
        return animation.from + (target - animation.from) * CGFloat(Self.easeInOut(elapsed))
    }

    private static func easeInOut(_ t: Double) -> Double {
        guard t > 0, t < 1 else { return min(1, max(0, t)) }
        var low = 0.0, high = 1.0
        func bezier(_ s: Double, _ a: Double, _ b: Double) -> Double { 3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s }
        for _ in 0..<20 { let mid = (low + high) / 2; if bezier(mid, 0.42, 0.58) < t { low = mid } else { high = mid } }
        return bezier((low + high) / 2, 0, 1)
    }
}

extension ProfileLibrary {
    /// The tab's count as the header has it now, and the text that slides out for it (0.4 s, HeaderIdentity's keyframes).
    struct Subtitle: Equatable {
        var text: String?
        var opacity = 1.0, offset = 0.0
        var old: String?, direction = 1.0, serial = 0
    }

    /// peerMediaCounterText; a group's members have the group's own status.
    var tabStatus: String? {
        func count(_ key: String, _ n: Int) -> String { strings.plural("SharedMedia." + key, n, separated: true) }
        switch tab {
        case "": return nil
        case "media": return count("MediaCount", counts[tab] ?? 0)
        case "files": return count("FileCount", counts[tab] ?? 0)
        case "links": return count("LinkCount", counts[tab] ?? 0)
        case "music": return count("MusicCount", counts[tab] ?? 0)
        case "voice": return count("VoiceCount", counts[tab] ?? 0)
        case "gifs": return count("GifCount", counts[tab] ?? 0)
        case ProfileModel.storiesTab.id: return count(kind == .bot ? "BotPreviewCount" : "StoryCount", stories.count)
        case ProfileModel.commonTab.id: return count("CommonGroupsCount", max(commonGroups.count, Int(fullInfo?.int("group_in_common_count") ?? 0)))
        case ProfileModel.similarTab.id: return count("SimilarCount", max(similarTotal, similar.count))
        case ProfileModel.similarBotsTab.id: return count("SimilarBotsCount", max(similarTotal, similar.count))
        case ProfileModel.giftsTab.id: return count("StarGifts", Int(fullInfo?.int("gift_count") ?? 0))
        default: return who().status
        }
    }
}
