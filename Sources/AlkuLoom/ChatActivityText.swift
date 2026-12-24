import AlkuCore
import Foundation
import LoomCore
import LoomUI
import LoomUICore

/// "typing…", "Ann is recording voice", "Ann and 2 others are typing": what the header and the chat list say about a
/// chat's activities, as the Mac's ChatActivityPresentation.resolve.
public struct ChatActivityText: Equatable {
    /// ChatActivityAnimation's cases, by raw value (the chat list document's `kind`).
    public enum Animation: Int { case typing = 1, uploading, recording, sticker }

    public var animation: Animation
    public var text: String

    static func kind(_ action: String) -> (animation: Animation, key: String) {
        switch action {
        case "chatActionRecordingVoiceNote": return (.recording, "RecordingAudio")
        case "chatActionUploadingVoiceNote", "chatActionUploadingDocument": return (.uploading, "SendingFile")
        case "chatActionRecordingVideo", "chatActionRecordingVideoNote": return (.recording, "RecordingVideo")
        case "chatActionUploadingVideo", "chatActionUploadingVideoNote": return (.uploading, "SendingVideo")
        case "chatActionUploadingPhoto": return (.uploading, "SendingPhoto")
        case "chatActionChoosingSticker": return (.sticker, "ChoosingSticker")
        case "chatActionWatchingAnimations": return (.sticker, "EnjoyingAnimations")
        case "chatActionStartPlayingGame": return (.typing, "PlayingGame")
        default: return (.typing, "TypingText")
        }
    }

    /// Nil when nobody does anything. `name(id, compact)` is a person's name, the first name alone when compact.
    public static func resolve(_ activities: [ChatActivities.Activity], isPrivate: Bool, strings: Strings, name: (Int64, Bool) -> String) -> ChatActivityText? {
        guard let first = activities.first else { return nil }
        let (animation, key) = kind(first.action)
        func fill(_ key: String, _ args: [String]) -> String {
            var text = strings(key)
            for (index, arg) in args.enumerated() {
                for token in ["%\(index + 1)$@", "%\(index + 1)$d"] where text.contains(token) { text = text.replacingOccurrences(of: token, with: arg) }
                if let range = [text.range(of: "%@"), text.range(of: "%d")].compactMap({ $0 }).min(by: { $0.lowerBound < $1.lowerBound }) {
                    text.replaceSubrange(range, with: arg)
                }
            }
            return text
        }
        guard activities.count > 1 else {
            if isPrivate { return ChatActivityText(animation: animation, text: fill("Peer.Activity.User." + key, [first.emoji])) }
            return ChatActivityText(animation: animation, text: fill("Peer.Activity.Chat." + key, [name(first.senderId, true), first.emoji]))
        }
        // Several people doing the same thing, other than typing, are named by it; anything else is typing.
        let same = key != "TypingText" && activities.allSatisfy { $0.action == first.action }
        if !same, activities.count == 2 {
            return ChatActivityText(animation: .typing, text: activities.map { name($0.senderId, true) }.joined(separator: ", "))
        }
        let multi = same && key != "EnjoyingAnimations" ? key : "TypingText"
        return ChatActivityText(animation: multi == "TypingText" ? .typing : animation,
                                text: fill("Peer.Activity.Chat.Multi.\(multi)1", [name(first.senderId, false), "\(activities.count - 1)"]))
    }
}

/// The small moving picture before the text, drawn by the numbers of the Mac's ChatActivityGeometry (20 points high,
/// y down here).
enum ActivityGeometry {
    static let height: CGFloat = 20

    static func size(_ animation: ChatActivityText.Animation) -> CGSize { CGSize(width: animation == .sticker ? 24 : 26, height: height) }
    /// Where the picture sits against the text's line.
    static func top(_ animation: ChatActivityText.Animation) -> CGFloat { animation == .sticker ? -1 : -4 }
    static func duration(_ animation: ChatActivityText.Animation) -> Double {
        switch animation {
        case .typing, .recording: return 0.7
        case .uploading: return 1.75
        case .sticker: return 2
        }
    }

    /// Three dots growing one after another: centre x, diameter, opacity. They stand at y 13.
    static func dots(_ t: CGFloat) -> [(x: CGFloat, d: CGFloat, alpha: CGFloat)] {
        [CGFloat(0.4), 0.2, 0].enumerated().map { index, shift in
            var v = t + shift
            if v > 1 { v -= floor(v) }
            let r: CGFloat = v < 0.4 ? 3.5 + 4.5 * v / 0.4 : v < 0.8 ? 8 - 4.5 * (v - 0.4) / 0.4 : 3.5
            let grown = (max(3.5, r) - 3.5) / 4.5 * 1.5
            return (5 + 6 * CGFloat(index), 3.5 + grown, 0.75 + 0.25 * grown)
        }
    }

    /// Three arcs moving away from (4, 13): radius, opacity. They span 18° either way.
    static let arcCenter = CGPoint(x: 4, y: 13)
    static let arcAngle = CGFloat(18 * Double.pi / 180)
    static func arcs(_ t: CGFloat) -> [(r: CGFloat, alpha: CGFloat)] {
        let value = t * 5
        return (0..<3).map { index in
            let r = value + 5 * CGFloat(index), a = r / 15
            return (r, index == 0 ? 1 - pow(cos(a * .pi / 2), 50) : 1 - pow(cos(a * .pi), 10))
        }
    }

    /// The upload's track and the bar running through it.
    static let track = CGRect(x: 7, y: 11, width: 13, height: 5)
    static func bar(_ t: CGFloat) -> CGRect { CGRect(x: track.minX - track.width + track.width * 2 * t, y: track.minY, width: track.width, height: track.height) }

    /// Two eyes looking about and blinking.
    static func eyes(_ t: CGFloat) -> (leftEye: CGRect, leftPupil: CGRect, rightEye: CGRect, rightPupil: CGRect) {
        var lid = t * 4
        if lid > 3 { lid = 4 - lid } else if lid > 2 { lid = (lid - 2) * (lid - 2) } else if lid > 1 { lid = 2 - lid } else { lid *= lid }
        var look = t * 4
        if look > 2 { look = 3 - look }
        look = min(1, max(0, look))
        look *= look
        let position = t * 2 > 1 ? 2 - t * 2 : t * 2
        let eyeHeight = 11 - 2 * lid, shift = -1 + position * 2, gaze = (-1 + look * 2) * 6 / 4
        func eye(_ x: CGFloat) -> CGRect { CGRect(x: x - 3, y: 10 - eyeHeight / 2, width: 6, height: eyeHeight) }
        func pupil(_ x: CGFloat) -> CGRect { CGRect(x: x - 2 + gaze, y: 8, width: 4, height: 4) }
        let left = 12 - 6 - 1 + shift, right = 12 + 1 + shift
        return (eye(left), pupil(left), eye(right), pupil(right))
    }
}

/// `chat.header.title.parts.loom`'s record for ChatTitleActivity (ChatHeaderActivityLoom.value).
enum ChatTitleActivityRecord {
    static let off: Value = .record(["on": .bool(false), "kind": .string("")])

    private static func list(_ values: [CGFloat]) -> Value { .list(values.map { .double(Double($0)) }) }
    private static func samples(_ count: Int) -> [CGFloat] { (0..<count).map { CGFloat($0) / CGFloat(count) } }

    static func value(_ activity: ChatActivityText, color: String, textWidth: CGFloat) -> Value {
        let size = ActivityGeometry.size(activity.animation)
        var fields: [String: Value] = [
            "on": .bool(true), "text": .string(activity.text), "color": .string(color), "shape": .string(color),
            "iw": .num(size.width), "ih": .num(size.height), "iy": .num(ActivityGeometry.top(activity.animation)),
            "w": .num(textWidth + size.width), "h": .num(16), "d": .double(ActivityGeometry.duration(activity.animation)),
        ]
        switch activity.animation {
        case .typing:
            let frames = samples(42).map(ActivityGeometry.dots)
            fields["kind"] = .string("typing")
            fields["dots"] = .list((0..<3).map { i in
                .record(["k": .string("\(i)"), "x": .num(frames[0][i].x - 2.5), "y": .num(13 - 2.5),
                         "s": list(frames.map { $0[i].d / 5 }), "o": list(frames.map { $0[i].alpha })])
            })
        case .recording:
            let frames = samples(42).map(ActivityGeometry.arcs), center = ActivityGeometry.arcCenter
            let c = cos(ActivityGeometry.arcAngle), s = sin(ActivityGeometry.arcAngle)
            fields["kind"] = .string("recording")
            fields["arcs"] = .list((0..<3).map { i in
                let radii = frames.map { $0[i].r }, side = 2 * (radii.max() ?? 0) + 3
                return .record([
                    "k": .string("\(i)"), "size": .num(side), "x": .num(center.x - side / 2), "y": .num(center.y - side / 2),
                    "w": list(radii.map { 2 * $0 + 3 }), "capX": .num(center.x - 1.5), "capY": .num(center.y - 1.5),
                    "cx": list(radii.map { $0 * c }), "cu": list(radii.map { -$0 * s }), "cd": list(radii.map { $0 * s }),
                    "o": list(frames.map { $0[i].alpha }),
                ])
            })
        case .uploading:
            let track = ActivityGeometry.track, first = ActivityGeometry.bar(0), last = ActivityGeometry.bar(104 / 105)
            fields["kind"] = .string("uploading")
            fields["base"] = .string("#00000000")
            fields["overlay"] = .string(String(color.prefix(7)) + "4d")
            fields["track"] = .record(["x": .num(track.minX), "y": .num(track.minY), "w": .num(track.width), "h": .num(track.height)])
            fields["bar"] = .record(["x": .num(first.minX), "y": .num(track.minY), "w": .num(track.width), "h": .num(track.height),
                                     "xs": list([0, last.minX - first.minX])])
        case .sticker:
            let keys: [CGFloat] = [0, 0.25, 0.5, 0.75, 119 / 120], frames = keys.map(ActivityGeometry.eyes), rest = ActivityGeometry.eyes(0.25)
            fields["kind"] = .string("sticker")
            fields["t"] = list(keys.map { min(1, $0 * 120 / 119) })
            fields["left"] = .num(rest.leftEye.midX)
            fields["right"] = .num(rest.rightEye.midX)
            fields["ox"] = list(frames.map { $0.leftEye.midX - rest.leftEye.midX })
            fields["eo"] = list(frames.map { ($0.leftEye.height + 1) / 7 })
            fields["ei"] = list(frames.map { ($0.leftEye.height - 1) / 10 })
            fields["px"] = list(frames.map { $0.leftPupil.midX - $0.leftEye.midX })
        }
        return .record(LoomRecord(fields))
    }
}

/// The chat list row's `Media("chatlist-activity:…")` slot (ChatListActivityLayer on the Mac): the same pictures drawn
/// as shapes, moving while the row is on screen.
public final class ChatListActivityLayer: LoomHostedLayer {
    public static let prefix = "chatlist-activity:"
    public let layer = LoomCALayer()
    private var shapes: [LoomCoreShapeLayer] = []
    private var animation: ChatActivityText.Animation?
    private var color: LoomCGColor?
    private var colorHex = ""
    private var last: CFTimeInterval = 0
    let colors: (_ selected: Bool) -> RGBAColor

    public struct RGBAColor {
        public var r, g, b, a: Double
        public init(r: Double, g: Double, b: Double, a: Double) { self.r = r; self.g = g; self.b = b; self.a = a }
    }

    public init(colors: @escaping (_ selected: Bool) -> RGBAColor) { self.colors = colors }

    deinit { MediaClock.shared.remove(self) }

    public var playsMedia: Bool { true }

    public func setPlayable(_ playable: Bool) {
        if playable { MediaClock.shared.add(self, quiet: true) { [weak self] now in self?.tick(now) } } else { MediaClock.shared.remove(self) }
    }

    public func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        guard let animation = ChatActivityText.Animation(rawValue: Int(element.style.value)) else { return }
        let c = colors(element.style.image.hasSuffix(":1"))
        let hex = "\(c)"
        guard animation != self.animation || hex != colorHex else { return }
        self.animation = animation
        colorHex = hex
        color = LoomCGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        for shape in shapes { shape.removeFromSuperlayer() }
        shapes = (0..<(animation == .uploading ? 2 : animation == .sticker ? 4 : 3)).map { _ in
            let shape = LoomCoreShapeLayer()
            shape.contentsScale = scale
            layer.addSublayer(shape)
            return shape
        }
        draw(0)
    }

    private func tick(_ now: CFTimeInterval) {
        guard let animation, now - last >= MediaClock.shared.markInterval else { return }
        last = now
        let d = ActivityGeometry.duration(animation)
        LoomTransaction.begin()
        LoomTransaction.setDisableActions(true)
        draw(CGFloat(now.truncatingRemainder(dividingBy: d) / d))
        LoomTransaction.commit()
        MediaClock.shared.changed()
    }

    private func draw(_ t: CGFloat) {
        guard let animation, let color else { return }
        func fill(_ shape: LoomCoreShapeLayer, _ path: LoomCGPath, _ alpha: CGFloat) {
            shape.path = path
            shape.fillColor = color
            shape.opacity = Float(alpha)
        }
        switch animation {
        case .typing:
            for (shape, dot) in zip(shapes, ActivityGeometry.dots(t)) {
                fill(shape, LoomCGPath(ellipseIn: CGRect(x: dot.x - dot.d / 2, y: 13 - dot.d / 2, width: dot.d, height: dot.d), transform: nil), dot.alpha)
            }
        case .recording:
            for (shape, arc) in zip(shapes, ActivityGeometry.arcs(t)) {
                let path = LoomCGMutablePath()
                path.addArc(center: ActivityGeometry.arcCenter, radius: max(0.01, arc.r), startAngle: -ActivityGeometry.arcAngle, endAngle: ActivityGeometry.arcAngle, clockwise: false)
                shape.path = path
                shape.fillColor = nil
                shape.strokeColor = color
                shape.lineWidth = 3
                shape.lineCap = .round
                shape.opacity = Float(arc.alpha)
            }
        case .uploading:
            let track = ActivityGeometry.track
            fill(shapes[0], LoomCGPath(roundedRect: track, cornerWidth: 2, cornerHeight: 2, transform: nil), 0.3)
            let bar = ActivityGeometry.bar(t).intersection(track)
            fill(shapes[1], bar.isNull || bar.width < 0.5 ? LoomCGMutablePath() : LoomCGPath(roundedRect: bar, cornerWidth: min(2, bar.width / 2), cornerHeight: 2, transform: nil), 1)
        case .sticker:
            let eyes = ActivityGeometry.eyes(t)
            for (shape, rect) in [(shapes[0], eyes.leftEye), (shapes[1], eyes.rightEye)] {
                shape.path = LoomCGPath(ellipseIn: rect, transform: nil)
                shape.fillColor = nil
                shape.strokeColor = color
                shape.lineWidth = 1
            }
            for (shape, rect) in [(shapes[2], eyes.leftPupil), (shapes[3], eyes.rightPupil)] { fill(shape, LoomCGPath(ellipseIn: rect, transform: nil), 1) }
        }
    }
}
