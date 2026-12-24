import AlkuCore
import CAlkuMedia
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore

/// `videoEditor`: cutting, muting, turning, drawing on and colouring a video (the Mac's media.video_editor.loom,
/// media.video_crop.loom and media.video_tools.loom, run as they are, and its EditVideoEditorSession). The file is written
/// after Done by VideoRender.
public final class VideoEditor {
    public let path: String
    public let duration: Double, hasAudio: Bool, size: CGSize
    let film: VideoFilm
    public private(set) var edit: VideoEdit
    /// What it opened with; nothing for a new edit, which "Done" always makes.
    fileprivate var initial: VideoEdit?
    private let editors: PhotoEditors
    let timeline: VideoTrimTimeline
    private(set) lazy var surface = VideoSurface(self, scale: editors.scale)
    private lazy var control = EmbeddedView(surface)
    private var emitters: [UUID: (Value) -> Void] = [:]
    private var closing = false, seeking = false, resume = false
    /// The picture drawings lie on, and "Enhance" of this video.
    private(set) var base: PhotoPicture?
    private(set) var levels: VideoEdit.Levels?

    var onFinish: (VideoEdit) -> Void = { _ in }

    /// nil when the file has no pictures FFmpeg can read.
    init?(path: String, edit: VideoEdit?, editors: PhotoEditors, timeline: VideoTrimTimeline = VideoTrimTimeline(id: "scrubber")) {
        guard let film = VideoFilm(path: path), film.duration > 0, let base = film.still(at: edit?.start ?? 0) else { return nil }
        self.path = path
        self.film = film
        self.timeline = timeline
        self.editors = editors
        duration = film.duration
        size = film.size
        self.base = base
        levels = VideoEdit.Levels(base)
        hasAudio = SoundPlayer(path: path) != nil
        initial = edit
        var data = edit ?? VideoEdit(duration: film.duration)
        data.start = min(duration, max(0, data.start))
        data.end = min(duration, data.end)
        if data.end <= data.start { data.end = duration }
        self.edit = data
        timeline.limit(least: 1)
        timeline.isTrimmingEnabled = duration >= 1.5
        timeline.update(duration: duration, trimStart: data.start, trimEnd: data.end, position: data.start)
        connect()
    }

    /// Muted, a video with sound goes out as a GIF.
    var isAnimation: Bool { edit.muted && hasAudio }

    private func connect() {
        timeline.onWidth = { [weak self] in
            guard let self else { return }
            self.timeline.loadThumbs(self.path, size: self.size, scale: self.editors.scale)
        }
        timeline.onBeginTrimming = { [weak self] in self?.surface.pause() }
        timeline.onTrim = { [weak self] start, end, isRight in
            guard let self else { return }
            self.edit.start = start
            self.edit.end = end
            self.surface.show(isRight ? end : start)
        }
        timeline.onEndTrimming = { [weak self] in
            guard let self else { return }
            self.timeline.update(duration: self.duration, trimStart: self.edit.start, trimEnd: self.edit.end, position: self.surface.position)
            self.publish()
            if self.isAnimation { self.surface.play() }
        }
        timeline.onBeginSeeking = { [weak self] in
            guard let self, !self.seeking else { return }
            self.seeking = true
            self.resume = self.surface.isPlaying
            self.surface.pause()
        }
        timeline.onSeek = { [weak self] in self?.surface.show($0) }
        timeline.onEndSeeking = { [weak self] in
            guard let self else { return }
            self.seeking = false
            if self.resume { self.surface.play() }
        }
    }

    func change(_ body: (inout VideoEdit) -> Void) {
        body(&edit)
        surface.changed()
        publish()
    }

    func record() -> Value {
        func color(_ c: UInt32?) -> Value { c.map { .int(Int($0)) } ?? .null }
        let ccw = (4 - edit.photo.turns) % 4 * 90
        return .record([
            "muted": .bool(edit.muted), "hasAudio": .bool(hasAudio), "hasCropRect": .bool(edit.photo.crop != nil), "degrees": .int(ccw > 180 ? ccw - 360 : ccw), "mirrored": .bool(edit.photo.mirrored),
            "paintingCount": .int(edit.photo.paint.strokes.count), "entityCount": .int(edit.photo.paint.entities.count), "toolValues": .list(edit.tools.values.map { .int($0) }),
            "shadowsColor": color(edit.tint.shadowsColor), "highlightsColor": color(edit.tint.highlightsColor), "trimmed": .bool(edit.isTrimmed(duration)),
            "changedFromInitial": initial.map { .bool($0 != edit) } ?? .null, "selectedQuality": edit.quality.map { .int($0.rawValue) } ?? .null, "bestQuality": .int(VideoEdit.Quality.best(size).rawValue),
            "levels": .list(VideoEdit.Quality.allCases.map { .record(["id": .int($0.rawValue), "resolution": .int($0.resolution)]) }),
        ])
    }
    func publish() {
        let value = record()
        for emit in emitters.values { emit(value) }
    }

    // MARK: Its windows

    private func openPaint() {
        surface.pause()
        guard let still = film(at: surface.position) else { return }
        var bare = PhotoEdit()
        bare.paint = edit.photo.paint
        editors.draw(still, edit: bare) { [weak self] result in
            guard let self, let paint = result?.edit.paint else { return }
            self.change { $0.photo.paint = paint }
        }
    }

    /// The picture at a time, of the size drawings are kept in.
    func film(at seconds: Double) -> PhotoPicture? { VideoFilm(path: path)?.still(at: seconds) ?? base }

    private func openCrop() {
        surface.pause()
        guard let still = film(at: surface.position) else { return }
        editors.cropStill = still
        let ccw = (4 - edit.photo.turns) % 4 * 90
        func value(_ c: CGRect?) -> Value { c.map { .record(["x": .num(Double($0.minX)), "y": .num(Double($0.minY)), "w": .num(Double($0.width)), "h": .num(Double($0.height))]) } ?? .null }
        let modal = editors.modals.open("media.video_crop", state: [
            "stillWidth": .int(still.width), "stillHeight": .int(still.height), "degrees": .int(ccw > 180 ? ccw - 360 : ccw), "mirrored": .bool(edit.photo.mirrored), "selection": value(edit.photo.crop),
        ], meta: ["fills": .bool(true)]) { [weak self] result in
            guard let self, case let .record(r)? = result else { return }
            var crop: CGRect?
            if case let .record(c)? = r["crop"], let x = c["x"]?.asDouble, let y = c["y"]?.asDouble, let w = c["w"]?.asDouble, let h = c["h"]?.asDouble { crop = CGRect(x: x, y: y, width: w, height: h) }
            let degrees = r["degrees"]?.asInt ?? 0
            self.change { $0.photo = PhotoEdit(turns: ((4 - degrees / 90) % 4 + 4) % 4, mirrored: r["mirrored"]?.isTruthy == true, crop: crop, paint: $0.photo.paint) }
        }
        editors.videoCropModal = modal
        editors.darken(modal)
        LoomTransaction.flush()
    }

    private func openTools() {
        surface.pause()
        guard let still = film(at: surface.position) else { return }
        editors.openTools(still, edit: edit, levels: levels) { [weak self] tools, tint in self?.change { $0.tools = tools; $0.tint = tint } }
    }

    static func tools(_ value: Value?) -> [VideoEdit.Tool: Int] {
        guard case let .record(r)? = value else { return [:] }
        var out: [VideoEdit.Tool: Int] = [:]
        for tool in VideoEdit.Tool.allCases { if let v = r[tool.rawValue]?.asInt, v != 0 { out[tool] = v } }
        return out
    }
    static func tint(_ value: Value?) -> VideoEdit.Tint {
        var tint = VideoEdit.Tint()
        guard case let .record(r)? = value else { return tint }
        func color(_ v: Value?) -> UInt32? { v?.asString.flatMap { UInt32($0, radix: 16) } }
        tint.shadowsColor = color(r["shadowsColor"])
        tint.shadowsIntensity = r["shadowsIntensity"]?.asInt ?? 50
        tint.highlightsColor = color(r["highlightsColor"])
        tint.highlightsIntensity = r["highlightsIntensity"]?.asInt ?? 50
        return tint
    }

    // MARK: The library

    func install(into libraries: LoomLibraries) {
        timeline.install(into: libraries)
        libraries.implementSource("videoEditor.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.record())
            return { [weak self] in self?.emitters.removeValue(forKey: id) }
        }
        func action(_ name: String, _ body: @escaping (VideoEditor, [Value]) -> Void) {
            libraries.implementAction("videoEditor." + name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        action("mute") { me, _ in
            me.edit.muted.toggle()
            me.surface.setMuted(me.edit.muted)
            if me.edit.muted {
                me.editors.modals.toast(me.editors.strings("EditVideo.Controller.MutedTooltip", fallback: "The sound is now muted, so the video will autoplay and loop like a GIF."))
                me.surface.play()
            }
            me.publish()
        }
        action("quality") { me, args in
            guard !me.isAnimation else { return }
            me.edit.quality = args.first?.text == "auto" ? nil : args.first.flatMap { Int($0.text) }.flatMap(VideoEdit.Quality.init)
            me.publish()
        }
        action("crop") { me, _ in me.openCrop() }
        action("paint") { me, _ in me.openPaint() }
        action("tools") { me, _ in me.openTools() }
        action("finish") { me, _ in me.close(); me.onFinish(me.edit) }
        action("cancelled") { me, _ in me.close() }
    }

    func close() { closing = true; surface.pause() }
    func media(_ name: String) -> LoomNativeControl? { name == "videoEditor:player" ? control : nil }
}

/// Shows and plays the edited video; a click plays or pauses it.
final class VideoSurface: DrawnView {
    private unowned let editor: VideoEditor
    private let photo = LoomCALayer()
    private let queue = DispatchQueue(label: "alkugram.video.editor", qos: .userInteractive)
    private let film: VideoFilm?
    private var sound: SoundPlayer?
    private var plan: VideoPlan?
    private var planKey: (edit: VideoEdit, size: CGSize)?
    private(set) var position: Double
    private(set) var isPlaying = false
    private var clock = (at: 0.0, since: 0.0)
    private var frame_: (image: LoomCGImage, time: Double)?
    private var waiting = false, wanted: Double?, turn = 0
    private var timer: DispatchSourceTimer?
    private var pressed = false

    init(_ editor: VideoEditor, scale: CGFloat) {
        self.editor = editor
        film = VideoFilm(path: editor.path)
        position = editor.edit.start
        super.init(scale: scale)
        layer?.insertSublayer(photo, at: 0)
        if editor.hasAudio { sound = SoundPlayer(path: editor.path) }
        sound?.setVolume(editor.edit.muted ? 0 : 1)
    }
    required init?(coder: NSCoder) { nil }
    deinit { timer?.cancel() }

    private var fitted: CGRect {
        let kept = editor.edit.seen(editor.size).size, k = min(bounds.width / kept.width, bounds.height / kept.height)
        let w = max(1, floor(kept.width * k)), h = max(1, floor(kept.height * k))
        return CGRect(x: floor((bounds.width - w) / 2), y: floor((bounds.height - h) / 2), width: w, height: h)
    }

    /// The plan for the view's size: at most 1280 a side.
    private func currentPlan() -> VideoPlan? {
        guard let film, bounds.width > 1, bounds.height > 1 else { return nil }
        var edit = editor.edit
        edit.start = 0; edit.end = 0; edit.muted = false; edit.quality = nil
        let box = fitted.size
        if let plan, let planKey, planKey.edit == edit, planKey.size == box { return plan }
        let kept = edit.seen(editor.size).size
        // A story's canvas is filled whatever the video's own size.
        let k = min(edit.story == nil ? 1 : 1000, box.width * scale / kept.width, 1280 / max(kept.width, kept.height))
        plan = VideoPlan(edit, turned: film.turned, display: editor.size, width: max(1, Int(kept.width * k)), height: max(1, Int(kept.height * k)), still: editor.base, colors: edit.colors(levels: editor.levels))
        planKey = (edit, box)
        return plan
    }

    override func setFrameSize(_ newSize: CGSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { self.changed() }
    }

    /// The edit or the size changed.
    func changed() { if !isPlaying { show(position) }; redraw() }

    /// Stops at a time; only the newest of many asked for is decoded.
    func show(_ seconds: Double) {
        position = seconds
        wanted = seconds
        fetch()
    }

    private func fetch() {
        guard !waiting, let seconds = wanted, let film, let plan = currentPlan() else { return }
        waiting = true
        wanted = nil
        let end = editor.duration
        queue.async { [weak self] in
            film.seek(seconds)
            var made = film.next(plan)
            if made == nil { film.seek(max(0, end - 0.3)); while let next = film.next(plan) { made = next } }
            DispatchQueue.main.async {
                guard let self else { return }
                self.waiting = false
                if let made { self.present(made.pixels, plan) }
                if self.isPlaying { self.advance() } else { self.fetch() }
                LoomTransaction.flush()
            }
        }
    }

    private func present(_ pixels: [UInt8], _ plan: VideoPlan) {
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        photo.frame = fitted
        photo.contents = LoomCGImage.bgra(pixels, width: plan.width, height: plan.height)
        LoomCATransaction.commit()
    }

    // MARK: Playing

    private var now: Double {
        if let sound, !editor.edit.muted { return sound.position }
        return clock.at + ProcessInfo.processInfo.systemUptime - clock.since
    }

    func play() {
        guard !isPlaying, film != nil else { return }
        if position < editor.edit.start || position >= editor.edit.end - 0.5 { position = editor.edit.start }
        isPlaying = true
        defer { onPlaying?() }
        clock = (position, ProcessInfo.processInfo.systemUptime)
        if !editor.edit.muted { sound?.seek(position); sound?.play() }
        editor.timeline.play(from: position)
        wanted = position
        turn += 1
        fetch()
        redraw()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 1.0 / 60)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    func pause() {
        guard isPlaying else { return }
        position = min(editor.edit.end, max(editor.edit.start, now))
        stop()
        editor.timeline.setPosition(position)
        redraw()
    }

    private func stop() {
        isPlaying = false
        defer { onPlaying?() }
        timer?.cancel()
        timer = nil
        turn += 1
        frame_ = nil
        sound?.pause()
    }

    /// `volume`: how loud the sound is written, 0 to 1.5; 1 is as it is.
    func setMuted(_ muted: Bool, volume: Double = 1) {
        let was = isPlaying
        if was { pause() }
        sound?.setVolume(muted ? 0 : volume.squareRoot())
        if was { play() }
    }

    private func tick() {
        guard isPlaying else { return }
        let time = now
        if let next = frame_, next.time <= time + 0.004 {
            frame_ = nil
            LoomCATransaction.begin()
            LoomCATransaction.setDisableActions(true)
            photo.frame = fitted
            photo.contents = next.image
            LoomCATransaction.commit()
            LoomTransaction.flush()
            advance()
        }
        if time >= editor.edit.end - 0.01 {
            stop()
            position = editor.edit.start
            if editor.isAnimation { play() } else {
                editor.timeline.setPosition(position)
                show(position)
                redraw()
            }
        }
    }

    /// Decodes the next picture ahead of its time.
    private func advance() {
        guard isPlaying, !waiting, frame_ == nil, let film, let plan = currentPlan() else { return }
        waiting = true
        let turn = turn, time = now
        queue.async { [weak self] in
            film.skip(to: time - 0.02)
            let made = film.next(plan).flatMap { frame in LoomCGImage.bgra(frame.pixels, width: plan.width, height: plan.height).map { ($0, frame.time) } }
            DispatchQueue.main.async {
                guard let self else { return }
                self.waiting = false
                if self.turn == turn, let made { self.frame_ = made } else { self.fetch() }
            }
        }
    }

    // MARK: The play button and the pointer

    /// No play button of its own: its owner has one.
    var isPlain = false
    var onPlaying: (() -> Void)?

    override func draw(_ canvas: Canvas, _ m: Matrix) {
        guard !isPlaying, !isPlain else { return }
        let c = m(CGPoint(x: fitted.midX, y: fitted.midY)), k = m.a, circle = PathBuilder(), q = 0.5523 * 30 * k, r = 30 * k
        circle.moveTo(c.x + r, c.y)
        circle.cubicTo(c.x + r, c.y + q, c.x + q, c.y + r, c.x, c.y + r)
        circle.cubicTo(c.x - q, c.y + r, c.x - r, c.y + q, c.x - r, c.y)
        circle.cubicTo(c.x - r, c.y - q, c.x - q, c.y - r, c.x, c.y - r)
        circle.cubicTo(c.x + q, c.y - r, c.x + r, c.y - q, c.x + r, c.y)
        circle.close()
        canvas.fillPath(circle, false, Color(r: 0, g: 0, b: 0, a: 0.5))
        let arrow = PathBuilder()
        arrow.moveTo(c.x - 8 * k, c.y - 12 * k); arrow.lineTo(c.x + 13 * k, c.y); arrow.lineTo(c.x - 8 * k, c.y + 12 * k); arrow.close()
        canvas.fillPath(arrow, false, Color(r: 1, g: 1, b: 1, a: 1))
        canvas.strokePath(arrow, Color(r: 1, g: 1, b: 1, a: 1), PaintRenderer.style(2 * k), .identity)
    }

    override func mouseDown(with event: LoomInputEvent) { pressed = fitted.contains(point(event)) }
    override func mouseUp(with event: LoomInputEvent) {
        if pressed, fitted.contains(point(event)) { if isPlaying { pause() } else { play() } }
        pressed = false
    }
}

/// The still under the tools' sliders; held down, it shows the video as it was.
final class VideoToolsPreview: LoomPlatformView {
    private let picture = LoomCALayer()
    private let still: PhotoPicture, edit: VideoEdit, levels: VideoEdit.Levels?
    private var shown = CGSize(width: 16, height: 9)
    private var busy = false, next: VideoEdit?
    var changed: (Value) -> Void = { _ in }

    init(_ edit: VideoEdit, levels: VideoEdit.Levels?, still: PhotoPicture) {
        self.still = PhotoEdit().render(still, limit: 1280) ?? still
        self.edit = edit
        self.levels = levels
        super.init(frame: .zero)
        layer?.addSublayer(picture)
        render(edit.tools, edit.tint, original: false)
    }
    required init?(coder: NSCoder) { nil }

    func render(_ tools: [VideoEdit.Tool: Int], _ tint: VideoEdit.Tint, original: Bool) {
        var edit = edit
        edit.tools = original ? [:] : tools
        edit.tint = original ? .init() : tint
        next = edit
        work()
    }

    private func work() {
        guard !busy, let edit = next else { return }
        busy = true
        next = nil
        let still = still, levels = levels
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let kept = edit.photo.kept(still.size).size
            let plan = VideoPlan(edit, turned: 0, display: still.size, width: max(1, Int(kept.width)), height: max(1, Int(kept.height)), still: nil, colors: edit.colors(levels: levels))
            // One to one: the plan decodes at the still's own size.
            let pixels = plan.decodeWidth == still.width && plan.decodeHeight == still.height ? plan.compose(still.pixels) : nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                if let pixels {
                    self.shown = CGSize(width: plan.width, height: plan.height)
                    self.picture.contents = LoomCGImage.bgra(pixels, width: plan.width, height: plan.height)
                    self.place()
                }
                self.work()
                LoomTransaction.flush()
            }
        }
    }

    private func place() {
        let k = min(bounds.width / shown.width, bounds.height / shown.height), w = max(1, floor(shown.width * k)), h = max(1, floor(shown.height * k))
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        picture.frame = CGRect(x: floor((bounds.width - w) / 2), y: floor((bounds.height - h) / 2), width: w, height: h)
        LoomCATransaction.commit()
    }
    override func setFrameSize(_ newSize: CGSize) { super.setFrameSize(newSize); place() }
    override func mouseDownCanMoveWindow(at point: CGPoint) -> Bool { false }
    override func mouseDown(with event: LoomInputEvent) { changed(.bool(true)) }
    override func mouseUp(with event: LoomInputEvent) { changed(.bool(false)) }
}

extension PhotoEditors {
    /// Opens the video editor; `done` gets the edit with the file being written from it, or the untouched video's path when
    /// nothing is changed any more.
    public func openVideo(_ path: String, edit: VideoEdit? = nil, done: @escaping (_ file: OutgoingFile) -> Void) {
        openVideo(path, edit: edit, most: nil) { editor, edit in
            guard edit.changes(editor.duration) else { if let file = OutgoingFile(path: path) { done(file) }; return }
            if let file = OutgoingFile.edited(editor, edit) { done(file) }
        }
    }

    /// A video photo: the middle square of what is kept, without sound, at most AvatarScene.longest seconds.
    func squareVideo(_ path: String, done: @escaping (PhotoFile?) -> Void) {
        guard let film = VideoFilm(path: path) else { done(nil); return }
        var edit = VideoEdit(duration: min(film.duration, AvatarScene.longest))
        edit.photo.crop = edit.photo.middleSquare(film.size)
        openVideo(path, edit: edit, most: AvatarScene.longest) { editor, edit in
            var edit = edit
            edit.muted = true
            edit.end = min(edit.end, edit.start + AvatarScene.longest)
            edit.quality = .low
            edit.photo.crop = edit.photo.middleSquare(editor.size)
            guard let file = OutgoingFile.edited(editor, edit) else { done(nil); return }
            let still = PhotoFile.temporary("jpg"), picture = file.picture(box: AvatarScene.side)
            DispatchQueue.global(qos: .userInitiated).async {
                let drawn = picture.map { am_write_jpeg(still, $0.pixels, Int32($0.width), Int32($0.height), 90) == 0 } ?? false, written = file.isWritten
                DispatchQueue.main.async {
                    done(drawn && written ? PhotoFile(video: file.path, still: still) : nil)
                    LoomTransaction.flush()
                }
            }
        }
    }

    /// A picture or a video of the user's as a photo of an account or a chat.
    public func photo(_ path: String, done: @escaping (PhotoFile?) -> Void) {
        let kind = OutgoingFile(path: path)?.kind
        if kind == .video || kind == .gif {
            squareVideo(path) { [modals, strings] photo in
                if photo == nil { modals.toast(strings("UnknownError", fallback: "An error occurred. Please try again later.")) }
                done(photo)
            }
        } else {
            square(path) { done($0.map { PhotoFile(path: $0) }) }
        }
    }

    private func openVideo(_ path: String, edit: VideoEdit?, most: Double?, finish: @escaping (VideoEditor, VideoEdit) -> Void) {
        guard let editor = VideoEditor(path: path, edit: edit, editors: self) else {
            modals.toast(strings("UnknownError", fallback: "An error occurred. Please try again later."))
            return
        }
        if let most {
            editor.timeline.limit(least: 1, most: most)
            editor.initial = nil // the square is no edit of the user's to go back to
        }
        editor.onFinish = { [unowned editor] in finish(editor, $0) }
        let modal = modals.open("media.video_editor", meta: ["fills": .bool(true)], libraries: ["videoEditor", "videoTrim"], implement: { editor.install(into: $0) }) { _ in
            editor.close()
            LoomTransaction.flush()
        }
        darken(modal)
        modal?.view.media = { [weak editor] element, _ in editor?.media(element.style.image) }
        modal?.view.updateNow()
        videoEditor = editor
        trims = editor.timeline
        videoModal = modal
        LoomTransaction.flush()
    }

    /// Colours of a picture or a video: "Enhance", exposure, … and the tints (media.video_tools.loom).
    func openTools(_ still: PhotoPicture, edit: VideoEdit, levels: VideoEdit.Levels?, done: @escaping ([VideoEdit.Tool: Int], VideoEdit.Tint) -> Void) {
        let preview = VideoToolsPreview(edit, levels: levels, still: still)
        func hex(_ c: UInt32?) -> Value { .string(c.map { String(format: "%06x", $0) } ?? "none") }
        let tools = Value.record(Dictionary(uniqueKeysWithValues: VideoEdit.Tool.allCases.map { ($0.rawValue, .int(edit.tools[$0] ?? 0)) }))
        let tint = Value.record(["shadowsColor": hex(edit.tint.shadowsColor), "shadowsIntensity": .int(edit.tint.shadowsIntensity), "highlightsColor": hex(edit.tint.highlightsColor), "highlightsIntensity": .int(edit.tint.highlightsIntensity)])
        let modal = modals.open("media.video_tools", state: ["tools": tools, "tint": tint, "initialTools": tools, "initialTint": tint], meta: ["fills": .bool(true)], libraries: ["videoTools"], implement: { libraries in
            libraries.implement("videoTools.tools") { _ in .list(VideoEdit.Tool.allCases.map { .record(["id": .string($0.rawValue), "min": .int($0.least), "max": .int(100)]) }) }
            libraries.implement("videoTools.swatches") { args in
                let colors = args.first?.asString == "highlights" ? VideoEdit.Tint.highlightsColors : VideoEdit.Tint.shadowsColors
                return .list([.record(["id": .string("none"), "color": .string("#00000000")])] + colors.map { .record(["id": hex($0), "color": .string("#" + String(format: "%06x", $0))]) })
            }
            libraries.implement("videoTools.valueText") { args in
                let share = Double(args.first?.asInt ?? 0) / Double(max(1, args.count > 1 ? args[1].asInt ?? 100 : 100))
                return .string(share == 0 ? "" : String(format: share > 0 ? "+%0.2f" : "%0.2f", share))
            }
            libraries.implementAction("videoTools.render") { args, call in
                if args.count > 2 { preview.render(VideoEditor.tools(args[0]), VideoEditor.tint(args[1]), original: args[2].isTruthy) }
                call.reply()
            }
        }) { result in
            guard case let .record(r)? = result else { return }
            done(VideoEditor.tools(r["tools"]), VideoEditor.tint(r["tint"]))
        }
        darken(modal)
        modal?.view.media = { element, changed in
            guard element.style.image.hasPrefix("videoTools:preview") else { return nil }
            preview.changed = changed
            return EmbeddedView(preview)
        }
        modal?.view.updateNow()
        LoomTransaction.flush()
    }

    /// `videoTrim:…` and `videoCrop:still:<degrees>:<mirrored>`.
    public func image(_ name: String) -> LoomCGImage? {
        if name.hasPrefix("videoTrim:") { return trims?.image(name) ?? coverTrims?.image(name) }
        let parts = name.split(separator: ":")
        guard parts.count == 4, let still = cropStill, let degrees = Int(parts[2]) else { return nil }
        let shown = PhotoEdit(turns: ((4 - degrees / 90) % 4 + 4) % 4, mirrored: parts[3] == "1", crop: nil).render(still, limit: 1920)
        return shown.flatMap { LoomCGImage.bgra($0.pixels, width: $0.width, height: $0.height) }
    }
}

extension OutgoingFile {
    /// The file an edit makes: known at once, written meanwhile.
    static func edited(_ editor: VideoEditor, _ edit: VideoEdit) -> OutgoingFile? {
        let folder = folder.appendingPathComponent(UUID().uuidString), size = edit.outputSize(editor.size)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = ((editor.path as NSString).lastPathComponent as NSString).deletingPathExtension + ".mp4"
        let render = VideoRender(edit, of: editor.path, film: editor.film, still: editor.base, levels: editor.levels, to: folder.appendingPathComponent(name).path)
        // The first picture, as it will be.
        let k = min(1, 800 / Double(max(size.width, size.height)))
        let plan = VideoPlan(edit, turned: editor.film.turned, display: editor.size, width: max(1, Int(Double(size.width) * k)), height: max(1, Int(Double(size.height) * k)), still: editor.base, colors: edit.colors(levels: editor.levels))
        editor.film.seek(edit.start)
        let poster = editor.film.next(plan).flatMap { PhotoPicture(pixels: $0.pixels, width: plan.width, height: plan.height) }
        let file = OutgoingFile(render: render, name: name, animated: edit.muted && editor.hasAudio, width: size.width, height: size.height, duration: edit.end - edit.start, poster: poster)
        file.film = (editor.path, edit)
        return file
    }
}
