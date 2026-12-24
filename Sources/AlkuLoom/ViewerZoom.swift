import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The viewer's picture grows out of the one in the chat and goes back into it (GalleryPageController.animateIn, animateOut and animate):
/// place and size in 0.25 seconds on the spring. The Mac fades the chat's picture into the viewer's on the way; both are the same
/// here, so it stays as it is. What is around it fades in 0.2 (GalleryViewer.show).
public final class ViewerZoom {
    static let seconds = 0.25, around = 0.2
    private let host: LoomCoreView, picture: LoomView
    /// Where a message's picture is to be seen, in the window; nil: it is not.
    private let place: (_ message: Int64) -> CGRect?

    public init(_ host: LoomCoreView, picture: LoomView, place: @escaping (_ message: Int64) -> CGRect?) {
        self.host = host
        self.picture = picture
        self.place = place
    }

    private var parts: [LoomCoreView] { host.subviews.filter { $0 !== picture && !$0.isHidden } }

    public func open(_ message: Int64) {
        guard Motion.allowed, host.window != nil else { return }
        picture.updateNow()
        for id in ["viewer.backdrop", "viewer.loading"] { Motion.fade(picture.layer(of: id), from: 0, seconds: Self.around) }
        for view in parts { Motion.fade(view.layer, from: 0, seconds: Self.around) }
        guard let element = picture.element(id: "viewer.picture"), let layer = picture.layer(of: "viewer.picture"), let from = place(message) else { return Motion.fade(picture.layer(of: "viewer.picture"), from: 0, seconds: Self.around) }
        let to = host.convert(picture.rect(of: element), from: picture)
        Self.zoom(layer, own: to, from: from, to: to)
    }

    /// Called while the viewer still shows the picture.
    public func close(_ message: Int64) {
        guard Motion.allowed, let above = host.superview, host.window != nil else { return }
        let element = picture.element(id: "viewer.picture"), target = place(message)
        guard let target, let element, let layer = picture.layer(of: "viewer.picture"), let root = picture.layer,
              let shot = HistoryMotion.picture(.init(layers: [layer], frame: picture.rect(of: element)), root) else { return Motion.fadeAway([host], in: above, seconds: Self.around) }
        layer.isHidden = true
        Motion.fadeAway([host], in: above, seconds: Self.around)
        layer.isHidden = false
        let from = above.convert(picture.rect(of: element), from: picture), view = PictureHost(frame: from)
        view.wantsLayer = true
        shot.frame = CGRect(origin: .zero, size: from.size)
        shot.opacity = 1
        view.layer?.addSublayer(shot)
        above.addSubview(view)
        guard let flying = view.layer else { return }
        Self.zoom(flying, own: from, from: from, to: above.convert(target, from: host), stays: true)
        Motion.after(Self.seconds) { [weak view] in view?.removeFromSuperview(); LoomTransaction.flush() }
    }

    /// A layer that stands at `own` is seen going from one rectangle to another.
    private static func zoom(_ layer: LoomCALayer, own: CGRect, from: CGRect, to: CGRect, stays: Bool = false) {
        guard own.width > 0, own.height > 0 else { return }
        func add(_ path: String, _ start: CGFloat, _ end: CGFloat, additive: Bool) {
            let animation = Motion.animation(path, from: Double(start), to: Double(end), seconds: seconds, .spring, additive: additive)
            if stays { animation.fillMode = .forwards; animation.isRemovedOnCompletion = false }
            layer.add(animation, forKey: "zoom." + path)
        }
        add("position.x", from.midX - own.midX, to.midX - own.midX, additive: true)
        add("position.y", from.midY - own.midY, to.midY - own.midY, additive: true)
        add("transform.scale.x", from.width / own.width, to.width / own.width, additive: false)
        add("transform.scale.y", from.height / own.height, to.height / own.height, additive: false)
    }
}
