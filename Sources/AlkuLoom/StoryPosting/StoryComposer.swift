import AlkuCore
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI

/// A new story before it is sent: a photo or a video laid on the upright canvas, moved, zoomed, cropped, trimmed, muted,
/// drawn on and coloured, with a caption and a time to live (the editor of the Mac's StoryCreationController). "Next"
/// hands it over as a StoryDraft for StoryPrivacyPage.
public final class StoryComposer {
    public let path: String
    private let editors: PhotoEditors
    private let strings: Strings
    private let modals: ModalHost
    /// Its caption: the host puts it on the field of `captionView` (alkugram.preview.caption.loom).
    public let caption = ComposerField()
    private let captionView: LoomView?
    private let captionControl: EmbeddedView?
    public private(set) weak var modal: Modal?
    /// A photo as it came, what was cut from it, and the result; a video's editor.
    private var original: PhotoPicture?
    private var cut = PhotoEdit()
    private(set) var picture: PhotoPicture?
    private var levels: VideoEdit.Levels?
    private(set) var video: VideoEditor?
    private let strip = VideoTrimTimeline(id: "timeline")
    private var photoEdit = VideoEdit(duration: 1)
    private(set) lazy var canvas = StoryCanvas(self, scale: editors.scale)
    private lazy var canvasControl = EmbeddedView(canvas)
    public private(set) var period = 24
    private var captionHeight = 37.0
    private var busy = false
    private var changed = false
    /// The second of the video whose picture is its cover; nil: the first.
    public private(set) var cover: Double?
    /// Where stories are kept to be finished later, and the one this is.
    private let drafts: StoryDrafts?
    private var draft: StoryDrafts.Draft?

    /// The result is no story (a bot's preview): no caption, time to live, links or music.
    public var isPicture = false
    /// Next was pressed.
    public var onNext: (StoryDraft) -> Void = { _ in }
    /// Asks what to do with what was made: keep it as a draft, throw it away, or (nil) go on.
    public enum Leaving { case save, discard }
    public var onLeave: (@escaping (Leaving?) -> Void) -> Void = { $0(.discard) }
    /// The buttons for a sticker and a link: the host asks for one and gives it to `add`.
    public var onSticker: () -> Void = {}
    public var onLink: () -> Void = {}
    /// The button for its music: the host asks for a file, or what to do with the one there is.
    public var onMusic: () -> Void = {}
    /// The menu of what lies on the canvas, at a point of the window.
    public var onElementMenu: (StoryElement, CGPoint) -> Void = { _, _ in }
    /// A caption someone else suggests (a mini app).
    public func setCaption(_ text: String) { caption.set(FormattedText(text)) }
    /// The caption's emoji button.
    public var onEmoji: () -> Void = {}
    /// Saves the finished file.
    public var onSave: (String) -> Void = { _ in }
    /// The file is no picture or video that can be read.
    public var onFailed: () -> Void = {}

    public init(path: String, editors: PhotoEditors, strings: Strings, captionView: LoomView?, drafts: StoryDrafts? = nil, draft: StoryDrafts.Draft? = nil) {
        self.path = path
        self.drafts = drafts
        self.draft = draft
        self.editors = editors
        self.strings = strings
        modals = editors.modals
        self.captionView = captionView
        captionControl = captionView.map(EmbeddedView.init)
        captionView?.runtime.set("ph", .string(strings("PreviewSender.CaptionPlaceholder", fallback: "Add a caption...")))
        if let draft { period = draft.period }
        let updated = captionView?.onUpdate
        captionView?.onUpdate = { [weak self, weak captionView] metrics in
            updated?(metrics)
            guard let self, case let .record(size)? = captionView?.runtime.value(of: "geo"), let height = size["height"]?.asDouble else { return }
            let next = max(37, min(115, height + 10))
            if abs(next - self.captionHeight) > 0.5 { self.captionHeight = next; self.publish() }
        }
    }

    /// The edit with its place on the canvas, whatever is edited.
    var edit: VideoEdit { video?.edit ?? photoEdit }
    /// The placed picture's size.
    var size: CGSize { video?.size ?? picture?.size ?? CGSize(width: 9, height: 16) }
    var isReady: Bool { video != nil || picture != nil }

    func change(_ body: (inout VideoEdit) -> Void) {
        changed = true
        if let video { video.change(body) } else { body(&photoEdit); canvas.show() }
    }

    // MARK: Opening

    /// Opens the window at once and reads the file behind it.
    public func open() {
        modal = modals.open("alkugram.story.composer", libraries: ["videoTrim"], implement: { [strip] in strip.install(into: $0) }) { [self] _ in
            video?.close()
            preview = nil
        }
        guard let modal else { return }
        editors.darken(modal)
        modal.onKey = { [weak self] code in
            guard let self, let selected = self.selected else { return false }
            switch code {
            case 51, 117: self.edit(selected, "delete")
            case 53: self.select(nil)
            default: return false
            }
            return true
        }
        modal.onEmit = { [weak self] name, args in if name == "story" { self?.act(args.first?.asString ?? "", args.count > 1 ? args[1] : .null) } }
        modal.view.media = { [weak self] element, _ in
            switch element.style.image {
            case "storyCreation:stage": return self?.canvasControl
            case "storyCreation:caption": return self?.captionControl
            default: return nil
            }
        }
        publish()
        modal.view.updateNow()
        let path = path
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // A video's first frame reads as a picture too.
            let kind = OutgoingFile(path: path)?.kind
            let picture = kind == .video || kind == .gif ? nil : OutgoingFile.editable(path)
            DispatchQueue.main.async {
                self?.show(picture)
                LoomTransaction.flush()
            }
        }
    }

    private func show(_ picture: PhotoPicture?) {
        guard let modal, !modal.closing else { return }
        if let picture {
            original = picture
            cut = draft?.cut ?? cut
            take(cut.isEmpty ? picture : cut.render(picture) ?? picture)
            if let draft { photoEdit = draft.edit }
        } else if let film = VideoEditor(path: path, edit: nil, editors: editors, timeline: strip), let still = film.base {
            strip.limit(least: 1, most: 60)
            if let draft { film.change { $0 = draft.edit }; cover = draft.cover } else { film.change { $0.end = min(60, film.duration); $0.story = StoryPlace(still) } }
            strip.update(duration: film.duration, trimStart: film.edit.start, trimEnd: film.edit.end, position: film.edit.start)
            film.surface.isPlain = true
            film.surface.onPlaying = { [weak self] in self?.publish(); self?.follow() }
            editors.trims = strip
            video = film
            canvas.take(film.surface)
            strip.onWidth()
        } else {
            onFailed()
            modal.finish(nil)
            return
        }
        if let draft { caption.set(draft.text) }
        publish()
        modal.view.updateNow()
        if let video { video.surface.play() } else { canvas.show() }
        hear()
    }

    private func take(_ picture: PhotoPicture) {
        self.picture = picture
        levels = VideoEdit.Levels(picture)
        var place = StoryPlace(picture)
        place.paint = photoEdit.story?.paint ?? Paint()
        place.elements = photoEdit.story?.elements ?? []
        photoEdit.story = place
    }

    func publish() {
        modal?.view.runtime.set("s", .record([
            "post": .bool(!isPicture), "video": .bool(video != nil), "ready": .bool(isReady), "playing": .bool(video?.surface.isPlaying == true), "muted": .bool(video?.edit.muted == true),
            "sound": .bool(video?.hasAudio == true), "music": .bool(music != nil), "period": .int(period), "captionHeight": .num(captionHeight), "cover": .bool(cover != nil), "busy": .bool(busy || !isReady), "status": .string(""),
        ]))
    }

    /// Makes the photo on its canvas; what it gives may run on another thread.
    func composed(_ width: Int, _ height: Int, paint: Bool = true, posting: Bool = false) -> (() -> PhotoPicture?)? {
        guard let picture else { return nil }
        var edit = photoEdit
        if posting { edit.story = edit.story?.posted }
        let levels = levels
        return { picture.story(edit, levels: levels, width: width, height: height, paint: paint) }
    }

    // MARK: What its buttons do

    /// What a click on that button does.
    public func press(_ name: String) { act(name, .null) }

    func act(_ name: String, _ value: Value) {
        guard !busy || name == "close" else { return }
        switch name {
        case "close": close()
        case "period":
            period = value.asInt ?? 24
            changed = true
            publish()
        case "play": togglePlaying()
        case "mute":
            guard let video else { return }
            change { $0.muted.toggle() }
            video.surface.setMuted(video.edit.muted, volume: music?.ownVolume ?? 1)
            publish()
        case "crop": crop()
        case "cover": chooseCover()
        case "emoji": onEmoji()
        case "sticker": onSticker()
        case "link": onLink()
        case "music": onMusic()
        case "delete": if let selected { edit(selected, "delete") }
        case "draw": draw(typing: false)
        case "text": draw(typing: true)
        case "tools": tools()
        case "save": finish(posting: false) { [weak self] in self?.save($0) }
        case "next": finish { [weak self] in self?.onNext($0) }
        default: break
        }
    }

    func togglePlaying() {
        guard let surface = video?.surface else { if let preview { preview.isPlaying ? preview.pause() : preview.play() }; return }
        if surface.isPlaying { surface.pause() } else { surface.play() }
    }

    private func close() {
        guard isReady, changed || caption.content.trimmed != (draft?.text ?? FormattedText()).trimmed else { modal?.finish(nil); return }
        video?.surface.pause()
        onLeave { [weak self] in
            guard let self, let choice = $0 else { return }
            if choice == .save { self.keep(); return }
            if let draft = self.draft { self.drafts?.remove(draft.id) }
            self.modal?.finish(nil)
        }
    }

    /// Keeps it as a draft and closes.
    private func keep() {
        guard let drafts else { return }
        var new = StoryDrafts.Draft(file: "", edit: edit)
        if let draft { new.id = draft.id }
        new.caption = caption.content.json
        new.period = period
        new.cut = cut
        new.cover = cover
        let source = path
        busy = true
        publish()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let saved = try? drafts.save(new, from: source)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.publish()
                if saved != nil { self.modal?.finish(nil) } else { self.modals.info(text: self.strings("StoryCreationController.SaveDraftFailed")) }
                LoomTransaction.flush()
            }
        }
    }

    /// The story is on its way: its draft goes once the file is written, which may still be read from it.
    public func posted(_ story: StoryDraft) {
        guard let draft, let drafts else { return }
        DispatchQueue.global(qos: .utility).async {
            guard story.media.wait() else { return }
            drafts.remove(draft.id)
        }
    }

    // MARK: Its music

    public var music: StoryMusic? { edit.music }
    private var preview: SoundPlayer?
    private var clock: Timer?
    /// How long the music may be: as long as the video, or a minute under a photo.
    public var musicLimit: Double { video.map { $0.edit.end - $0.edit.start } ?? 60 }
    public var isVideo: Bool { video != nil }

    public func setMusic(_ music: StoryMusic?) {
        guard music != self.music else { hear(); return }
        change { $0.music = music }
        hear()
        publish()
    }

    /// The window with the part that is heard; `new`: a file just chosen.
    public func editMusic(_ new: StoryMusic? = nil) {
        guard isReady, let music = new ?? music else { return }
        let page = StoryMusicPage(music, limit: musicLimit, own: video?.hasAudio == true && !edit.muted, editors: editors, strings: strings)
        hush()
        page.open { [weak self] in self?.setMusic($0 ?? self?.music) }
        musicPage = page
    }
    private(set) weak var musicPage: StoryMusicPage?

    /// Stops the preview while a window over the composer plays its own.
    func hush() { video?.surface.pause(); preview?.pause() }

    /// Plays the music under what is seen.
    private func hear() {
        clock?.invalidate()
        clock = nil
        preview = nil
        video?.surface.setMuted(edit.muted, volume: music?.ownVolume ?? 1)
        guard let music, let player = SoundPlayer(path: music.path) else { return }
        player.setVolume(music.volume.squareRoot())
        player.seek(music.start)
        preview = player
        if let video { if video.surface.isPlaying { player.play() } else { video.surface.play() } } else { player.play() }
        clock = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] timer in if let self { self.follow() } else { timer.invalidate() } }
    }

    /// Keeps the sound where the picture is, and a photo's between its ends.
    private func follow() {
        guard let preview, let music else { return }
        guard let video else {
            if preview.position > music.end - 0.05 || preview.ended { preview.seek(music.start); preview.play() }
            return
        }
        guard video.surface.isPlaying else { preview.pause(); return }
        let place = music.start + video.surface.position - video.edit.start
        if abs(preview.position - place) > 0.35 { preview.seek(place) }
        if !preview.isPlaying, place < preview.duration { preview.play() }
    }

    // MARK: What lies on it

    public var elements: [StoryElement] { edit.story?.elements ?? [] }
    /// The one with the frame.
    public private(set) var selected: Int?

    func select(_ id: Int?) {
        guard selected != id else { return }
        selected = id
        canvas.frameChanged()
        // The Delete key is its own then.
        if id != nil { captionView?.window?.makeFirstResponder(nil) }
    }

    /// Puts something new in the middle, or a little lower when there is something already.
    public func add(_ content: StoryElement.Content) {
        guard isReady, modal?.closing == false else { return }
        let all = elements
        var new = StoryElement(id: (all.map(\.id).max() ?? 0) + 1, content)
        while all.contains(where: { abs($0.center.y - new.center.y) < 0.02 && abs($0.center.x - new.center.x) < 0.02 }), new.center.y < 0.8 { new.center.y += 0.08 }
        change { $0.story?.elements.append(new) }
        select(new.id)
    }

    /// What it shows becomes something else; its place and look stay.
    public func replace(_ id: Int, _ content: StoryElement.Content) { alter(id) { $0.content = content } }

    func alter(_ id: Int, _ body: (inout StoryElement) -> Void) {
        guard let at = elements.firstIndex(where: { $0.id == id }) else { return }
        change { if $0.story?.elements.indices.contains(at) == true { body(&$0.story!.elements[at]) } }
        canvas.frameChanged()
    }

    public func move(_ id: Int, to center: CGPoint) { alter(id) { $0.center = center } }

    /// The menu's choices.
    public func edit(_ id: Int, _ what: String) {
        guard let element = elements.first(where: { $0.id == id }) else { return }
        switch what {
        case "look": alter(id) { $0.nextLook() }
        case "flip": alter(id) { $0.mirrored.toggle() }
        case "delete":
            if selected == id { select(nil) }
            change { $0.story?.elements.removeAll { $0.id == id } }
        case "copy":
            var new = element
            new.id = (elements.map(\.id).max() ?? 0) + 1
            new.center = CGPoint(x: min(0.95, new.center.x + 0.05), y: min(0.95, new.center.y + 0.05))
            change { $0.story?.elements.append(new) }
            select(new.id)
        case "forward":
            change { edit in
                guard let at = edit.story?.elements.firstIndex(where: { $0.id == id }), at + 1 < edit.story!.elements.count else { return }
                edit.story?.elements.swapAt(at, at + 1)
            }
        default: break
        }
    }

    private func fill(_ story: inout StoryDraft) {
        story.areas = elements.compactMap(\.area)
        story.stickers = Array(Set(elements.compactMap { $0.sticker?.file })).sorted()
    }

    // MARK: The cover

    private func chooseCover() {
        guard let video else { return }
        video.surface.pause()
        let window = StoryCover(path: video.path, edit: video.edit, levels: video.levels, at: cover, editors: editors, strings: strings)
        window?.open { [weak self] time in
            guard let self, let time else { return }
            self.setCover(time)
        }
        coverWindow = window
    }
    private(set) weak var coverWindow: StoryCover?

    func setCover(_ time: Double) {
        cover = time
        changed = true
        publish()
    }

    /// In the file that is sent: a cover outside the kept part is none.
    private var coverInFile: Double {
        guard let cover, let edit = video?.edit, cover >= edit.start, cover <= edit.end else { return 0 }
        return max(0, min(cover - edit.start, edit.end - edit.start - 0.1))
    }

    private func sayFailed() { modals.toast(strings("Story.PrivacyModalController.MediaPreparationFailed", fallback: "This media could not be prepared.")) }

    private func crop() {
        guard let original else { return }
        editors.open(original, edit: cut) { [weak self] result in
            guard let self, let result, let picture = result.edit.render(result.picture) else { return }
            self.cut = result.edit
            self.changed = true
            self.take(picture)
            self.canvas.show()
            self.publish()
        }
    }

    /// The canvas as it is, without its drawings, for the drawing window.
    private func still(_ done: @escaping (PhotoPicture) -> Void) {
        video?.surface.pause()
        let w = Int(StoryPlace.photo.width), h = Int(StoryPlace.photo.height)
        let make: () -> PhotoPicture?
        if let video {
            let edit = video.edit, levels = video.levels, frame = video.film(at: video.surface.position)
            make = { frame?.story(edit, levels: levels, width: w, height: h, paint: false) }
        } else {
            make = composed(w, h, paint: false) ?? { nil }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let picture = make()
            DispatchQueue.main.async {
                if let picture { done(picture) }
                LoomTransaction.flush()
            }
        }
    }

    private func draw(typing: Bool) {
        still { [weak self] still in
            guard let self else { return }
            var bare = PhotoEdit()
            bare.paint = self.edit.story?.paint ?? Paint()
            self.editors.draw(still, edit: bare, typing: typing) { [weak self] result in
                guard let paint = result?.edit.paint else { return }
                self?.change { $0.story?.paint = paint }
            }
        }
    }

    private func tools() {
        // Colours are chosen on the canvas as it was before them.
        var plain = edit
        plain.tools = [:]
        plain.tint = .init()
        video?.surface.pause()
        let source = video.flatMap { $0.film(at: $0.surface.position) } ?? picture
        guard let still = source?.story(plain, levels: nil, width: 720, height: 1280) else { return }
        var colors = VideoEdit(duration: 1)
        colors.tools = edit.tools
        colors.tint = edit.tint
        editors.openTools(still, edit: colors, levels: video?.levels ?? levels) { [weak self] tools, tint in self?.change { $0.tools = tools; $0.tint = tint } }
    }

    // MARK: The file

    /// The file to send: a photo is ready, a video is being written.
    private func finish(posting: Bool = true, _ done: @escaping (StoryDraft) -> Void) {
        if let video {
            video.surface.pause()
            var edit = video.edit
            if posting { edit.story = edit.story?.posted }
            let folder = OutgoingFile.folder.appendingPathComponent(UUID().uuidString)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let render = VideoRender(edit, of: video.path, film: video.film, still: video.base, levels: video.levels, to: folder.appendingPathComponent("story.mp4").path)
            var story = StoryDraft(media: .init(video: render, duration: edit.end - edit.start, isAnimation: edit.music == nil && (edit.muted || !video.hasAudio)), caption: caption.content.trimmed, period: period)
            story.cover = coverInFile
            fill(&story)
            done(story)
            return
        }
        guard let make = composed(Int(StoryPlace.photo.width), Int(StoryPlace.photo.height), posting: posting) else { return }
        busy = true
        publish()
        let music = music
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let path = make().flatMap { OutgoingFile.write(.init(pixels: $0.pixels, width: $0.width, height: $0.height, turned: false), quality: 90) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.publish()
                if let path {
                    var media = StoryDraft.Media(photo: path)
                    if let music {
                        let render = VideoRender(picture: path, music: music, to: (path as NSString).deletingPathExtension + ".mp4")
                        media = .init(video: render, duration: music.length, isAnimation: false)
                    }
                    var story = StoryDraft(media: media, caption: self.caption.content.trimmed, period: self.period)
                    self.fill(&story)
                    done(story)
                } else { self.sayFailed() }
                LoomTransaction.flush()
            }
        }
    }

    private func save(_ draft: StoryDraft) {
        busy = true
        publish()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let written = draft.media.wait()
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.publish()
                if written { self.onSave(draft.media.path) } else { self.sayFailed() }
                LoomTransaction.flush()
            }
        }
    }
}

/// The story as it will be; a drag moves what is on it, the wheel zooms, a click plays or pauses a video.
final class StoryCanvas: LoomPlatformView {
    private unowned let composer: StoryComposer
    private let scale: CGFloat
    private let photo = LoomCALayer()
    private weak var surface: VideoSurface?
    private var waiting = false, again = false
    private var last = CGPoint.zero, moved = false
    private lazy var frame_ = StoryElementFrame(composer, scale: scale)
    /// What the pointer holds: the picture, an element, or its handle (the element as it was, and the pointer's turn and
    /// distance from its middle then).
    private enum Grip { case picture, element(Int, wasSelected: Bool), turn(StoryElement, Double, Double), nothing }
    private var grip = Grip.picture
    /// Where the pointer took the element, from its middle.
    private var held = CGPoint.zero

    init(_ composer: StoryComposer, scale: CGFloat) {
        self.composer = composer
        self.scale = max(1, scale)
        super.init(frame: .zero)
        layer?.masksToBounds = true
        layer?.cornerRadius = 19
        layer?.addSublayer(photo)
        addSubview(frame_)
    }
    required init?(coder: NSCoder) { nil }

    /// The chosen element changed, or another is.
    func frameChanged() { frame_.redraw() }

    func take(_ surface: VideoSurface) {
        self.surface = surface
        addSubview(surface)
        surface.frame = bounds
        frame_.removeFromSuperview()
        addSubview(frame_)
    }

    override func setFrameSize(_ newSize: CGSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        surface?.frame = bounds
        frame_.frame = bounds
        show()
    }

    /// Draws the photo again; while one is being made, only the newest state is made after it.
    func show() {
        guard surface == nil, bounds.width >= 1 else { return }
        guard !waiting else { again = true; return }
        let k = min(1, bounds.width * scale / StoryPlace.photo.width)
        guard let make = composer.composed(max(1, Int((StoryPlace.photo.width * k).rounded())), max(1, Int((StoryPlace.photo.height * k).rounded()))) else { return }
        waiting = true
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let image = make().flatMap { LoomCGImage.bgra($0.pixels, width: $0.width, height: $0.height) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.waiting = false
                LoomCATransaction.begin()
                LoomCATransaction.setDisableActions(true)
                self.photo.frame = self.bounds
                self.photo.contents = image
                LoomCATransaction.commit()
                if self.again { self.again = false; self.show() }
                LoomTransaction.flush()
            }
        }
    }

    // MARK: The pointer (all of it: the video's view has none of its own here)

    override func hitTest(_ point: CGPoint) -> LoomCoreView? { frame.contains(point) ? self : nil }
    override func mouseDownCanMoveWindow(at point: CGPoint) -> Bool { false }
    private func point(_ event: LoomInputEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    private func share(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / bounds.width, y: p.y / bounds.height) }

    private func element(at p: CGPoint) -> StoryElement? { composer.elements.last { $0.contains(share(p)) } }

    override func mouseDown(with event: LoomInputEvent) {
        last = point(event)
        moved = false
        if let id = composer.selected, let element = composer.elements.first(where: { $0.id == id }) {
            let grips = StoryElementFrame.grips(element, in: bounds.size)
            if hypot(last.x - grips.delete.x, last.y - grips.delete.y) < 14 { grip = .nothing; composer.edit(id, "delete"); return }
            if hypot(last.x - grips.turn.x, last.y - grips.turn.y) < 14 {
                let c = CGPoint(x: element.center.x * bounds.width, y: element.center.y * bounds.height)
                grip = .turn(element, atan2(Double(last.y - c.y), Double(last.x - c.x)), max(4, hypot(Double(last.x - c.x), Double(last.y - c.y))))
                return
            }
        }
        if let element = element(at: last) {
            grip = .element(element.id, wasSelected: composer.selected == element.id)
            held = CGPoint(x: share(last).x - element.center.x, y: share(last).y - element.center.y)
            composer.select(element.id)
        } else if composer.selected != nil {
            grip = .nothing
            composer.select(nil)
        } else {
            grip = .picture
        }
    }

    override func mouseDragged(with event: LoomInputEvent) {
        let p = point(event), dx = p.x - last.x, dy = p.y - last.y
        guard composer.isReady, moved || hypot(dx, dy) > 3 else { return }
        moved = true
        last = p
        switch grip {
        case .picture, .nothing:
            let size = composer.size, box = bounds.size
            composer.change { $0.story?.move(Double(dx / box.width), Double(dy / box.height), size) }
        case let .element(id, _):
            // The middle of the canvas holds it a little.
            func settle(_ v: CGFloat) -> CGFloat { abs(v - 0.5) < 0.012 ? 0.5 : min(1, max(0, v)) }
            let to = CGPoint(x: settle(share(p).x - held.x), y: settle(share(p).y - held.y))
            composer.alter(id) { $0.center = to }
        case let .turn(element, angle, distance):
            let c = CGPoint(x: element.center.x * bounds.width, y: element.center.y * bounds.height)
            var turned = element.rotation + atan2(Double(p.y - c.y), Double(p.x - c.x)) - angle
            // Straight, when it is nearly.
            let near = (turned / (.pi / 2)).rounded() * .pi / 2
            if abs(turned - near) < 0.05 { turned = near }
            turned = turned.truncatingRemainder(dividingBy: 2 * .pi)
            let scale = StoryCanvas.scale(element.scale * hypot(Double(p.x - c.x), Double(p.y - c.y)) / distance)
            composer.alter(element.id) { $0.rotation = turned; $0.scale = scale }
        }
    }
    static func scale(_ v: Double) -> Double { min(4, max(0.2, v)) }

    override func mouseUp(with event: LoomInputEvent) {
        guard !moved else { return }
        switch grip {
        case .picture: composer.togglePlaying()
        // A second click changes its look, as on the Mac.
        case let .element(id, wasSelected): if wasSelected { composer.edit(id, "look") }
        case .turn, .nothing: break
        }
    }

    override func rightMouseDown(with event: LoomInputEvent) {
        guard let element = element(at: point(event)) else { return }
        composer.select(element.id)
        composer.onElementMenu(element, event.locationInWindow)
    }

    override func scrollWheel(with event: LoomInputEvent) {
        guard composer.isReady else { return }
        let p = point(event), size = composer.size, box = bounds.size, k = event.hasPreciseScrollingDeltas ? 1.0 : 30.0, by = exp(Double(event.scrollingDeltaY) * k / 200)
        if let element = element(at: p), element.id == composer.selected { composer.alter(element.id) { $0.scale = StoryCanvas.scale($0.scale * by) }; return }
        composer.change { $0.story?.zoom(by: by, at: CGPoint(x: p.x / box.width, y: p.y / box.height), size) }
    }
}

/// The frame around the chosen element: dashes, a handle that turns and sizes it, and one that takes it away.
final class StoryElementFrame: DrawnView {
    private unowned let composer: StoryComposer

    init(_ composer: StoryComposer, scale: CGFloat) {
        self.composer = composer
        super.init(scale: scale)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }

    /// The frame's corners in a canvas of that size.
    private static func corners(_ e: StoryElement, in size: CGSize) -> [CGPoint] {
        let k = Double(size.width) / Double(StoryPlace.photo.width), room = 8 / max(0.01, k * e.scale), box = e.box.insetBy(dx: -room, dy: -room)
        let m = e.matrix.then(Matrix(k, 0, 0, k, 0, 0))
        return [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)].map { m($0) }
    }

    /// Both stay on the canvas.
    static func grips(_ e: StoryElement, in size: CGSize) -> (turn: CGPoint, delete: CGPoint) {
        let c = corners(e, in: size)
        func inside(_ p: CGPoint) -> CGPoint { CGPoint(x: min(size.width - 10, max(10, p.x)), y: min(size.height - 10, max(10, p.y))) }
        return e.mirrored ? (inside(c[3]), inside(c[1])) : (inside(c[2]), inside(c[0]))
    }

    override func draw(_ canvas: Canvas, _ m: Matrix) {
        guard let id = composer.selected, let element = composer.elements.first(where: { $0.id == id }) else { return }
        let white = Color(r: 1, g: 1, b: 1, a: 1), path = PathBuilder()
        for (i, p) in Self.corners(element, in: bounds.size).enumerated() {
            let q = m(p)
            if i == 0 { path.moveTo(q.x, q.y) } else { path.lineTo(q.x, q.y) }
        }
        path.close()
        canvas.strokePath(path, Color(r: 0, g: 0, b: 0, a: 0.35), .init(width: 2.5 * m.a, cap: .butt, join: .round, miter: 10, dashes: [], phase: 0), .identity)
        canvas.strokePath(path, white, .init(width: 1.5 * m.a, cap: .butt, join: .round, miter: 10, dashes: [6 * m.a, 5 * m.a], phase: 0), .identity)
        let grips = Self.grips(element, in: bounds.size)
        for (p, color) in [(grips.turn, Color(r: 0.243, g: 0.533, b: 0.969, a: 1)), (grips.delete, Color(r: 0.94, g: 0.27, b: 0.27, a: 1))] {
            canvas.fill(CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16), m, radius: 8, color)
            canvas.ring(CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16), m, 1.5, white)
        }
        let cross = PathBuilder(), d = grips.delete
        for (a, b) in [((-3.0, -3.0), (3.0, 3.0)), ((3.0, -3.0), (-3.0, 3.0))] {
            let from = m(CGPoint(x: d.x + a.0, y: d.y + a.1)), to = m(CGPoint(x: d.x + b.0, y: d.y + b.1))
            cross.moveTo(from.x, from.y)
            cross.lineTo(to.x, to.y)
        }
        canvas.strokePath(cross, white, PaintRenderer.style(1.6 * m.a), .identity)
    }
}
