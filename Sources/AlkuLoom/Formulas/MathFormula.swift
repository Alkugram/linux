import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore

/// A formula laid out: glyphs of Latin Modern Math, bars, and words in the system's font where that font has no letters for
/// them. x to the right, y upwards from the baseline.
public final class MathFormula {
    enum Item {
        case glyph(MathGlyph, scale: CGFloat, stretch: CGFloat)
        case bar(CGSize)
        case words(String, CGFloat)
    }

    let items: [(item: Item, at: CGPoint)]
    public let width: CGFloat
    public let ascent: CGFloat
    public let descent: CGFloat
    /// A formula in a line of its own.
    public let display: Bool
    /// What it was read from.
    public let source: String
    /// 1, or less for a formula made to fit.
    let scale: CGFloat

    init(items: [(item: Item, at: CGPoint)], width: CGFloat, ascent: CGFloat, descent: CGFloat, display: Bool, source: String, scale: CGFloat = 1) {
        self.items = items
        self.width = width
        self.ascent = ascent
        self.descent = descent
        self.display = display
        self.source = source
        self.scale = scale
    }

    private static let cache = NSCache<NSString, Kept>()
    private final class Kept { let formula: MathFormula?; init(_ formula: MathFormula?) { self.formula = formula } }

    /// nil: something in it is not known, and it is shown as it is written. `size`: the text's; formulas are 1.12 of it, as on
    /// the Mac.
    public static func make(_ source: String, size: CGFloat, display: Bool) -> MathFormula? {
        let key = "\(display):\(size):\(source)" as NSString
        if let kept = cache.object(forKey: key) { return kept.formula }
        var made: MathFormula?
        if let font = MathFont.shared, let node = MathParser.parse(source) {
            var layout = MathLayout(font: font, size: size * 1.12)
            if let box = try? layout.box(node, display ? .display : .text), box.width > 0, box.width.isFinite, box.ascent.isFinite, box.descent.isFinite, box.width < 20_000, box.ascent + box.descent < 4000 {
                made = MathFormula(items: box.items, width: ceil(box.width), ascent: max(0, box.ascent), descent: max(0, box.descent), display: display, source: source)
            }
        }
        cache.countLimit = 400
        cache.setObject(Kept(made), forKey: key)
        return made
    }

    /// The formula no wider than `room`: smaller, but not under two fifths.
    func fitted(_ room: CGFloat) -> MathFormula {
        guard width > room, room > 0 else { return self }
        let k = max(0.4, room / width)
        return MathFormula(items: items, width: min(room, ceil(width * k)), ascent: ascent * k, descent: descent * k, display: display, source: source, scale: scale * k)
    }

    var signature: String { "\(display):\(source)" }

    /// The formula alone, a point of room over and under it.
    func image(color: RGBA, scale: Int) -> LoomCGImage? {
        let w = Int(ceil(width)) * scale, h = (Int(ceil(ascent + descent)) + 2) * scale
        guard w > 0, h > 0, w * h < 16_000_000 else { return nil }
        let context = LoomCGContext(width: w, height: h)
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        draw(at: CGPoint(x: 0, y: ascent + 1), color: color, in: context)
        return context.makeImage()
    }

    /// Draws it with its baseline's beginning at `origin`, in a context whose y goes down.
    func draw(at origin: CGPoint, color: RGBA, in context: LoomCGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setFillColor(color.loom)
        for (item, at) in items {
            let x = origin.x + at.x * scale, y = origin.y - at.y * scale
            switch item {
            case let .bar(size): context.fill(CGRect(x: x, y: y - size.height * scale, width: size.width * scale, height: size.height * scale))
            case let .words(text, size):
                var style = LoomTextStyle(font: .systemFont(ofSize: size * scale), ink: .color(color.loom))
                style.kern = 0
                context.saveGState()
                context.translateBy(x: x, y: y)
                context.scaleBy(x: 1, y: -1)
                context.textMatrix = .identity // the text it is drawn into has turned it over already
                context.textPosition = .zero
                LoomTextLine(text, style: style).draw(in: context)
                context.restoreGState()
            case let .glyph(glyph, k, stretch):
                guard !glyph.steps.isEmpty else { continue }
                let s = k * scale
                func p(_ q: CGPoint) -> CGPoint { CGPoint(x: x + q.x * s * stretch, y: y - q.y * s) }
                var open = false
                for step in glyph.steps {
                    switch step {
                    case let .move(q):
                        if open { context.closePath() }
                        open = true
                        context.move(to: p(q))
                    case let .line(q): context.addLine(to: p(q))
                    case let .curve(a, b, q): context.addCurve(to: p(q), control1: p(a), control2: p(b))
                    }
                }
                if open { context.closePath() }
                context.fillPath()
            }
        }
    }
}

/// TeX's rules for setting a formula (Appendix G, with the MATH table's numbers), for what MathParser reads.
struct MathLayout {
    struct Unsupported: Error {}

    struct Box {
        var items: [(item: MathFormula.Item, at: CGPoint)] = []
        var width: CGFloat = 0
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        /// One character: its scripts stand by the font's own heights.
        var single = false
        var italic: CGFloat = 0
        /// Where an accent's middle stands.
        var accent: CGFloat?

        mutating func put(_ box: Box, x: CGFloat, y: CGFloat) {
            for (item, at) in box.items { items.append((item, CGPoint(x: at.x + x, y: at.y + y))) }
            ascent = max(ascent, box.ascent + y)
            descent = max(descent, box.descent - y)
        }
        mutating func bar(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
            items.append((.bar(CGSize(width: width, height: height)), CGPoint(x: x, y: y)))
            ascent = max(ascent, y + height)
            descent = max(descent, -y)
        }
    }

    let font: MathFont
    let size: CGFloat
    /// The height \middle's bars take, in the brackets now being set.
    private var fence: CGFloat?

    init(font: MathFont, size: CGFloat) {
        self.font = font
        self.size = size
    }

    private func points(_ style: MathStyle) -> CGFloat {
        switch style {
        case .display, .text: return size
        case .script: return size * font.constant("ScriptPercentScaleDown") / 100
        case .small: return size * font.constant("ScriptScriptPercentScaleDown") / 100
        }
    }
    private func number(_ name: String, _ style: MathStyle) -> CGFloat { font.constant(name) * points(style) / 1000 }
    private func smaller(_ style: MathStyle) -> MathStyle { style.rawValue < MathStyle.script.rawValue ? .script : .small }

    // MARK: - Characters

    private func box(_ glyph: MathGlyph, _ style: MathStyle) -> Box {
        let k = points(style) / 1000
        return Box(items: [(.glyph(glyph, scale: k, stretch: 1), .zero)], width: glyph.advance * k, ascent: glyph.top * k, descent: -glyph.bottom * k, single: true,
                   italic: font.italic(glyph) * k, accent: font.accent(glyph) * k)
    }

    private func character(_ c: Unicode.Scalar, _ style: MathStyle) throws -> Box {
        if let glyph = font.glyph(c) { return box(glyph, style) }
        return try words(String(c), style)
    }

    /// Upright words. The math font has only Latin and Greek letters: others come from the system's font.
    private func words(_ text: String, _ style: MathStyle) throws -> Box {
        guard text.utf16.count <= 400 else { throw Unsupported() }
        let glyphs = text.unicodeScalars.map { $0 == " " ? nil : font.glyph($0) }
        let known = zip(text.unicodeScalars, glyphs).allSatisfy { $0 == " " || $1 != nil }
        var out = Box()
        if known {
            for glyph in glyphs {
                guard let glyph else { out.width += points(style) / 3; continue }
                let one = box(glyph, style)
                out.put(one, x: out.width, y: 0)
                out.width += one.width
            }
        } else {
            let own = points(style) * 0.9, face = LoomShapedFont.systemFont(ofSize: own)
            out.items = [(.words(text, own), .zero)]
            out.width = LoomTextLine(text, style: LoomTextStyle(font: face)).width
            out.ascent = face.ascent * 0.8
            out.descent = face.descent
        }
        return out
    }

    /// A sign at least `height` tall: one of the font's sizes of it, else put together from its parts.
    private func tall(_ c: Unicode.Scalar, _ height: CGFloat, _ style: MathStyle) throws -> Box {
        guard let glyph = font.glyph(c) else { throw Unsupported() }
        let k = points(style) / 1000
        var last = glyph
        for name in [glyph.name] + font.variants(glyph) {
            guard let variant = font.glyph(named: name) else { continue }
            last = variant
            if variant.height * k >= height { return box(variant, style) }
        }
        let parts = font.assembly(glyph)
        guard !parts.isEmpty else { return box(last, style) }
        let least = font.constant("MinConnectorOverlap")
        var chosen: [MathFont.Part] = [], slack: CGFloat = 0
        for repeats in 0...200 {
            chosen = parts.flatMap { Array(repeating: $0, count: $0.extender ? repeats : 1) }
            guard chosen.count > 1 else { continue }
            let longest = chosen.reduce(0) { $0 + $1.advance } - least * CGFloat(chosen.count - 1)
            if longest * k >= height || repeats == 200 {
                slack = max(0, (longest - height / k) / CGFloat(chosen.count - 1))
                break
            }
        }
        var out = Box(), y: CGFloat = 0
        for (index, part) in chosen.enumerated() {
            guard let piece = font.glyph(named: part.glyph) else { throw Unsupported() }
            if index > 0 { y -= min(least + slack, max(least, min(chosen[index - 1].end, part.start))) }
            out.items.append((.glyph(piece, scale: k, stretch: 1), CGPoint(x: 0, y: (y - piece.bottom) * k)))
            out.width = max(out.width, piece.advance * k)
            y += part.advance
        }
        out.ascent = y * k
        return out
    }

    /// The box moved so that its middle is on the axis, where minus signs are.
    private func centered(_ box: Box, _ style: MathStyle) -> Box {
        let shift = number("AxisHeight", style) - (box.ascent - box.descent) / 2
        var out = Box(width: box.width, ascent: -.infinity, descent: -.infinity, single: false, italic: box.italic)
        out.put(box, x: 0, y: shift)
        return out
    }

    // MARK: - Lists

    private func kind(_ node: MathNode) -> MathClass? {
        switch node {
        case let .symbol(_, kind), let .classed(kind, _), let .sized(_, _, kind): return kind
        case .big, .word: return .op
        case .text, .root, .accent, .line, .brace, .box: return .ord
        case .fraction, .fenced, .table: return .inner
        case .bar: return .rel
        case let .scripts(base, _, _, _): return kind(base) ?? .ord
        case let .list(items): return items.count == 1 ? kind(items[0]) : .ord
        case .space, .style: return nil
        }
    }

    /// Between two neighbours, in mu; in scripts only some of it.
    private static func room(_ a: MathClass, _ b: MathClass, small: Bool) -> CGFloat {
        let thin: CGFloat = 3, medium: CGFloat = small ? 0 : 4, thick: CGFloat = small ? 0 : 5, soft: CGFloat = small ? 0 : 3
        switch (a, b) {
        case (.open, _), (.bin, .bin), (.bin, .rel), (.bin, .close), (.bin, .punct): return 0
        case (.punct, _): return soft
        case (.ord, .op), (.op, .op), (.op, .ord), (.close, .op), (.inner, .op): return thin
        case (.rel, .rel), (.rel, .close), (.rel, .punct), (.rel, .bin): return 0
        case (_, .rel), (.rel, _): return thick
        case (.op, .bin): return 0
        case (_, .bin), (.bin, _): return medium
        case (.ord, .inner), (.op, .inner), (.close, .inner), (.inner, .inner), (.inner, .ord), (.inner, .open), (.inner, .punct): return soft
        default: return 0
        }
    }

    private mutating func row(_ nodes: [MathNode], _ style: MathStyle, cramped: Bool) throws -> Box {
        // A change of style holds to the end of its group.
        var flat: [(node: MathNode, style: MathStyle, kind: MathClass?)] = []
        func spread(_ nodes: [MathNode], _ style: MathStyle) {
            for node in nodes {
                if case let .style(own, rest) = node {
                    if case let .list(items) = rest { spread(items, own) } else { spread([rest], own) }
                } else { flat.append((node, style, kind(node))) }
            }
        }
        spread(nodes, style)
        // A sign between nothing is no operator: the minus of −1.
        var before: MathClass?, place: Int?
        for i in flat.indices {
            guard let kind = flat[i].kind else { continue }
            if kind == .bin, before == nil || [.bin, .op, .rel, .open, .punct].contains(before!) { flat[i].kind = .ord }
            if [.rel, .close, .punct].contains(kind), before == .bin, let place { flat[place].kind = .ord }
            before = flat[i].kind
            place = i
        }
        if before == .bin, let place { flat[place].kind = .ord }
        var out = Box(), x: CGFloat = 0, last: MathClass?
        for (node, style, kind) in flat {
            if case let .space(em) = node { x += CGFloat(em) * points(style); continue }
            if let last, let kind { x += Self.room(last, kind, small: style.rawValue >= MathStyle.script.rawValue) * points(style) / 18 }
            let one = try box(node, style, cramped: cramped)
            out.put(one, x: x, y: 0)
            x += one.width
            if flat.count == 1 { out.single = one.single; out.italic = one.italic; out.accent = one.accent }
            if kind != nil { last = kind }
        }
        out.width = max(0, x)
        return out
    }

    // MARK: - Nodes

    mutating func box(_ node: MathNode, _ style: MathStyle, cramped: Bool = false) throws -> Box {
        switch node {
        case let .symbol(c, _): return try character(c, style)
        case let .big(c, _): return try big(c, style)
        case let .word(text, _), let .text(text): return try words(text, style)
        case let .list(items): return try row(items, style, cramped: cramped)
        case let .classed(_, inner): return try box(inner, style, cramped: cramped)
        case .style: return try row([node], style, cramped: cramped)
        case let .space(em): return Box(width: max(0, CGFloat(em) * points(style)))
        case let .fraction(over, under, rule, display): return try fraction(over, under, rule: rule, display.map { $0 ? .display : .text } ?? style, cramped: cramped)
        case let .root(inner, degree): return try root(inner, degree, style)
        case let .scripts(base, up, down, limits): return try scripts(base, up, down, limits, style, cramped: cramped)
        case let .fenced(open, inner, close): return try fenced(open, inner, close, style, cramped: cramped)
        case let .bar(c): return centered(try tall(c, fence ?? points(style), style), style)
        case let .sized(c, em, _): return centered(try tall(c, CGFloat(em) * points(style), style), style)
        case let .table(rows, table): return try self.table(rows, table, style)
        case let .accent(c, inner, wide): return try accent(c, inner, wide: wide, style)
        case let .line(inner, over):
            var out = try box(inner, style, cramped: over || cramped)
            let gap = number(over ? "OverbarVerticalGap" : "UnderbarVerticalGap", style), rule = number(over ? "OverbarRuleThickness" : "UnderbarRuleThickness", style)
            out.bar(x: 0, y: over ? out.ascent + gap : -out.descent - gap - rule, width: out.width, height: rule)
            out.single = false
            return out
        case let .brace(inner, over): return try brace(inner, over: over, style, cramped: cramped)
        case let .box(inner):
            let body = try box(inner, style, cramped: cramped), pad = points(style) * 0.3, rule = number("FractionRuleThickness", style)
            var out = Box(width: body.width + pad * 2)
            out.put(body, x: pad, y: 0)
            let bottom = -body.descent - pad, height = body.ascent + body.descent + pad * 2
            out.bar(x: 0, y: bottom, width: out.width, height: rule)
            out.bar(x: 0, y: bottom + height - rule, width: out.width, height: rule)
            out.bar(x: 0, y: bottom, width: rule, height: height)
            out.bar(x: out.width - rule, y: bottom, width: rule, height: height)
            return out
        }
    }

    private func big(_ c: Unicode.Scalar, _ style: MathStyle) throws -> Box {
        guard font.glyph(c) != nil else { throw Unsupported() }
        return centered(try tall(c, style == .display ? number("DisplayOperatorMinHeight", style) : 0, style), style)
    }

    private mutating func fraction(_ over: MathNode, _ under: MathNode, rule: Bool, _ style: MathStyle, cramped: Bool) throws -> Box {
        let inner: MathStyle = style == .display ? .text : smaller(style), display = style == .display
        let top = try box(over, inner, cramped: cramped), bottom = try box(under, inner, cramped: true)
        let axis = number("AxisHeight", style), thick = number("FractionRuleThickness", style)
        var up: CGFloat, down: CGFloat
        if rule {
            up = max(number(display ? "FractionNumeratorDisplayStyleShiftUp" : "FractionNumeratorShiftUp", style),
                     axis + thick / 2 + number(display ? "FractionNumDisplayStyleGapMin" : "FractionNumeratorGapMin", style) + top.descent)
            down = max(number(display ? "FractionDenominatorDisplayStyleShiftDown" : "FractionDenominatorShiftDown", style),
                       bottom.ascent + number(display ? "FractionDenomDisplayStyleGapMin" : "FractionDenominatorGapMin", style) + thick / 2 - axis)
        } else {
            up = number(display ? "StackTopDisplayStyleShiftUp" : "StackTopShiftUp", style)
            down = number(display ? "StackBottomDisplayStyleShiftDown" : "StackBottomShiftDown", style)
            let missing = number(display ? "StackDisplayStyleGapMin" : "StackGapMin", style) - (up - top.descent - (bottom.ascent - down))
            if missing > 0 { up += missing / 2; down += missing / 2 }
        }
        let pad = points(style) * 0.1, wide = max(top.width, bottom.width)
        var out = Box(width: wide + pad * 2)
        out.put(top, x: pad + (wide - top.width) / 2, y: up)
        out.put(bottom, x: pad + (wide - bottom.width) / 2, y: -down)
        if rule { out.bar(x: pad, y: axis - thick / 2, width: wide, height: thick) }
        return out
    }

    private mutating func root(_ inner: MathNode, _ degree: MathNode?, _ style: MathStyle) throws -> Box {
        let body = try box(inner, style, cramped: true), rule = number("RadicalRuleThickness", style)
        var gap = number(style == .display ? "RadicalDisplayStyleVerticalGap" : "RadicalVerticalGap", style)
        let sign = try tall("√", body.ascent + body.descent + gap + rule, style), height = sign.ascent + sign.descent
        gap += max(0, height - (body.ascent + body.descent + gap + rule)) / 2
        let top = body.ascent + gap + rule
        var out = Box(), x: CGFloat = 0
        if let degree {
            let small = try box(degree, .small)
            x = max(0, number("RadicalKernBeforeDegree", style) + small.width + number("RadicalKernAfterDegree", style))
            out.put(small, x: max(0, x - number("RadicalKernAfterDegree", style) - small.width), y: top - height + height * font.constant("RadicalDegreeBottomRaisePercent") / 100 + small.descent)
        }
        out.put(sign, x: x, y: top - sign.ascent)
        out.bar(x: x + sign.width, y: top - rule, width: body.width, height: rule)
        out.put(body, x: x + sign.width, y: 0)
        out.ascent += number("RadicalExtraAscender", style)
        out.width = x + sign.width + body.width
        return out
    }

    private mutating func scripts(_ base: MathNode, _ up: MathNode?, _ down: MathNode?, _ limits: Bool?, _ style: MathStyle, cramped: Bool) throws -> Box {
        var own = false, integral = false
        switch base {
        case let .big(_, over): own = over && style == .display; integral = !over
        case let .word(_, over): own = over && style == .display
        case let .scripts(_, _, _, inner): own = inner == true // the words over a brace
        default: break
        }
        if up == nil, down == nil { return try box(base, style, cramped: cramped) }
        let body = try box(base, style, cramped: cramped), inner = smaller(style)
        let over = try up.map { try box($0, inner, cramped: cramped) }, under = try down.map { try box($0, inner, cramped: true) }
        if limits ?? own {
            let wide = max(body.width, over?.width ?? 0, under?.width ?? 0)
            var out = Box(width: wide)
            out.put(body, x: (wide - body.width) / 2, y: 0)
            if let over { out.put(over, x: (wide - over.width) / 2 + body.italic / 2, y: body.ascent + max(number("UpperLimitGapMin", style) + over.descent, number("UpperLimitBaselineRiseMin", style))) }
            if let under { out.put(under, x: (wide - under.width) / 2 - body.italic / 2, y: -body.descent - max(number("LowerLimitGapMin", style) + under.ascent, number("LowerLimitBaselineDropMin", style))) }
            return out
        }
        var rise: CGFloat = 0, drop: CGFloat = 0
        if !body.single {
            rise = body.ascent - number("SuperscriptBaselineDropMax", inner)
            drop = body.descent + number("SubscriptBaselineDropMin", inner)
        }
        if let over { rise = max(rise, number(cramped ? "SuperscriptShiftUpCramped" : "SuperscriptShiftUp", style), over.descent + number("SuperscriptBottomMin", style)) }
        if let under {
            drop = max(drop, number("SubscriptShiftDown", style))
            if let over {
                let missing = number("SubSuperscriptGapMin", style) - (rise - over.descent - (under.ascent - drop))
                if missing > 0 {
                    drop += missing
                    let lift = number("SuperscriptBottomMaxWithSubscript", style) - (rise - over.descent)
                    if lift > 0 { rise += lift; drop -= lift }
                }
            } else { drop = max(drop, under.ascent - number("SubscriptTopMax", style)) }
        }
        var out = body
        out.single = false
        // An integral leans: what is under it goes in, what is over it stays out.
        let low = integral && under != nil ? body.width - body.italic : body.width, high = low + body.italic
        if let over { out.put(over, x: high, y: rise) }
        if let under { out.put(under, x: low, y: -drop) }
        out.width = max(over.map { high + $0.width } ?? 0, under.map { low + $0.width } ?? 0, body.width) + number("SpaceAfterScript", style)
        out.italic = 0
        return out
    }

    private mutating func fenced(_ open: Unicode.Scalar?, _ inner: MathNode, _ close: Unicode.Scalar?, _ style: MathStyle, cramped: Bool) throws -> Box {
        let outer = fence
        defer { fence = outer }
        fence = nil
        var body = try box(inner, style, cramped: cramped)
        let axis = number("AxisHeight", style), reach = max(body.ascent - axis, body.descent + axis) * 2
        let height = max(reach * 0.901, reach - points(style) * 0.5)
        if case let .list(items) = inner, items.contains(where: { if case .bar = $0 { return true } else { return false } }) {
            fence = height
            body = try box(inner, style, cramped: cramped)
        }
        var out = Box(), x: CGFloat = 0
        if let open {
            let sign = centered(try tall(open, height, style), style)
            out.put(sign, x: 0, y: 0)
            x = sign.width
        } else { x = points(style) * 0.12 }
        out.put(body, x: x, y: 0)
        x += body.width
        if let close {
            let sign = centered(try tall(close, height, style), style)
            out.put(sign, x: x, y: 0)
            x += sign.width
        } else { x += points(style) * 0.12 }
        out.width = x
        return out
    }

    private mutating func accent(_ c: Unicode.Scalar, _ inner: MathNode, wide: Bool, _ style: MathStyle) throws -> Box {
        let body = try box(inner, style, cramped: true), k = points(style) / 1000
        guard var glyph = font.glyph(c) else { throw Unsupported() }
        if wide { for name in font.wider(glyph) { if let wider = font.glyph(named: name), (wider.right - wider.left) * k <= body.width { glyph = wider } } }
        var out = body
        out.single = false
        let shift = body.ascent - min(body.ascent, number("AccentBaseHeight", style))
        // The glyph's own middle over the letter's.
        let stretch = wide && (glyph.right - glyph.left) * k < body.width * 0.8 ? body.width / ((glyph.right - glyph.left) * k) : 1
        let x = (body.accent ?? body.width / 2) - (glyph.left + glyph.right) / 2 * k * stretch
        out.items.append((.glyph(glyph, scale: k, stretch: stretch), CGPoint(x: x, y: shift)))
        out.ascent = max(out.ascent, glyph.top * k + shift)
        return out
    }

    private mutating func brace(_ inner: MathNode, over: Bool, _ style: MathStyle, cramped: Bool) throws -> Box {
        let body = try box(inner, style, cramped: cramped), k = points(style) / 1000
        guard var glyph = font.glyph(over ? "⏞" : "⏟") else { throw Unsupported() }
        for name in font.wider(glyph) { if let wider = font.glyph(named: name), (wider.right - wider.left) * k <= body.width { glyph = wider } }
        var out = body
        out.single = false
        let wide = (glyph.right - glyph.left) * k, stretch = body.width / max(1, wide), gap = points(style) * 0.15
        let y = over ? body.ascent + gap - glyph.bottom * k : -body.descent - gap - glyph.top * k
        out.items.append((.glyph(glyph, scale: k, stretch: stretch), CGPoint(x: -glyph.left * k * stretch, y: y)))
        out.ascent = max(out.ascent, y + glyph.top * k)
        out.descent = max(out.descent, -(y + glyph.bottom * k))
        return out
    }

    private mutating func table(_ rows: [[MathNode]], _ table: MathTable, _ style: MathStyle) throws -> Box {
        let cell: MathStyle = table.style == .script && style.rawValue >= MathStyle.script.rawValue ? .small : table.style == .text && style.rawValue > MathStyle.text.rawValue ? style : table.style
        let em = points(cell), columns = rows.map(\.count).max() ?? 0
        var cells: [[Box]] = [], widths = [CGFloat](repeating: 0, count: columns), heights: [(up: CGFloat, down: CGFloat)] = []
        for line in rows {
            // A paired cell begins as after an ordinary symbol: "&= x" keeps the room before the sign.
            var made: [Box] = []
            for (index, node) in line.enumerated() {
                made.append(try box(table.paired && index % 2 == 1 ? .list([.classed(.ord, .list([]))] + (Self.items(node))) : node, cell))
                widths[index] = max(widths[index], made[index].width)
            }
            heights.append((max(em * 0.84, made.map(\.ascent).max() ?? 0), max(em * 0.36, made.map(\.descent).max() ?? 0)))
            cells.append(made)
        }
        let between = table.style == .script ? em * 0.05 : em * 0.1
        let total = heights.reduce(0) { $0 + $1.up + $1.down } + between * CGFloat(max(0, rows.count - 1))
        var out = Box(), y = total / 2 + number("AxisHeight", style)
        let top = y
        for (index, line) in cells.enumerated() {
            y -= heights[index].up
            var x: CGFloat = 0
            for (column, box) in line.enumerated() {
                let side = table.paired ? (column % 2 == 0 ? MathTable.Side.right : .left) : table.sides.isEmpty ? .center : table.sides[min(column, table.sides.count - 1)]
                let slack = widths[column] - box.width
                out.put(box, x: x + (side == .left ? 0 : side == .right ? slack : slack / 2), y: y)
                x += widths[column] + room(after: column, table) * em
            }
            y -= heights[index].down + between
        }
        out.ascent = max(out.ascent, top)
        out.descent = max(out.descent, total - top)
        for column in widths.indices { out.width += widths[column] + (column == columns - 1 ? 0 : room(after: column, table) * em) }
        if !table.lines.isEmpty {
            let rule = number("FractionRuleThickness", style)
            var x: CGFloat = 0
            for column in 0...columns {
                if table.lines.contains(column) {
                    let place = column == 0 ? -em * 0.2 : column == columns ? out.width + em * 0.2 : x - room(after: column - 1, table) * em / 2
                    out.bar(x: place, y: top - total, width: rule, height: total)
                }
                if column < columns { x += widths[column] + room(after: column, table) * em }
            }
        }
        return out
    }

    private static func items(_ node: MathNode) -> [MathNode] { if case let .list(items) = node { return items } else { return [node] } }

    private func room(after column: Int, _ table: MathTable) -> CGFloat { table.paired && column % 2 == 0 ? 0 : CGFloat(table.gap) }
}
