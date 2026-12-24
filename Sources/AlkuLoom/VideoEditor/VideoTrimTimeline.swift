import CAlkuMedia
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// `videoTrim`: a video's strip with its pictures, the two handles and the playhead (the Mac's VideoTrimTimeline and
/// VideoTrimLoomBinding). The document draws it (TrimTimeline of the prelude) and animates the playhead by itself.
final class VideoTrimTimeline {
    let id: String
    private(set) var model = VideoTrimModel()
    private struct Run { let start, end: Double, id: Int, since: Double }
    private var run: Run?
    private var runs = 0
    private var thumbs: [LoomCGImage] = []
    private var thumbWidth: CGFloat = 1
    /// Never the same number for two sets of pictures, whatever editor they belong to: Loom keeps images by name.
    private static var generations = 0
    private var generation = 0
    private var asked = 0
    private var emitters: [UUID: (Value) -> Void] = [:]
    var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }

    var onBeginTrimming: () -> Void = {}
    var onTrim: (_ start: Double, _ end: Double, _ isRight: Bool) -> Void = { _, _, _ in }
    var onEndTrimming: () -> Void = {}
    var onBeginSeeking: () -> Void = {}
    var onSeek: (Double) -> Void = { _ in }
    var onEndSeeking: () -> Void = {}
    var onWidth: () -> Void = {}

    init(id: String) { self.id = id }

    var stripWidth: CGFloat { model.stripWidth }
    var isTrimmingEnabled: Bool { get { model.isTrimmingEnabled } set { model.isTrimmingEnabled = newValue; publish() } }
    func limit(least: Double, most: Double? = nil) { model.minimumDuration = least; model.maximumDuration = most }

    func update(duration: Double, trimStart: Double, trimEnd: Double, position: Double) {
        run = nil
        model.update(duration: duration, trimStart: trimStart, trimEnd: trimEnd, position: position)
        publish()
    }
    func setPosition(_ position: Double) {
        run = nil
        model.setPosition(position)
        publish()
    }
    /// The playhead runs to the end of the kept part.
    func play(from position: Double) {
        model.setPosition(position)
        runs += 1
        run = model.trimEnd - position > 0.01 ? Run(start: position, end: model.trimEnd, id: runs, since: clock()) : nil
        publish()
    }
    private var position: Double { run.map { min($0.end, max($0.start, $0.start + clock() - $0.since)) } ?? model.position }

    func press(_ x: Double) { perform(model.press(x: CGFloat(x))) }
    func move(_ dx: Double) { perform(model.move(dx: CGFloat(dx))) }
    func release(_ x: Double) { perform(model.release(x: CGFloat(x))) }

    private func perform(_ effects: [VideoTrimModel.Effect]) {
        for effect in effects {
            switch effect {
            case .beginTrimming: run = nil; onBeginTrimming()
            case let .trim(start, end, isRight): onTrim(start, end, isRight)
            case .endTrimming: onEndTrimming()
            case .beginSeeking: run = nil; onBeginSeeking()
            case let .seek(time): onSeek(time)
            case .endSeeking: onEndSeeking()
            case .selectTrack, .moveCollapsedTrack: break
            }
        }
        publish()
    }

    // MARK: Pictures

    /// Reads the strip's pictures for its width; at most 64, 40 points high.
    func loadThumbs(_ path: String, size: CGSize, scale: CGFloat) {
        let width = model.stripWidth
        guard width > 1, size.width > 0, size.height > 0 else { return }
        var each = ceil(VideoTrimModel.stripHeight * max(0.5, size.width / size.height))
        if ceil(width / each) > 64 { each = ceil(width / 64) }
        let count = Int(ceil(width / each)), duration = model.duration
        guard asked != count else { return }
        asked = count
        let pw = Int(each * scale), ph = Int(VideoTrimModel.stripHeight * scale)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let film = VideoFilm(path: path) else { return }
            var images: [LoomCGImage] = []
            for i in 0..<count {
                let time = duration * (Double(i) + 0.5) / Double(count)
                guard let picture = film.picture(at: time, cover: CGSize(width: pw, height: ph)),
                      let image = LoomCGImage.bgra(picture.pixels, width: picture.width, height: picture.height) else { break }
                images.append(image)
            }
            guard images.count == count else { return }
            DispatchQueue.main.async {
                guard let self, self.asked == count else { return }
                self.thumbs = images
                self.thumbWidth = each
                Self.generations += 1
                self.generation = Self.generations
                self.publish()
                LoomTransaction.flush()
            }
        }
    }

    /// `videoTrim:<id>:<generation>:<index>`.
    func image(_ name: String) -> LoomCGImage? {
        let parts = name.split(separator: ":")
        guard parts.count == 4, parts[1] == id, Int(parts[2]) == generation, let index = Int(parts[3]), thumbs.indices.contains(index) else { return nil }
        return thumbs[index]
    }

    // MARK: The document

    func install(into libraries: LoomLibraries) {
        libraries.implementSource("videoTrim.state") { [weak self] args, _, emit in
            guard let self, args.first?.asString == self.id else { return {} }
            if args.count > 1, let width = args[1].asDouble, width.isFinite, CGFloat(width) != self.model.width {
                self.model.width = CGFloat(width)
                if let run = self.run { self.play(from: min(run.end, self.position)) }
                self.onWidth()
            }
            let key = UUID()
            self.emitters[key] = emit
            emit(self.record())
            return { [weak self] in self?.emitters.removeValue(forKey: key) }
        }
        libraries.implementAction("videoTrim.pointer") { [weak self] args, call in
            defer { call.reply() }
            guard let self, args.count > 2, args[0].asString == self.id, let value = args[2].asDouble, value.isFinite else { return }
            switch args[1].asString {
            case "press": self.press(value)
            case "drag": self.move(value)
            case "release": self.release(value)
            default: break
            }
        }
        libraries.implementAction("videoTrim.key") { [weak self] args, call in
            defer { call.reply() }
            guard let self, args.count > 1, args[0].asString == self.id, ["left", "right"].contains(args[1].text) else { return }
            self.perform(self.model.step(forward: args[1].text == "right"))
        }
        libraries.implementAction("videoTrim.select") { _, call in call.reply() }
    }

    func publish() {
        let value = record()
        for emit in emitters.values { emit(value) }
    }

    func record() -> Value {
        let layout = model.layout, still = model.playhead(at: position)
        var x = still.frame.minX, from = x, moving = false, length = 0.0
        if let run {
            let a = model.playhead(at: run.start).frame.minX, b = model.playhead(at: run.end).frame.minX
            if a != b { moving = true; from = a; x = b; length = run.end - run.start }
        }
        func n(_ v: CGFloat) -> Value { .num(Double(v)) }
        return .record([
            "w": n(model.stripWidth), "h": n(model.height), "stripY": n(layout.strip.minY), "stripH": n(layout.strip.height),
            "thumbs": .record(["count": .int(thumbs.count), "width": n(thumbWidth), "generation": .int(generation)]),
            "frame": .bool(layout.showsFrame), "frameX": n(layout.frame.minX), "frameW": n(layout.frame.width), "framePath": .string(layout.framePath), "color": .string(layout.color),
            "curtainLeftW": n(layout.curtainLeftWidth), "curtainRightX": n(layout.curtainRightX), "curtainRightW": n(layout.curtainRightWidth),
            "gripLeftX": n(layout.leftGripX), "gripRightX": n(layout.rightGripX), "gripY": n(layout.gripY),
            "handleLeftX": n(layout.leftHandle.minX), "handleRightX": n(layout.rightHandle.minX), "handleW": n(layout.leftHandle.width),
            "playhead": .record(["x": n(x), "y": n(still.frame.minY), "h": n(still.frame.height), "hidden": .bool(still.isHidden), "moving": .bool(moving), "from": n(from),
                                 "duration": .num(length), "run": .int(run?.id ?? 0), "hold": .num(0)]),
            "collapsed": .bool(false), "enabled": .bool(model.isEnabled), "canTrim": .bool(model.isEnabled && model.isTrimmingEnabled), "value": .num((position * 10).rounded() / 10),
        ])
    }
}
