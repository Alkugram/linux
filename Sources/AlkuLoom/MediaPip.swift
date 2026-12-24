import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// A video that plays on in a small window over the others after the viewer closed (PIPVideoWindow.swift): the viewer's own
/// player with a picture layer of its own, and the small controls of the Mac's `gallery.video.loom` (its `isPipMode`).
public final class MediaPip {
    public let layer = ViewerVideoLayer()
    public let item: HistoryMessage
    let video: ViewerVideo
    let viewer: MediaViewer
    // The viewer's pages, for the way back.
    let chatId: Int64, items: [HistoryMessage], index: Int, alone: Int64?
    private var emitters: [UUID: (Value) -> Void] = [:]
    /// Controls show while the pointer is over the window.
    public var controlsHidden = true { didSet { if controlsHidden != oldValue { publish() } } }
    /// It waits for a video in the viewer to end (pausepip).
    private var isHeld = false
    public var pixelSize = CGSize(width: 480, height: 270)
    /// The small window's buttons.
    public var onClose: (() -> Void)?, onExpand: (() -> Void)?

    init(_ viewer: MediaViewer, item: HistoryMessage, video: ViewerVideo) {
        (self.viewer, self.item, self.video) = (viewer, item, video)
        (chatId, items, index, alone) = (viewer.chatId, viewer.items, viewer.index, viewer.aloneId)
        video.layer = layer
        video.onFrame = { [weak viewer] in viewer?.onRedraw?() }
        video.onProgress = { [weak self] in self?.publish() }
        video.onFailure = { [weak self] in self?.onClose?() }
        video.pixelSize = { [weak self] in self?.pixelSize ?? CGSize(width: 480, height: 270) }
    }

    public var isPlaying: Bool { video.playing }
    public var position: Double { video.position }

    // MARK: - Sizes

    /// The video's, as it is shown.
    public var videoSize: CGSize {
        let media = MediaViewer.media(item)
        return CGSize(width: max(1, media?.width ?? 16), height: max(1, media?.height ?? 9))
    }
    private static func filled(_ size: CGSize, _ side: CGFloat) -> CGSize {
        let k = side / min(size.width, size.height)
        return CGSize(width: (size.width * k).rounded(), height: (size.height * k).rounded())
    }
    /// makeKeyAndOrderFront: 250 points, or 30 % of the screen's width, on the shorter side.
    public static func size(_ video: CGSize, screen: CGSize) -> CGSize { filled(video, min(250, screen.width * 0.3)) }
    public static func leastSize(_ video: CGSize) -> CGSize { filled(video, 120) }
    /// The size nearest to one the user made that has the video's shape (the Mac's window keeps `aspectRatio` itself).
    public static func shaped(_ size: CGSize, _ video: CGSize, screen: CGSize) -> CGSize {
        let least = leastSize(video), most = min(screen.width / video.width, screen.height / video.height) * video.width
        let width = min(max(size.width, least.width), max(least.width, most))
        return CGSize(width: width.rounded(), height: (width * video.height / video.width).rounded())
    }
    /// Where a window goes that was let go partly outside the screen (findAndMoveToCorner): 30 points inside. The Mac leaves the
    /// top alone, for there its menu bar is.
    public static func corner(_ window: CGRect, screen: CGRect) -> CGPoint {
        var origin = window.origin
        if window.maxX > screen.maxX { origin.x = screen.maxX - window.width - 30 }
        if window.maxY > screen.maxY { origin.y = screen.maxY - window.height - 30 }
        if window.minX < screen.minX { origin.x = screen.minX + 30 }
        return origin
    }

    // MARK: - Playing

    public func pause() { video.pause(); publish() }
    /// Another video opened in the viewer; it goes on when that is closed.
    public func hold() { if video.playing { isHeld = true; pause() } }
    public func release() { if isHeld, !video.playing { video.play(); publish() }; isHeld = false }
    public func close() { video.stop(); layer.layer.contents = nil }

    func publish() {
        let state = viewer.videoState(of: video, item, pip: true, hidden: controlsHidden)
        for emit in emitters.values { emit(state) }
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("galleryVideo.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.viewer.videoState(of: self.video, self.item, pip: true, hidden: self.controlsHidden))
            return { [weak self] in self?.emitters[id] = nil }
        }
        func action(_ name: String, _ body: @escaping (MediaPip, [Value]) -> Void) {
            libraries.implementAction("galleryVideo." + name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        action("playOrPause") { pip, _ in pip.isHeld = false; pip.video.toggle(); pip.publish() }
        action("seek") { pip, args in if let time = args.first?.asDouble { pip.video.seek(time); pip.publish() } }
        action("setVolume") { pip, args in
            guard let volume = args.first?.asDouble else { return }
            pip.viewer.volume = volume
            pip.video.volume = volume
            pip.publish()
        }
        action("togglePip") { pip, _ in pip.onExpand?() }
        action("closePip") { pip, _ in pip.onClose?() }
        // The window moves itself (VideoPip+Host.swift).
        for name in ["movePipWindow", "scrubStart", "scrub", "scrubEnd", "toggleFullscreen", "showOptions", "showAdMenu", "invokeAd", "copyAdInfo", "showAdAbout", "reportAd", "disableAds", "showPremiumNoAds", "nextAd"] {
            action(name) { _, _ in }
        }
    }
}

extension MediaViewer {
    /// The panel's picture-in-picture button: the video goes on in a window of its own and the viewer closes.
    func openPip() {
        guard let item = current, let video, let onPip else { return }
        self.video = nil
        let pip = MediaPip(self, item: item, video: video)
        close()
        print("alkugram: viewer: the video goes on in the small window")
        onPip(pip)
    }

    /// Back from the small window: the viewer as it was, with the video where it is now.
    public func open(_ pip: MediaPip) {
        if isOpen { close() }
        (chatId, items, index, aloneId) = (pip.chatId, pip.items, pip.index, pip.alone)
        isOpen = true
        reset()
        adopted = pip.video
        onOpen?(true)
        show()
        print("alkugram: viewer: back from the small window at \(Int(pip.video.position)) s")
    }
}
