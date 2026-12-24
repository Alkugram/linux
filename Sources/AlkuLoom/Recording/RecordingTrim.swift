import Foundation

/// Where the trim handles, the waveform and the play pill of a paused recording are (RecordingTrimGeometry).
public enum RecordingTrim {
    static let handle = 16.0, minTrimWidth = 56.0
    /// Recordings of two seconds or more can be trimmed.
    public static let trimmable = 2.0

    static func snap(_ value: Double, _ scale: Double) -> Double { (value * scale).rounded(.down) / scale }
    static func track(_ width: Double) -> Double { max(0, width - handle * 2) }

    static func shortest(duration: Double, width: Double) -> Double {
        guard duration > 0, track(width) > 0 else { return duration }
        return min(duration, max(1, minTrimWidth / track(width) * duration))
    }

    static func x(_ value: Double, duration: Double, width: Double, scale: Double) -> Double {
        duration > 0 ? snap(track(width) * min(1, max(0, value / duration)), scale) : 0
    }

    /// The time at a point of the bar, within the kept part.
    public static func value(at x: Double, trim: Range<Double>, duration: Double, width: Double) -> Double {
        guard track(width) > 0 else { return trim.lowerBound }
        return min(trim.upperBound, max(trim.lowerBound, (x - handle) / track(width) * duration))
    }

    /// The kept part with one end moved by `dx` points from where the drag began.
    public static func dragged(_ trim: Range<Double>, dx: Double, isEnd: Bool, duration: Double, width: Double) -> Range<Double> {
        guard duration > 0, track(width) > 0, dx.isFinite else { return trim }
        let delta = dx / track(width) * duration
        let least = min(shortest(duration: duration, width: width), trim.upperBound - trim.lowerBound)
        if isEnd { return trim.lowerBound..<min(duration, max(trim.lowerBound + least, trim.upperBound + delta)) }
        return max(0, min(trim.upperBound - least, trim.lowerBound + delta))..<trim.upperBound
    }

    struct Frames: Equatable {
        var left, right, played, gap, gripY: Double
        /// The kept part of the waveform, from the waveform's left.
        var kept: Range<Double>
    }

    static func frames(width: Double, height: Double, trim: Range<Double>, position: Double, duration: Double, scale: Double) -> Frames {
        let left = x(trim.lowerBound, duration: duration, width: width, scale: scale)
        let right = handle + max(left, x(trim.upperBound, duration: duration, width: width, scale: scale))
        return Frames(left: left, right: right, played: handle + x(position, duration: duration, width: width, scale: scale), gap: max(0, right - left - handle),
                      gripY: snap((height - 12) / 2, scale), kept: left..<max(left, right - handle))
    }

    struct Pill: Equatable {
        var x, y, width, iconX, textX: Double
        var collapsed, hidden: Bool
    }

    static func pill(gap: Double, left: Double, height: Double, text: Double, video: Bool, scale: Double) -> Pill {
        let content = 12 + 4 + text, expanded = max(63, content + 12)
        let collapsed = gap < expanded + 7
        let width = collapsed ? 27 : expanded
        let iconX = snap((width - (collapsed ? 12 : content)) / 2, scale)
        return Pill(x: left + snap((gap - width) / 2, scale), y: snap((height - 22) / 2, scale), width: width, iconX: iconX, textX: iconX + 16,
                    collapsed: collapsed, hidden: video || gap < 27)
    }

    static func durationText(position: Double, trim: Range<Double>, playing: Bool) -> String {
        ChatHistoryLibrary.duration(Int(playing ? max(0, position - trim.lowerBound).rounded(.down) : max(0, trim.upperBound - trim.lowerBound).rounded()))
    }
}
