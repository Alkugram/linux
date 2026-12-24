import Foundation

public struct LoomBackdropFilter: Equatable, Sendable {
    public var radius: CGFloat
    public var saturation: CGFloat
    public var brightness: CGFloat
    public var behindWindow: Bool

    public init(radius: CGFloat, saturation: CGFloat = 1, brightness: CGFloat = 0, behindWindow: Bool = false) {
        self.radius = radius
        self.saturation = saturation
        self.brightness = brightness
        self.behindWindow = behindWindow
    }
}
