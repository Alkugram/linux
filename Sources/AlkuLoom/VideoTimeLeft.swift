import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore

/// The label of a video that plays in its message: the time that is left (ChatLoomDrawnVisualVideo.accessoryText), in the
/// same pill as a resting video's length. `videoLeft:<seconds>|<clip>` in the cell's own `live` slot, so that the row is not
/// made anew each second.
final class VideoTimeLeftLayer: LoomHostedLayer {
    static let prefix = "videoLeft:"
    static let height: CGFloat = 18
    let layer = LoomCALayer()
    /// As wide as its words; the host gives `layer` the slot's size.
    let pill = LoomCALayer()
    private let words = LoomCALayer()
    private var name = "", clip = "", length = 0, scale: CGFloat = 2
    private(set) var shown = ""

    static func name(_ clip: String, seconds: Int) -> String { "\(prefix)\(seconds)|\(clip)" }

    init() {
        pill.backgroundColor = LoomCGColor(red: 0, green: 0, blue: 0, alpha: 0.6)
        pill.cornerRadius = Self.height / 2
        words.contentsGravity = .resize
        pill.addSublayer(words)
        layer.addSublayer(pill)
    }

    var playsMedia: Bool { false }
    func setPlayable(_ playable: Bool) {}
    func hosted(in view: LoomPlatformView?) {}

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        show(element.style.image, scale: scale)
    }

    func show(_ name: String, scale: CGFloat) {
        guard name != self.name || scale != self.scale, let bar = name.firstIndex(of: "|") else { return }
        if name != self.name { shown = "" }
        (self.name, self.scale) = (name, scale)
        length = Int(name[..<bar].dropFirst(Self.prefix.count)) ?? 0
        clip = String(name[name.index(after: bar)...])
        follow(clip, at: nil, of: 0)
    }

    /// The clip shows its picture for `time`. True when the label changed.
    @discardableResult
    func follow(_ clip: String, at time: Double?, of duration: Double) -> Bool {
        guard clip == self.clip else { return false }
        let left = time.map { duration > 0 ? Int(max(0, min(duration, duration - $0))) : length } ?? length
        let text = ChatHistoryLibrary.duration(left)
        guard text != shown, time != nil || shown.isEmpty else { return false }
        shown = text
        draw(text)
        return true
    }

    private func draw(_ text: String) {
        guard let layout = try? FontSystem.createTextLayout(text) else { return }
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(10 * scale), 400, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return }
        let width = ceil(CGFloat(line.width) / scale), w = Int(width * scale), h = Int(Self.height * scale)
        guard w > 0, let canvas = Canvas(width: w, height: h) else { return }
        let baseline = (Double(h) + Double(line.ascent) - Double(line.descent)) / 2
        for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, 0, baseline.rounded()), LoomLinux.Color(r: 1, g: 1, b: 1, a: 1)) }
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        pill.frame = CGRect(x: 0, y: 0, width: width + 12, height: Self.height)
        words.contentsScale = scale
        words.frame = CGRect(x: 6, y: 0, width: width, height: Self.height)
        words.contents = LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
        LoomCATransaction.commit()
    }
}
