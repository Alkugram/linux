import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// PieChart looks for its LoomView through the layers' delegates to count its numbers up; AppKit sets them, Loom's own
/// layers do not (it would look for ever). A page with a chart sets `view.layer.delegate = view`.
extension LoomView: LoomCALayerDelegate {}

/// The controls the Mac's host gives Loom's pages (`LoomUIContext.makeNativeControl`) and Loom does not draw itself:
/// StepSlider and ColorPicker, each a small Linux document.
public final class SettingsControls {
    private let theme: () -> LoomTheme
    private let localize: (String) -> String

    public init(theme: @escaping () -> LoomTheme, localize: @escaping (String) -> String) {
        self.theme = theme
        self.localize = localize
    }

    public func install(into context: inout LoomUIContext) {
        context.nativeControls.formUnion([.stepSlider, .colorPicker])
        context.makeNativeControl = { [self] element, changed in
            switch element.kind {
            case .stepSlider: return Host("alkugram.control.steps", theme: theme(), localize: localize, element) { _, args in changed(args.first ?? .null) }
            case .colorPicker: return Host("alkugram.control.color", theme: theme(), localize: localize, element) { host, args in
                let hsb = args.compactMap(\.asDouble)
                guard hsb.count == 3 else { return }
                let hex = Self.rgb(hsb[0], hsb[1], hsb[2])
                host.shown = hex
                changed(.string(hex))
            }
            default: return nil
            }
        }
    }

    final class Host: LoomNativeControl {
        final class Holder: LoomCoreView {
            var onSize: ((CGSize) -> Void)?
            override func layout() {
                super.layout()
                subviews.forEach { $0.frame = bounds }
                onSize?(bounds.size)
            }
        }
        let holder = Holder(frame: .zero)
        var view: LoomPlatformView { holder }
        /// The colour the picker shows, so that its own change does not come back rounded.
        var shown = ""
        private let page: LoomView?

        init(_ name: String, theme: LoomTheme, localize: @escaping (String) -> String, _ element: Element, _ changed: @escaping (Host, [Value]) -> Void) {
            var context = LoomUIContext(theme: theme, localize: localize)
            let libraries = LoomLibraries([])
            context.libraries = libraries
            page = (try? Screens.compile(name, libraries: libraries)).map { LoomView(document: $0, theme: theme, frame: .zero, native: context, trust: .app) }
            page?.backgroundToken = "clear"
            page?.onEmit = { [weak self] name, args in if name == "changed", let self { changed(self, args) } }
            if let page { holder.addSubview(page) }
            holder.onSize = { [weak self] size in
                self?.page?.runtime.set("w", .double(Double(size.width)))
                self?.page?.runtime.set("h", .double(Double(size.height)))
            }
            update(element, theme: theme, animated: false)
        }

        func update(_ element: Element, theme: LoomTheme, animated: Bool) {
            guard let page else { return }
            let style = element.style
            page.theme = theme
            if element.kind == .stepSlider {
                page.runtime.set("steps", style.steps)
                page.runtime.set("value", .double(style.value))
                page.runtime.set("titled", .bool(style.stepsTitled))
                page.runtime.set("markers", style.markers.asList.map { .list($0) } ?? .list([]))
                page.runtime.set("inset", .double(Double(style.padding.leading)))
            } else {
                let hex = style.markers.asString ?? ""
                guard hex != shown, let color = RGBA(hex) else { return }
                shown = hex
                let (h, s, b) = SettingsControls.hsb(color)
                // Grey has no hue: the bar stays where it was.
                if s > 0 { page.runtime.set("hue", .double(h)) }
                page.runtime.set("sat", .double(s))
                page.runtime.set("bri", .double(b))
            }
        }
    }

    // MARK: Colours

    static func hsb(_ c: RGBA) -> (Double, Double, Double) {
        let most = max(c.r, c.g, c.b), least = min(c.r, c.g, c.b), d = most - least
        guard d > 0 else { return (0, 0, most) }
        let h = most == c.r ? (c.g - c.b) / d : most == c.g ? 2 + (c.b - c.r) / d : 4 + (c.r - c.g) / d
        return (((h / 6).truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1), d / most, most)
    }

    static func channels(_ h: Double, _ s: Double, _ b: Double) -> (Double, Double, Double) {
        func f(_ n: Double) -> Double {
            let k = (n + h * 6).truncatingRemainder(dividingBy: 6)
            return b - b * s * max(0, min(k, 4 - k, 1))
        }
        return (f(5), f(3), f(1))
    }

    static func rgb(_ h: Double, _ s: Double, _ b: Double) -> String {
        let (r, g, l) = channels(h, s, b)
        return String(format: "#%02x%02x%02x", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((l * 255).rounded()))
    }

    /// The picker's pictures: "colorPicker:square:<hue 0–360>" and "colorPicker:hue".
    public static func image(_ name: String) -> LoomCGImage? {
        let parts = name.split(separator: ":")
        let square = parts.count > 2, hue = square ? (Double(parts[2]) ?? 0) / 360 : 0
        let w = 128, h = square ? 64 : 1
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let t = Double(x) / Double(w - 1)
            let (r, g, b) = square ? channels(hue, t, 1 - Double(y) / Double(h - 1)) : channels(t, 1, 1)
            let i = (y * w + x) * 4
            pixels[i] = UInt8(b * 255); pixels[i + 1] = UInt8(g * 255); pixels[i + 2] = UInt8(r * 255)
        } }
        return LoomCGImage.bgra(pixels, width: w, height: h)
    }
}
