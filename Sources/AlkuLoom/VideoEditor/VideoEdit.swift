import CAlkuMedia
import Foundation
import LoomLinux

/// What the video editor did to a video: the kept part, no sound, turned, cropped, drawn on, coloured, smaller (the Mac's
/// EditedVideoData).
public struct VideoEdit: Equatable, Codable {
    public enum Tool: String, CaseIterable, Codable {
        case enhance, exposure, contrast, saturation, warmth, fade, highlights, shadows, vignette
        var least: Int { [.enhance, .fade, .vignette].contains(self) ? 0 : -100 }
    }
    public struct Tint: Equatable, Codable {
        static let shadowsColors: [UInt32] = [0xff4d4d, 0xf48022, 0xffcd00, 0x81d281, 0x71c5d6, 0x0072bc, 0x662d91]
        static let highlightsColors: [UInt32] = [0xef9286, 0xeacea2, 0xf2e17c, 0xa4edae, 0x89dce5, 0x2e8bc8, 0xcd98e5]
        var shadowsColor: UInt32?, shadowsIntensity = 50, highlightsColor: UInt32?, highlightsIntensity = 50
        var isEmpty: Bool { shadowsColor == nil && highlightsColor == nil }
    }
    public enum Quality: Int, CaseIterable, Codable {
        case veryLow = 1, low, medium, high, veryHigh
        var side: Double { [480, 640, 848, 1280, 1920][rawValue - 1] }
        var resolution: Int { [240, 360, 480, 720, 1080][rawValue - 1] }
        var videoRate: Int { [400_000, 700_000, 1_600_000, 3_000_000, 6_600_000][rawValue - 1] }
        var audioRate: Int { rawValue < 3 ? 32_000 : 64_000 }
        var channels: Int { rawValue < 3 ? 1 : 2 }
        static func best(_ size: CGSize) -> Quality { allCases.reversed().first { $0 != .veryLow && $0.side <= Double(max(size.width, size.height)) } ?? .low }
    }

    public var start = 0.0
    public var end: Double
    public var muted = false
    /// Its turns, mirror, crop and drawings; the drawings' places are in the pixels of VideoFilm.still.
    public var photo = PhotoEdit()
    public var tools: [Tool: Int] = [:]
    public var tint = Tint()
    public var quality: Quality?
    /// Placed on a story's upright canvas (StoryPlace).
    public var story: StoryPlace?

    /// A story's music, over the video's own sound.
    public var music: StoryMusic?

    public init(duration: Double) { end = duration }

    var hasColors: Bool { tools.contains { $0.key != .vignette && $0.value != 0 } || !tint.isEmpty }
    /// Whether the pictures themselves change.
    var draws: Bool { hasColors || (tools[.vignette] ?? 0) != 0 || !photo.isEmpty || quality != nil || story != nil }
    func isTrimmed(_ duration: Double) -> Bool { start > 0.01 || end < duration - 0.01 }
    func changes(_ duration: Double) -> Bool { isTrimmed(duration) || muted || draws }

    /// The new file's size: at most what the quality (or the best the video has) allows, even sides, 16 to a step across.
    func outputSize(_ display: CGSize) -> (width: Int, height: Int) {
        if story != nil { return (Int(StoryPlace.video.width), Int(StoryPlace.video.height)) }
        let kept = photo.kept(display).size, scale = min(1, (quality ?? .best(display)).side / Double(max(kept.width, kept.height)))
        // Only cut or muted: its own size, as far as the encoder takes it.
        if !draws, max(kept.width, kept.height) <= 1920 { return (max(2, Int(kept.width) / 2 * 2), max(2, Int(kept.height) / 2 * 2)) }
        let width = max(16, floor(Double(kept.width) * scale / 16) * 16)
        return (Int(width), Int(max(2, (width * Double(kept.height / kept.width) / 2).rounded() * 2)))
    }

    /// What is seen, in the turned picture's pixels; a story's may reach outside it.
    func seen(_ display: CGSize) -> CGRect { story.map { $0.kept(photo.turned(display)) } ?? photo.kept(display) }

    // MARK: Colours

    /// The colour changes as a table of 33 × 33 × 33 colours (am_compose_plan.colors), after EditVideoRenderer's kernel;
    /// `levels` is what "Enhance" makes of this video.
    func colors(levels: Levels?) -> [UInt16]? {
        guard hasColors else { return nil }
        var out = [UInt16](repeating: 0, count: 33 * 33 * 33 * 3)
        let v = Adjust(self), enhance = Double(tools[.enhance] ?? 0) / 100
        for r in 0..<33 { for g in 0..<33 { for b in 0..<33 {
            var c = SIMD3(Double(r), Double(g), Double(b)) / 32
            if enhance > 0.005, let levels { c += (levels.apply(c) - c) * enhance }
            c = v.apply(c)
            let at = ((r * 33 + g) * 33 + b) * 3
            for (i, value) in [c.z, c.y, c.x].enumerated() { out[at + i] = UInt16(min(1, max(0, value)) * 255 * 256) }
        } } }
        return out
    }

    /// "Enhance": the darkest and lightest hundredth of the picture spread over the whole range, as far as that is
    /// gentle. The Mac asks Core Image's automatic adjustment, which Linux does not have.
    struct Levels: Equatable {
        var low = 0.0, high = 1.0, gamma = 1.0
        init(_ picture: PhotoPicture) {
            var counts = [Int](repeating: 0, count: 256), sum = 0
            for i in stride(from: 0, to: picture.pixels.count - 3, by: 4 * max(1, picture.width * picture.height / 100_000)) {
                counts[(Int(picture.pixels[i]) * 29 + Int(picture.pixels[i + 1]) * 150 + Int(picture.pixels[i + 2]) * 77) >> 8] += 1
                sum += 1
            }
            func value(_ share: Double) -> Double {
                var seen = 0
                for (i, n) in counts.enumerated() { seen += n; if Double(seen) >= Double(sum) * share { return Double(i) / 255 } }
                return 1
            }
            guard sum > 0 else { return }
            low = min(0.15, value(0.01))
            high = max(0.75, value(0.99))
            let middle = min(0.9, max(0.1, (value(0.5) - low) / (high - low)))
            gamma = min(1.2, max(0.8, log(0.47) / log(middle)))
        }
        func apply(_ c: SIMD3<Double>) -> SIMD3<Double> {
            var out = c
            for i in 0..<3 { out[i] = pow(min(1, max(0, (c[i] - low) / (high - low))), gamma) }
            let gray = 0.2126 * out.x + 0.7152 * out.y + 0.0722 * out.z
            return SIMD3(repeating: gray) + (out - SIMD3(repeating: gray)) * 1.08
        }
    }

    private struct Adjust {
        let shadows, highlights, contrast, fade, saturation, exposure, warmth: Double
        let tintShadows, tintHighlights: Double
        let shadowsTint, highlightsTint: SIMD3<Double>

        init(_ e: VideoEdit) {
            func v(_ tool: Tool) -> Double { Double(e.tools[tool] ?? 0) / 100 }
            func rgb(_ c: UInt32?) -> SIMD3<Double> { let c = c ?? 0; return SIMD3(Double(c >> 16 & 255), Double(c >> 8 & 255), Double(c & 255)) / 255 }
            shadows = v(.shadows); highlights = v(.highlights); contrast = v(.contrast); fade = v(.fade)
            saturation = v(.saturation); exposure = v(.exposure); warmth = v(.warmth)
            tintShadows = e.tint.shadowsColor == nil ? 0 : Double(e.tint.shadowsIntensity) / 100
            tintHighlights = e.tint.highlightsColor == nil ? 0 : Double(e.tint.highlightsIntensity) / 100
            shadowsTint = rgb(e.tint.shadowsColor); highlightsTint = rgb(e.tint.highlightsColor)
        }

        private func each(_ c: SIMD3<Double>, _ f: (Double) -> Double) -> SIMD3<Double> { SIMD3(f(c.x), f(c.y), f(c.z)) }
        private func clamp(_ c: SIMD3<Double>) -> SIMD3<Double> { each(c) { min(1, max(0, $0)) } }
        private func raise(_ x: Double) -> Double { ((-0.003671 * x + 0.3842) * x + 0.3764) * x + 0.2515 }

        func apply(_ color: SIMD3<Double>) -> SIMD3<Double> {
            let e = 0.005, one = SIMD3<Double>(repeating: 1)
            var c = clamp(color)
            if abs(highlights) > e || abs(shadows) > e {
                let h = highlights * 0.75 + 1, s = shadows * 0.55 + 1, l = 0.3 * (c.x + c.y + c.z)
                let shadow = min(1, max(0, pow(l, 1 / s) - 0.76 * pow(l, 2 / s) - l))
                let highlight = min(0, max(-1, 1 - (pow(1 - l, 1 / (2 - h)) - 0.8 * pow(1 - l, 2 / (2 - h))) - l))
                var hs = l > 0.00001 ? (l + shadow + highlight) * (c / l) : c
                let cl = (l - 0.5) * 1.5 + 0.5, icl = 1 - cl
                hs += (one - hs) * (cl * cl * cl * (min(2, max(1, h)) - 1))
                c = hs * (1 - icl * icl * icl * (1 - min(1, max(0, s))))
            }
            if abs(contrast) > e { c = clamp((c - 0.5 * one) * (contrast * 0.3 + 1) + 0.5 * one) }
            if abs(fade) > e {
                let faded = each(c) { x in x + (((-0.9772 * x + 1.708) * x - 0.1603) * x + 0.2878 - x) * 0.9 }
                c = c * (1 - fade) + faded * fade
            }
            if abs(saturation) > e {
                let k = (saturation > 0 ? saturation * 1.05 : saturation) + 1, gray = one * (0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z)
                c = clamp(gray + (c - gray) * k)
            }
            if tintShadows > e { c = clamp(c + (each(c, raise) - c) * shadowsTint * (tintShadows * 2)) }
            if tintHighlights > e { let lowered = one - each(one - c, raise); c = clamp(c + (lowered - c) * (one - highlightsTint) * (tintHighlights * 2)) }
            if abs(exposure) > e {
                let power = exposure < 0 ? 1 / (1 + abs(exposure * 1.045)) : 1 + exposure * 1.045
                c = each(c) { 1 - pow(max(0, 1 - $0), power) }
            }
            if abs(warmth) > e {
                let to = warmth > 0 ? SIMD3(0.1765, -0.1255, 0.0902) : SIMD3(-0.0588, -0.1569, 0.1255)
                let y = 0.299 * c.x + 0.587 * c.y + 0.114 * c.z
                let yuv = SIMD3(y, (c.z - y) / 1.772, (c.x - y) / 1.402) + to * (0.375 * warmth * sin(y * 3.14159))
                c = SIMD3(1.402 * yuv.z + yuv.x, yuv.x - (0.299 * 1.402 / 0.587) * yuv.z - (0.114 * 1.772 / 0.587) * yuv.y, 1.772 * yuv.y + yuv.x)
            }
            return c
        }
    }
}

/// Everything am_compose needs for one edit at one size, with the memory its plan points to.
final class VideoPlan {
    let decodeWidth: Int, decodeHeight: Int
    let width: Int, height: Int
    private var turns = 0, x = 0, y = 0
    private let mirrored: Bool
    private let colors: [UInt16]?, vignette: Double, overlay: [UInt8]?, under: [UInt8]?

    /// `turned`: quarter turns the file itself asks for; `display`: its size as shown; `still`: the picture its drawings lie on.
    init(_ edit: VideoEdit, turned: Int, display: CGSize, width: Int, height: Int, still: PhotoPicture?, colors: [UInt16]?) {
        self.width = width
        self.height = height
        self.colors = colors
        vignette = Double(edit.tools[.vignette] ?? 0) / 100
        mirrored = edit.photo.mirrored
        turns = (turned + edit.photo.turns) % 4
        let all = edit.photo.turned(display), kept = edit.seen(display)
        let sx = Double(width) / Double(kept.width), sy = Double(height) / Double(kept.height)
        x = Int((Double(kept.minX) * sx).rounded())
        y = Int((Double(kept.minY) * sy).rounded())
        var w = max(1, Int((Double(all.width) * sx).rounded())), h = max(1, Int((Double(all.height) * sy).rounded()))
        if edit.story == nil { w = max(x + width, w); h = max(y + height, h) }
        (decodeWidth, decodeHeight) = turns % 2 == 0 ? (w, h) : (h, w)
        var overlay: [UInt8]?
        if !edit.photo.paint.isEmpty, let still, let canvas = Canvas(width: width, height: height) {
            let seen = edit.photo.kept(still.size).size
            let m = edit.photo.placing(still.size).then(Matrix(Double(width) / Double(seen.width), 0, 0, Double(height) / Double(seen.height), 0, 0))
            PaintRenderer.draw(edit.photo.paint, in: canvas, m, picture: still)
            overlay = canvas.pixels()
        }
        if let story = edit.story { overlay = story.overlay(width, height) { still?.story(edit, levels: nil, width: 540, height: 960, paint: false) } }
        self.overlay = overlay
        under = edit.story.flatMap { $0.fits ? $0.backdrop(width, height) : nil }
    }

    func withPlan<T>(_ body: (am_compose_plan) -> T) -> T {
        var plan = am_compose_plan(turns: Int32(turns), mirrored: mirrored ? 1 : 0, x: Int32(x), y: Int32(y), width: Int32(width), height: Int32(height), colors: nil, vignette: vignette, overlay: nil, under: nil)
        // An absent table lends an empty one, whose address is not used.
        return (colors ?? []).withUnsafeBufferPointer { c in (overlay ?? []).withUnsafeBufferPointer { o in (under ?? []).withUnsafeBufferPointer { u in
            plan.colors = c.isEmpty ? nil : c.baseAddress
            plan.overlay = o.isEmpty ? nil : o.baseAddress
            plan.under = u.isEmpty ? nil : u.baseAddress
            return body(plan)
        } } }
    }

    func compose(_ source: UnsafePointer<UInt8>) -> [UInt8] {
        [UInt8](unsafeUninitializedCapacity: width * height * 4) { out, count in
            withPlan { plan in withUnsafePointer(to: plan) { am_compose(source, Int32(decodeWidth), Int32(decodeHeight), $0, out.baseAddress) } }
            count = width * height * 4
        }
    }
}

/// A video's pictures, upright. Belongs to one thread at a time.
final class VideoFilm {
    private let decoder: OpaquePointer
    let turned: Int
    /// As shown.
    let size: CGSize
    let duration: Double
    let fps: Double
    private var buffer: [UInt8] = []

    init?(path: String) {
        guard let decoder = am_decoder_open(path) else { return nil }
        self.decoder = decoder
        var w: Int32 = 0, h: Int32 = 0, length = 0.0, rate = 0.0
        am_decoder_info(decoder, &w, &h, &length, &rate)
        turned = Int(am_decoder_turns(decoder))
        size = turned % 2 == 0 ? CGSize(width: Int(w), height: Int(h)) : CGSize(width: Int(h), height: Int(w))
        duration = length
        fps = rate > 0 ? min(60, rate) : 30
        guard w > 0, h > 0 else { return nil }
    }
    deinit { am_decoder_close(decoder) }

    func seek(_ seconds: Double) { am_decoder_seek(decoder, max(0, seconds)) }
    func skip(to seconds: Double) { am_decoder_skip(decoder, seconds) }

    func next(_ plan: VideoPlan) -> (pixels: [UInt8], time: Double)? {
        let need = plan.decodeWidth * plan.decodeHeight * 4
        if buffer.count != need { buffer = [UInt8](repeating: 0, count: need) }
        let time = buffer.withUnsafeMutableBufferPointer { am_decoder_next(decoder, Int32(plan.decodeWidth), Int32(plan.decodeHeight), $0.baseAddress) }
        guard time >= 0 else { return nil }
        return (buffer.withUnsafeBufferPointer { plan.compose($0.baseAddress!) }, time)
    }

    /// The picture at a time, whole, at most `limit` a side; near the end the last one there is.
    func still(at seconds: Double, limit: Double = 1920) -> PhotoPicture? {
        let k = min(1, limit / Double(max(size.width, size.height)))
        let plan = VideoPlan(VideoEdit(duration: duration), turned: turned, display: size, width: max(1, Int((size.width * k).rounded())), height: max(1, Int((size.height * k).rounded())), still: nil, colors: nil)
        for back in [0, 0.1, 0.5, 2, seconds] {
            seek(max(0, seconds - back))
            if let frame = next(plan) { return PhotoPicture(pixels: frame.pixels, width: plan.width, height: plan.height) }
        }
        return nil
    }

    /// The middle of the picture at a time, filling a size.
    func picture(at seconds: Double, cover box: CGSize) -> PhotoPicture? {
        var edit = VideoEdit(duration: duration)
        let ratio = box.width / box.height, own = size.width / size.height
        edit.photo.crop = own > ratio ? CGRect(x: (1 - ratio / own) / 2, y: 0, width: ratio / own, height: 1) : CGRect(x: 0, y: (1 - own / ratio) / 2, width: 1, height: own / ratio)
        let plan = VideoPlan(edit, turned: turned, display: size, width: max(1, Int(box.width)), height: max(1, Int(box.height)), still: nil, colors: nil)
        for back in [0, 0.5, seconds] {
            seek(max(0, seconds - back))
            if let frame = next(plan) { return PhotoPicture(pixels: frame.pixels, width: plan.width, height: plan.height) }
        }
        return nil
    }
}

/// An edited video being written; `wait` answers when it is done (not on the main thread).
public final class VideoRender {
    public let path: String
    public private(set) var progress = 0.0
    public private(set) var succeeded: Bool?
    private let done = DispatchGroup()
    private let lock = NSLock()
    private var stopped = false
    /// One at a time: each uses all the processors.
    private static let queue = DispatchQueue(label: "alkugram.video.render", qos: .userInitiated)

    init(_ edit: VideoEdit, of source: String, film: VideoFilm, still: PhotoPicture?, levels: VideoEdit.Levels?, to path: String) {
        self.path = path
        let turned = film.turned, display = film.size, duration = film.duration, size = edit.outputSize(display)
        done.enter()
        Self.queue.async { [self] in
            let plan = VideoPlan(edit, turned: turned, display: display, width: size.width, height: size.height, still: still, colors: edit.colors(levels: levels))
            let quality = edit.story != nil ? .high : edit.quality ?? .best(display)
            let (w, h) = (Int32(plan.decodeWidth), Int32(plan.decodeHeight))
            let result = plan.withPlan { plan -> Int32 in
                var job = am_edit(start: edit.start, end: min(edit.end, duration), decodeWidth: w, decodeHeight: h, plan: plan, mute: edit.muted ? 1 : 0,
                                  videoRate: Int32(quality.videoRate), audioRate: Int32(quality.audioRate), audioChannels: Int32(quality.channels), copy: edit.draws || edit.isTrimmed(duration) ? 0 : 1, keyframes: edit.story == nil ? 0 : 1, sound: nil, soundStart: 0, still: 0, soundVolume: 1, ownVolume: 0, fragmented: 0)
                let sound = edit.music.flatMap { strdup($0.path) }
                defer { free(sound) }
                if let music = edit.music { job.sound = UnsafePointer(sound); (job.soundStart, job.soundVolume, job.ownVolume) = (music.start, music.volume, music.ownVolume) }
                return am_edit_video(source, path, &job, { user, share in Unmanaged<VideoRender>.fromOpaque(user!).takeUnretainedValue().step(share) }, Unmanaged.passUnretained(self).toOpaque())
            }
            lock.lock()
            succeeded = result == 0
            lock.unlock()
            done.leave()
        }
    }

    /// A video of a story's finished picture for as long as its music plays.
    init(picture: String, music: StoryMusic, to path: String) {
        self.path = path
        done.enter()
        Self.queue.async { [self] in
            let size = StoryPlace.video, quality = VideoEdit.Quality.high, (w, h) = (Int32(size.width), Int32(size.height))
            var plan = am_compose_plan()
            (plan.width, plan.height) = (w, h)
            let result = music.path.withCString { sound -> Int32 in
                var job = am_edit(start: 0, end: music.length, decodeWidth: w, decodeHeight: h, plan: plan, mute: 0, videoRate: Int32(quality.videoRate), audioRate: 128_000, audioChannels: 2,
                                  copy: 0, keyframes: 1, sound: sound, soundStart: music.start, still: 1, soundVolume: music.volume, ownVolume: 0, fragmented: 0)
                return am_edit_video(picture, path, &job, { user, share in Unmanaged<VideoRender>.fromOpaque(user!).takeUnretainedValue().step(share) }, Unmanaged.passUnretained(self).toOpaque())
            }
            lock.lock()
            succeeded = result == 0
            lock.unlock()
            done.leave()
        }
    }

    private func step(_ share: Double) -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        progress = share
        return stopped ? 1 : 0
    }

    public func cancel() { lock.lock(); stopped = true; lock.unlock() }
    public func wait() -> Bool { done.wait(); return succeeded == true }
}
