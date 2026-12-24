import Foundation

/// Where the small round video stands in its window (chat.instant_video_pip.loom, whose y runs upwards; here it runs down).
public struct RoundPipPlace: Equatable {
    public static let side: CGFloat = 200
    public var right = true, top = true

    public init(right: Bool = true, top: Bool = true) { (self.right, self.top) = (right, top) }

    /// Its corner: 20 points from the side, 130 from the top or 100 from the bottom.
    public func point(in size: CGSize) -> CGPoint {
        CGPoint(x: right ? size.width - Self.side - 20 : 20, y: top ? 130 : size.height - Self.side - 100)
    }

    /// Outside the window beside that corner, where it comes from and leaves to.
    public func outside(of size: CGSize) -> CGPoint { CGPoint(x: right ? size.width : -Self.side, y: point(in: size).y) }

    /// The corner nearest to a video let go at `point`.
    public static func nearest(to point: CGPoint, in size: CGSize) -> RoundPipPlace {
        RoundPipPlace(right: point.x + side / 2 > size.width / 2, top: point.y + side / 2 < size.height / 2)
    }

    /// It fades as it is dragged over the window's side; under a half, letting go stops it.
    public static func opacity(x: CGFloat, in width: CGFloat) -> CGFloat {
        x + side > width ? max(0, 1 - (x + side - width) / side) : x < 0 ? max(0, 1 + x / side) : 1
    }
}
