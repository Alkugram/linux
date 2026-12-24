import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// What the Mac's recording documents show for a RecordingController: chat.input.recording.panel (the bar in the
/// composer: the timer, or the paused recording with its trim handles), chat.input.recording.overlay (the circle, the
/// lock, pause and view once over it) and recorder.video (the round picture). Geometry: ChatInputRecordingLayout,
/// ChatInputRecordingFloatingLayout, RecordingTrimGeometry.
public final class RecordingUI {
    public let controller: RecordingController
    let strings: Strings
    let palette: () -> Palette
    let scale: Double

    /// The next recording's kind: a click on the button switches it (FastSettings.recordingState).
    public var mode = RecordingController.Kind.voice
    /// The window's size, and the chat's frame in it (points from the top left).
    public var window = CGSize.zero
    public var chat = CGRect.zero
    /// Whether the pointer that holds the button is over the circle; letting go elsewhere cancels.
    public var pointerInside = true
    /// How far the held pointer went up.
    public var drag = 0.0
    /// Over a story: the circle follows the pointer all the way, and there are no round buttons and no trimming.
    public var plain = false
    /// View once is offered (private chats).
    public var canOnce = false

    public static let lockDistance = 110.0
    public var lockness: Double { controller.locked ? 1 : max(0, min(1, drag / Self.lockDistance)) }
    public var blobColor: RGBA { palette()[pointerInside || controller.locked ? "accent" : "redUI"] }

    /// Asked by the documents.
    public var onDelete: (() -> Void)?
    public var onPause: (() -> Void)?
    /// The pointer's x in the panel, for a click or drag on the waveform.
    public var pointerX: (() -> Double)?
    private var trimAtDrag: (isEnd: Bool, range: Range<Double>)?
    private var appear = 0
    private var wasPaused = false
    private var deleteAppear = 0

    private var statusEmitters: [UUID: (Value) -> Void] = [:], durationEmitters: [UUID: (Value) -> Void] = [:]
    private var revision = 0, lastStatus = ""

    public init(controller: RecordingController, strings: Strings, palette: @escaping () -> Palette, scale: Double) {
        self.controller = controller
        self.strings = strings
        self.palette = palette
        self.scale = scale
    }

    // MARK: Libraries

    public func install(into libraries: LoomLibraries) {
        libraries.implementAction("chatInputRecording.delete") { [weak self] _, _ in self?.onDelete?() }
        libraries.implementAction("chatInputRecording.play") { [weak self] _, _ in self?.controller.togglePreview() }
        libraries.implementAction("chatInputRecording.seek") { [weak self] _, _ in
            guard let self, let x = self.pointerX?(), let trim = self.layout().trim else { return }
            self.controller.seek(to: RecordingTrim.value(at: x - Double(trim.minX), trim: self.controller.trim, duration: self.controller.duration, width: Double(trim.width)))
        }
        libraries.implementAction("chatInputRecording.trimCommit") { [weak self] _, _ in
            guard let self else { return }
            self.trimAtDrag = nil
            self.controller.setTrim(self.controller.trim, applied: true)
        }
        libraries.implementAction("chatInputRecording.trimDrag") { [weak self] args, _ in
            guard let self, args.count >= 3, let trim = self.layout().trim else { return }
            self.dragTrim(isEnd: args[0].isTruthy, dx: args[1].asDouble ?? 0, ended: args[2].isTruthy, width: Double(trim.width))
        }
        libraries.implementAction("chatInputRecording.round") { [weak self] args, _ in
            switch args.first?.asString {
            case "pause": self?.onPause?()
            case "once": self?.controller.once.toggle()
            default: break
            }
        }
        libraries.implementAction("chatInputRecording.menu") { _, _ in }
        libraries.implementSource("videoRecorder.status") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.statusEmitters[id] = emit
            emit(self.status())
            return { [weak self] in self?.statusEmitters[id] = nil }
        }
        libraries.implementSource("videoRecorder.duration") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.durationEmitters[id] = emit
            emit(.double(self.controller.duration))
            return { [weak self] in self?.durationEmitters[id] = nil }
        }
        libraries.implementSource("videoRecorder.previewCommands") { _, _, _ in {} }
        // The controller itself runs the capture; the document only tells what to draw.
        for name in ["start", "showLive", "showPaused", "showFinished", "seekPreview", "saveThumbnail", "stopCapture", "fail", "cancel", "submitAtLimit"] {
            libraries.implementAction("videoRecorder." + name) { _, _ in }
        }
    }

    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        switch element.style.image {
        case "recording:blob": return RecordingBlobLayer(ui: self)
        case "storyRecording:blob": return RecordingBlobLayer(ui: self)
        case "recording:lock:idle": return RecordingLockLayer(idle: true, ui: self)
        case "recording:lock:locking": return RecordingLockLayer(idle: false, ui: self)
        case "videoRecorder:preview": return RecordingPreviewLayer(ui: self)
        default: return nil
        }
    }

    /// `recording:pause`, `recording:play`, `recording:pauseSmall` and `videoRecorder:shadow`, which the Mac draws in code.
    public func image(_ name: String) -> LoomCGImage? {
        switch name {
        case "recording:pause": return bars(size: 30, width: 4.5, height: 14, step: 7.5, radius: 1.5, color: palette()["text"])
        case "recording:pauseSmall": return bars(size: 12, width: 4, height: 10, step: 6, radius: 0, color: palette()["text"].withAlpha(0.7))
        case "recording:play":
            let color = palette()["text"].withAlpha(0.7)
            return draw(12) { x, y in x >= 1 && x <= 11 && abs(y - 6) <= (11 - x) * 0.6 ? color : nil }
        case "videoRecorder:shadow":
            let n = Int(300 * scale)
            var pixels = [UInt8](repeating: 0, count: n * n * 4)
            for y in 0..<n {
                for x in 0..<n {
                    let dx = (Double(x) + 0.5) / scale - 150, dy = (Double(y) + 0.5) / scale - 150
                    let out = (dx * dx + dy * dy).squareRoot() - 132
                    guard out < 18 else { continue }
                    let t = max(0, 1 - max(0, out) / 18)
                    pixels[(y * n + x) * 4 + 3] = UInt8(0.25 * t * t * 255)
                }
            }
            return LoomCGImage.bgra(pixels, width: n, height: n)
        default: return nil
        }
    }

    private func bars(size: Double, width: Double, height: Double, step: Double, radius: Double, color: RGBA) -> LoomCGImage? {
        let x0 = (size - step - width) / 2, y0 = (size - height) / 2
        return draw(size) { x, y in
            for left in [x0, x0 + step] where x >= left && x <= left + width && y >= y0 && y <= y0 + height {
                let dx = max(0, left + radius - x, x - left - width + radius), dy = max(0, y0 + radius - y, y - y0 - height + radius)
                if dx * dx + dy * dy <= radius * radius || dx == 0 || dy == 0 { return color }
            }
            return nil
        }
    }

    /// A small shape, smoothed by 4 × 4 samples a pixel.
    private func draw(_ size: Double, _ color: (Double, Double) -> RGBA?) -> LoomCGImage? { draw(width: size, height: size, color) }

    func draw(width: Double, height: Double, _ color: (Double, Double) -> RGBA?) -> LoomCGImage? {
        let n = Int(width * scale), rows = Int(height * scale)
        var pixels = [UInt8](repeating: 0, count: n * rows * 4)
        for y in 0..<rows {
            for x in 0..<n {
                var sum = (0.0, 0.0, 0.0, 0.0)
                for i in 0..<16 {
                    guard let c = color((Double(x) + (Double(i % 4) + 0.5) / 4) / scale, (Double(y) + (Double(i / 4) + 0.5) / 4) / scale) else { continue }
                    sum = (sum.0 + c.b * c.a, sum.1 + c.g * c.a, sum.2 + c.r * c.a, sum.3 + c.a)
                }
                let at = (y * n + x) * 4
                pixels[at] = UInt8(sum.0 / 16 * 255); pixels[at + 1] = UInt8(sum.1 / 16 * 255); pixels[at + 2] = UInt8(sum.2 / 16 * 255); pixels[at + 3] = UInt8(sum.3 / 16 * 255)
            }
        }
        return LoomCGImage.bgra(pixels, width: n, height: rows)
    }

    // MARK: Geometry

    /// The button's centre in the window.
    public var centre: CGPoint { CGPoint(x: chat.maxX - 32, y: chat.maxY - 32) }
    /// The bar's row in the window: 40 high, 12 above the bottom.
    public var panelFrame: CGRect { CGRect(x: chat.minX, y: chat.maxY - 52, width: chat.width, height: 40) }
    private var lift: Double { controller.locked ? 0 : max(0, drag) * (plain ? 1 : 0.3) }
    public var circle: CGRect { CGRect(x: centre.x - 50, y: centre.y - 50 - CGFloat(lift), width: 100, height: 100) }

    /// Whether a click at a point of the window sends (ChatInputRecordingFloatingLayout.containsSendPoint).
    public func sends(at point: CGPoint) -> Bool {
        if controller.phase == .paused, !plain { return hypot(point.x - centre.x, point.y - centre.y) <= 20 }
        return circle.contains(point)
    }

    /// Whether a point is on the bar or on one of the controls, which take their own clicks.
    public func controls(at point: CGPoint) -> Bool {
        !plain && (panelFrame.contains(point) || onRound(point))
    }

    func onRound(_ point: CGPoint) -> Bool { !plain && rounds().contains { $0.id != "lock" && $0.frame.contains(point) } }

    func layout() -> (delete: CGRect?, bar: CGRect, trim: CGRect?) {
        let paused = controller.phase == .paused
        let left: CGFloat = paused ? 12 + 40 + 10 : 12
        let bar = CGRect(x: left, y: 0, width: max(0, chat.width - 62 - left), height: 40)
        return (paused ? CGRect(x: 12, y: 0, width: 40, height: 40) : nil, bar, paused ? bar.insetBy(dx: 3, dy: 3) : nil)
    }

    private func rounds() -> [(id: String, frame: CGRect)] {
        guard controller.isActive else { return [] }
        var y = centre.y - 40 - CGFloat(lift)
        var result: [(String, CGRect)] = []
        func add(_ id: String, _ height: CGFloat) {
            result.append((id, CGRect(x: centre.x - 20, y: y - height, width: 40, height: height)))
            y -= height + 10
        }
        if !controller.locked { add("lock", 50 - 10 * CGFloat(lockness)) } else {
            add("pause", 40)
            if canOnce { add("once", 40) }
        }
        return result
    }

    /// The middle of one of the controls, for the demo's clicks: send, pause, once, delete, play, trimStart, trimEnd, outside, menu.
    public func place(_ id: String) -> CGPoint? {
        func middle(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
        let layout = layout(), bar = panelFrame
        switch id {
        case "send", "menu": return centre
        case "outside": return CGPoint(x: chat.midX, y: chat.minY + 200)
        case "delete": return layout.delete.map { middle($0.offsetBy(dx: bar.minX, dy: bar.minY)) }
        case "play", "trimStart", "trimEnd":
            guard let trim = layout.trim else { return nil }
            let g = trimFrames(trim), x = id == "play" ? g.left + 16 + g.gap / 2 : (id == "trimEnd" ? g.right : g.left) + 8
            return CGPoint(x: bar.minX + trim.minX + CGFloat(x), y: bar.midY)
        default: return rounds().first { $0.id == id }.map { middle($0.frame) }
        }
    }

    // MARK: Records

    static let font = LoomShapedFont.systemFont(ofSize: 13)
    static let pillFont = LoomShapedFont.systemFont(ofSize: 13, weight: .semibold)

    public static func timer(_ seconds: Double) -> String {
        let centis = Int(max(0, seconds) * 100), s = centis / 100
        let head = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
        return head + String(format: ",%02d", centis % 100)
    }

    public var timer: String { Self.timer(controller.duration) }

    /// `rec` of the composer's document: the glass under the bar, the button's glyph.
    public func composer() -> Value {
        let layout = layout(), on = controller.isActive
        return .record(["on": .bool(on), "video": .bool(mode == .round), "x": .double(Double(layout.bar.minX)), "w": .double(Double(layout.bar.width)),
                        "del": .bool(layout.delete != nil)])
    }

    public func panel() -> Value {
        let layout = layout(), paused = controller.phase == .paused
        if paused != wasPaused { wasPaused = paused; if paused { deleteAppear += 1 } }
        let desc = strings(controller.locked ? "AudioRecord.Help.Fixed" : "AudioRecord.Help.Plain")
        let width = Double(layout.bar.width), timerWidth = Double(ceil(ChatPaneLibrary.width("0:00,00", Self.font)))
        let start = 44 + timerWidth + 12, room = max(0, min(width - 110, width - start - 20))
        let descWidth = min(room, Double(ceil(ChatPaneLibrary.width(desc, Self.font))) + 1)
        let x = max(60 + ((width - (timerWidth + 70) - descWidth) / 2).rounded(.down), start)
        return .record([
            "w": .double(Double(chat.width)), "h": .double(40), "m": .double(0),
            "bar": .record(["on": .bool(!paused && controller.isActive), "x": .double(Double(layout.bar.minX)), "y": .double(0), "w": .double(width),
                            "s": .record(["w": .double(width), "dot": .string("accent"), "fg": .string("text"), "timerX": .double(44), "timerY": .double(12),
                                          "desc": .string(desc), "descX": .double(x), "descY": .double(12), "descW": .double(descWidth), "fadeFrom": .double(0),
                                          "fade": .int(controller.locked ? 1 : 0)])]),
            "del": .record(["on": .bool(paused), "x": .double(12), "y": .double(0), "w": .double(40), "h": .double(40), "icon": .string("icon.rec.delete"),
                            "ix": .double(8), "iy": .double(8), "iw": .double(24), "ih": .double(24), "label": .string(strings("Modal.Delete", fallback: "Delete")),
                            "tip": .string(strings("Modal.Delete", fallback: "Delete")), "a0": .double(0), "s0": .double(0.85), "ad": .double(0.2),
                            "ac": .string("easeOut"), "appear": .int(deleteAppear)]),
            "trim": trim(layout.trim),
        ])
    }

    /// Where the waveform is played to, from its left.
    public var progress: Double {
        guard controller.phase == .paused, let frame = layout().trim else { return 0 }
        return trimFrames(frame).played - 16
    }

    private func trimFrames(_ frame: CGRect) -> RecordingTrim.Frames {
        RecordingTrim.frames(width: Double(frame.width), height: Double(frame.height), trim: controller.trim, position: controller.position, duration: controller.duration, scale: scale)
    }

    private func trim(_ frame: CGRect?) -> Value {
        guard let frame else { return .record(["on": .bool(false)]) }
        let width = Double(frame.width), height = Double(frame.height), video = controller.kind == .round, colors = palette()
        let g = trimFrames(frame), playing = controller.isPreviewing
        let under = colors.underSelectedColor
        func hex(_ color: RGBA, _ alpha: Double = 1) -> Value { .string(color.withAlpha(color.a * alpha).hex) }
        let waveWidth = max(0, width - 32)
        let peaks = video ? [] : controller.waveform(count: max(1, Int(waveWidth / 3))).map { Value.double(Double($0) / 31) }
        let text = RecordingTrim.durationText(position: controller.position, trim: controller.trim, playing: playing)
        let textWidth = Double(ceil(ChatPaneLibrary.width(text, Self.pillFont)))
        let pill = RecordingTrim.pill(gap: g.gap, left: g.left + 16, height: height, text: textWidth, video: video, scale: scale)
        var thumbs: [Value] = []
        if video {
            let count = max(1, Int((width / height).rounded(.up))), each = width / Double(count)
            thumbs = (0..<count).map { i in
                .record(["name": .string("recording:thumb:\(count):\(i):\(Int(controller.duration * 100))"), "x": .double(Double(i) * each), "w": .double(each), "sep": .double(1)])
            }
        }
        return .record([
            "on": .bool(true), "x": .double(Double(frame.minX)), "y": .double(Double(frame.minY)), "w": .double(width), "h": .double(height),
            "enabled": .bool(true), "lx": .double(g.left), "rx": .double(g.right), "hw": .double(16), "slop": .double(9), "seekX": .double(g.left + 16),
            "seekW": .double(g.gap), "seekLabel": .string(strings("VoiceOver.Common.PlaybackPosition")), "sepColor": .string("black@0.3"), "thumbs": .list(thumbs),
            "t": .record([
                "w": .double(width), "h": .double(height), "r": .double(height / 2), "video": .bool(video), "handles": .bool(controller.canTrim), "hw": .double(16),
                "leftX": .double(g.left), "rightX": .double(g.right), "selX": .double(g.left), "selW": .double(max(0, g.right + 16 - g.left)),
                "dimL": .double(g.left + (video ? 16 : 0)), "dimR": .double(g.right + (video ? 0 : 16)), "dim": hex(RGBA(hex: 0), 0.5), "accent": .string("accent"),
                "grip": video ? .string("white") : hex(under), "gripOffset": .double(video ? 10 : 8), "gripY": .double(g.gripY), "wave": .bool(!video),
                "peaks": .list(peaks), "waveX": .double(16), "waveW": .double(waveWidth), "lo": .double(g.kept.lowerBound), "hi": .double(g.kept.upperBound),
                "outside": hex(colors["grayIcon"], 0.4), "unplayed": hex(under, 0.5), "played": hex(under),
            ]),
            "pill": .record([
                "on": .bool(!pill.hidden), "x": .double(pill.x), "y": .double(pill.y), "w": .double(pill.width), "h": .double(22),
                "label": .string(strings(playing ? "VoiceOver.Common.Pause" : "VoiceOver.Common.Play")), "value": .string(text),
                "s": .record(["icon": .string(playing ? "recording:pauseSmall" : "recording:play"), "iconX": .double(pill.iconX), "iconY": .double(5), "iconW": .double(12),
                              "iconH": .double(12), "text": .string(text), "textX": .double(pill.textX), "textY": .double(3), "showText": .bool(!pill.collapsed),
                              "color": hex(colors["text"], 0.7), "w": .double(pill.width), "h": .double(22)]),
            ]),
        ])
    }

    /// `recording:thumb:<count>:<index>:…`: a round recording's pictures under its trim handles.
    public func thumbnail(_ name: String) -> LoomCGImage? {
        let parts = name.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2, parts[0] > 0, let pixels = controller.thumbnail(at: controller.duration * (Double(parts[1]) + 0.5) / Double(parts[0])) else { return nil }
        return LoomCGImage.bgra(pixels, width: PictureTake.side, height: PictureTake.side)
    }

    public func overlay() -> Value {
        guard controller.isActive else { return .null }
        let paused = controller.phase == .paused, side = (paused ? 40 : 60) / 0.45
        let icon = controller.locked ? ("icon.chatSendLarge", 40.0) : (controller.kind == .voice ? "icon.rec.voice" : "icon.rec.video", 30.0)
        let circle = circle, at = (100 - icon.1) / 2
        var record: [String: Value] = [
            "w": .double(Double(window.width)), "h": .double(Double(window.height)), "m": .double(0),
            "blob": .record([
                "on": .bool(true), "x": .double(Double(circle.minX)), "y": .double(Double(circle.minY)), "w": .double(100), "h": .double(100), "side": .double(side),
                "bx": .double((100 - side) / 2), "by": .double((100 - side) / 2), "bm": .double(0), "gm": .double(0), "state": .string(icon.0), "sx": .double(at), "sy": .double(at),
                "sw": .double(icon.1), "sh": .double(icon.1), "send": .double(1), "lines": .string(""), "lx": .double(35), "ly": .double(35), "lw": .double(30), "lh": .double(30),
                "lo": .double(0), "ls": .double(1), "scale": .list([.double(0.1), .double(1.05), .double(1)]), "times": .list([.double(0), .double(0.6), .double(1)]),
                "sd": .double(0.3), "alpha": .list([.double(0), .double(1)]), "ad": .double(0.2), "ac": .string("easeOut"), "sr": .int(appear),
                "tip": .string(""), "o": .double(1), "od": .double(0),
            ]),
        ]
        for id in ["lock", "pause", "once", "tr"] { record[id] = .record(["on": .bool(false)]) }
        for (id, frame) in rounds() {
            var fields: [String: Value] = ["on": .bool(true), "x": .double(Double(frame.minX)), "y": .double(Double(frame.minY)), "o": .double(1), "od": .double(0),
                                           "k": .list([.double(0), .double(1)]), "kd": .double(0.2), "kr": .int(appear)]
            if id == "lock" {
                let y = (min(Double(frame.height), 40) - 40) / 2 + 5 * (1 - lockness)
                fields["s"] = .record(["w": .double(40), "h": .double(Double(frame.height)), "gx": .double(0), "gw": .double(40), "ax": .double(0), "ay": .double(y),
                                       "aw": .double(40), "ah": .double(40), "idle": .bool(lockness <= 0), "motion": .double(0)])
            } else {
                let name = id == "once" ? (controller.once ? "icon.rec.onceOn" : "icon.rec.once")
                    : paused ? (controller.kind == .voice ? "icon.rec.moreVoice" : "icon.rec.moreVideo") : "recording:pause"
                let size = id == "once" ? 24.0 : 30, inset = (40 - size) / 2
                fields["enabled"] = .bool(id == "once" || !(paused && controller.kind == .round && controller.duration >= PictureTake.limit))
                fields["label"] = .string(id == "once" ? strings("Chat.VoiceMessage.PlayOnce", fallback: "") : strings(paused ? "ChatInput.RecordingView.Resume" : "VoiceOver.Common.Pause"))
                fields["role"] = .string(id == "once" ? "checkbox" : "button")
                fields["value"] = .string(id == "once" ? (controller.once ? "1" : "0") : "")
                fields["s"] = .record(["icon": .string(name), "x": .double(inset), "y": .double(inset), "iconW": .double(size), "iconH": .double(size), "w": .double(40),
                                       "h": .double(40), "gx": .double(0), "gy": .double(0), "gw": .double(40), "gh": .double(40), "glass": .bool(true)])
            }
            record[id] = .record(LoomRecord(fields))
        }
        return .record(LoomRecord(record))
    }

    /// A recording starts: its circle springs in.
    public func began() {
        appear += 1
        drag = 0
        pointerInside = true
        trimAtDrag = nil
    }

    // MARK: Pointer

    /// The held pointer moved: `point` in the window, `start` where it was pressed.
    public func moved(to point: CGPoint, from start: CGPoint) {
        guard controller.isActive, !controller.locked else { return }
        drag = max(0, Double(start.y - point.y))
        pointerInside = circle.contains(point) || drag > 0 && abs(point.x - centre.x) <= 50 && point.y < centre.y
        if drag > Self.lockDistance {
            pointerInside = true
            controller.lock()
            drag = 0
        }
    }

    func dragTrim(isEnd: Bool, dx: Double, ended: Bool, width: Double) {
        if trimAtDrag?.isEnd != isEnd { trimAtDrag = (isEnd, controller.trim) }
        guard let start = trimAtDrag?.range else { return }
        controller.setTrim(RecordingTrim.dragged(start, dx: dx, isEnd: isEnd, duration: controller.duration, width: width), applied: ended)
        if ended { trimAtDrag = nil }
    }

    // MARK: The round picture

    private func status() -> Value {
        let kind: String
        switch controller.phase {
        case .idle: kind = "idle"
        case .opening: kind = "startingRecording"
        case .recording: kind = "recording"
        case .paused: kind = "paused"
        }
        if kind != lastStatus { lastStatus = kind; revision += 1 }
        return .record(["kind": .string(kind), "revision": .int(revision)])
    }

    /// Tells the round picture's document what changed.
    public func publishRound() {
        guard controller.kind == .round else { return }
        let before = lastStatus, value = status()
        if lastStatus != before { for emit in statusEmitters.values { emit(value) } }
        for emit in durationEmitters.values { emit(.double(controller.duration)) }
    }
}
