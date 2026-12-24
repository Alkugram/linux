import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// Chooses the frame that stands for a story's video (the Mac's strings call it Story Cover): the frame under the
/// playhead of the video's strip, as it will be with what was done to it. For a story being made and for a posted one.
public final class StoryCover {
    private let film: VideoFilm, path: String, size: CGSize
    private let edit: VideoEdit?, levels: VideoEdit.Levels?
    private let editors: PhotoEditors, strings: Strings
    private let strip = VideoTrimTimeline(id: "cover")
    private let stage = StoryCoverStage()
    private lazy var control = EmbeddedView(stage)
    private let range: ClosedRange<Double>
    public private(set) var time: Double
    private var waiting = false, again = false
    private let queue = DispatchQueue(label: "alkugram.story.cover", qos: .userInteractive)
    public private(set) weak var modal: Modal?

    /// For a finished video. nil when the file cannot be read.
    public convenience init?(posted path: String, editors: PhotoEditors, strings: Strings) {
        self.init(path: path, edit: nil, levels: nil, at: nil, editors: editors, strings: strings)
    }

    /// `edit`: what the composer did to the video; nil for a finished one. nil when the file cannot be read.
    init?(path: String, edit: VideoEdit?, levels: VideoEdit.Levels?, at time: Double?, editors: PhotoEditors, strings: Strings) {
        guard let film = VideoFilm(path: path), film.duration > 0 else { return nil }
        self.film = film
        self.path = path
        self.edit = edit
        self.levels = levels
        self.editors = editors
        self.strings = strings
        size = film.size
        let start = edit?.start ?? 0
        // The very end has no picture of its own.
        range = start...max(start, min(edit?.end ?? film.duration, film.duration) - 0.1)
        self.time = min(range.upperBound, max(range.lowerBound, time ?? start))
    }

    /// `done` gets the second of the file, when Save Cover was pressed.
    public func open(_ done: @escaping (Double?) -> Void) {
        strip.limit(least: 0)
        strip.isTrimmingEnabled = false
        strip.update(duration: film.duration, trimStart: range.lowerBound, trimEnd: min(film.duration, range.upperBound + 0.1), position: time)
        strip.onWidth = { [weak self] in
            guard let self else { return }
            self.strip.loadThumbs(self.path, size: self.size, scale: self.editors.scale)
        }
        strip.onSeek = { [weak self] in self?.show($0) }
        editors.coverTrims = strip
        modal = editors.modals.open("alkugram.story.cover", title: strings("Story.CreationCoverController.StoryCover"), button: strings("Story.CreationCoverController.SaveCover"),
                                    libraries: ["videoTrim"], implement: { [strip] in strip.install(into: $0) }) { [self] value in
            done(value?.isTruthy == true ? time : nil)
        }
        modal?.onPrimary = { [weak self] in self?.modal?.finish(.bool(true)); return true }
        modal?.view.media = { [weak self] element, _ in element.style.image == "storyCover:stage" ? self?.control : nil }
        stage.onSize = { [weak self] in self?.draw() }
        modal?.view.updateNow()
        strip.onWidth()
        draw()
    }

    func show(_ seconds: Double) {
        time = min(range.upperBound, max(range.lowerBound, seconds))
        draw()
    }

    /// Only the newest place is drawn when the pointer is faster than the film.
    private func draw() {
        guard stage.bounds.width > 1 else { return }
        guard !waiting else { again = true; return }
        waiting = true
        let film = film, edit = edit, levels = levels, time = time, width = Int(stage.bounds.width * editors.scale), height = Int(stage.bounds.height * editors.scale)
        queue.async { [weak self] in
            var picture = film.still(at: time, limit: 1280)
            if let edit { picture = picture?.story(edit, levels: levels, width: width, height: height) }
            let image = picture.flatMap { LoomCGImage.bgra($0.pixels, width: $0.width, height: $0.height) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.waiting = false
                self.stage.show(image)
                if self.again { self.again = false; self.draw() }
                LoomTransaction.flush()
            }
        }
    }
}

final class StoryCoverStage: LoomPlatformView {
    private let photo = LoomCALayer()
    var onSize: () -> Void = {}

    init() {
        super.init(frame: .zero)
        layer?.masksToBounds = true
        layer?.addSublayer(photo)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ image: LoomCGImage?) {
        guard let image else { return }
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        // A finished story has the canvas's proportions, or nearly.
        let k = max(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height)), w = CGFloat(image.width) * k, h = CGFloat(image.height) * k
        photo.frame = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        photo.contents = image
        LoomCATransaction.commit()
    }

    override func setFrameSize(_ newSize: CGSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { onSize() }
    }
}
