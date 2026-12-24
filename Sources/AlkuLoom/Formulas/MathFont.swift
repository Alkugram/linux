import CFreeType
import Foundation

/// A glyph's outline and measures, in thousandths of the font's size, y upwards.
struct MathGlyph {
    enum Step {
        case move(CGPoint), line(CGPoint), curve(CGPoint, CGPoint, CGPoint)
    }
    var name: String
    var steps: [Step]
    var advance: CGFloat
    /// The outline's edges: its lowest and highest points.
    var bottom: CGFloat
    var top: CGFloat
    var left: CGFloat
    var right: CGFloat
    var height: CGFloat { top - bottom }
}

/// Latin Modern Math, the font the Mac draws formulas with, and the numbers of its MATH table (Math/SOURCES). Main thread only.
final class MathFont {
    /// nil when the font cannot be read: formulas are then shown as they are written.
    static let shared = MathFont()

    struct Part { var glyph: String; var advance, start, end: CGFloat; var extender: Bool }

    private var library: FT_Library?
    private var face: FT_Face?
    private var glyphs: [UInt32: MathGlyph] = [:]
    private var constants: [String: CGFloat] = [:]
    private var tall: [String: [String]] = [:], wide: [String: [String]] = [:]
    private var assemblies: [String: [Part]] = [:]
    private var italics: [String: CGFloat] = [:], accents: [String: CGFloat] = [:]

    private init?() {
        guard let folder = Bundle.module.resourceURL?.appendingPathComponent("Math"),
              let data = try? Data(contentsOf: folder.appendingPathComponent("latinmodern-math.plist")),
              let table = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              FT_Init_FreeType(&library) == 0, FT_New_Face(library, folder.appendingPathComponent("latinmodern-math.otf").path, 0, &face) == 0 else { return nil }
        func numbers(_ key: String) -> [String: CGFloat] { (table[key] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber).map { CGFloat($0.doubleValue) } } }
        constants = numbers("constants")
        italics = numbers("italic")
        accents = numbers("accents")
        tall = table["v_variants"] as? [String: [String]] ?? [:]
        wide = table["h_variants"] as? [String: [String]] ?? [:]
        for (name, value) in table["v_assembly"] as? [String: [String: Any]] ?? [:] {
            assemblies[name] = (value["parts"] as? [[String: Any]] ?? []).compactMap { part in
                func number(_ key: String) -> CGFloat { (part[key] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0 }
                return (part["glyph"] as? String).map { Part(glyph: $0, advance: number("advance"), start: number("startConnector"), end: number("endConnector"), extender: number("extender") != 0) }
            }
        }
        guard !constants.isEmpty else { return nil }
    }

    /// A number of the MATH table, in thousandths of the size.
    func constant(_ name: String) -> CGFloat { constants[name] ?? 0 }
    func italic(_ glyph: MathGlyph) -> CGFloat { italics[glyph.name] ?? 0 }
    /// Where an accent's middle stands over the glyph.
    func accent(_ glyph: MathGlyph) -> CGFloat { accents[glyph.name] ?? glyph.advance / 2 }
    func variants(_ glyph: MathGlyph) -> [String] { tall[glyph.name] ?? [] }
    func wider(_ glyph: MathGlyph) -> [String] { wide[glyph.name] ?? [] }
    func assembly(_ glyph: MathGlyph) -> [Part] { assemblies[glyph.name] ?? [] }

    func glyph(_ character: Unicode.Scalar) -> MathGlyph? {
        let index = FT_Get_Char_Index(face, FT_ULong(character.value))
        return index == 0 ? nil : glyph(index)
    }

    func glyph(named name: String) -> MathGlyph? {
        let index = FT_Get_Name_Index(face, name)
        return index == 0 ? nil : glyph(index)
    }

    private final class Pen { var steps: [MathGlyph.Step] = []; var at = CGPoint.zero }

    private func glyph(_ index: UInt32) -> MathGlyph? {
        if let known = glyphs[index] { return known }
        guard let face, FT_Load_Glyph(face, index, FT_Int32(FT_LOAD_NO_SCALE)) == 0, let slot = face.pointee.glyph else { return nil }
        let pen = Pen()
        var funcs = FT_Outline_Funcs()
        funcs.move_to = { to, user in
            guard let to, let user else { return 1 }
            let pen = Unmanaged<Pen>.fromOpaque(user).takeUnretainedValue()
            pen.at = CGPoint(x: CGFloat(to.pointee.x), y: CGFloat(to.pointee.y))
            pen.steps.append(.move(pen.at))
            return 0
        }
        funcs.line_to = { to, user in
            guard let to, let user else { return 1 }
            let pen = Unmanaged<Pen>.fromOpaque(user).takeUnretainedValue()
            pen.at = CGPoint(x: CGFloat(to.pointee.x), y: CGFloat(to.pointee.y))
            pen.steps.append(.line(pen.at))
            return 0
        }
        funcs.conic_to = { control, to, user in
            guard let control, let to, let user else { return 1 }
            let pen = Unmanaged<Pen>.fromOpaque(user).takeUnretainedValue()
            let c = CGPoint(x: CGFloat(control.pointee.x), y: CGFloat(control.pointee.y)), end = CGPoint(x: CGFloat(to.pointee.x), y: CGFloat(to.pointee.y)), from = pen.at
            pen.steps.append(.curve(CGPoint(x: from.x + (c.x - from.x) * 2 / 3, y: from.y + (c.y - from.y) * 2 / 3), CGPoint(x: end.x + (c.x - end.x) * 2 / 3, y: end.y + (c.y - end.y) * 2 / 3), end))
            pen.at = end
            return 0
        }
        funcs.cubic_to = { first, second, to, user in
            guard let first, let second, let to, let user else { return 1 }
            let pen = Unmanaged<Pen>.fromOpaque(user).takeUnretainedValue()
            pen.at = CGPoint(x: CGFloat(to.pointee.x), y: CGFloat(to.pointee.y))
            pen.steps.append(.curve(CGPoint(x: CGFloat(first.pointee.x), y: CGFloat(first.pointee.y)), CGPoint(x: CGFloat(second.pointee.x), y: CGFloat(second.pointee.y)), pen.at))
            return 0
        }
        guard FT_Outline_Decompose(&slot.pointee.outline, &funcs, Unmanaged.passUnretained(pen).toOpaque()) == 0 else { return nil }
        var box = FT_BBox()
        FT_Outline_Get_CBox(&slot.pointee.outline, &box)
        var name = [CChar](repeating: 0, count: 64)
        FT_Get_Glyph_Name(face, index, &name, 64)
        let made = MathGlyph(name: String(cString: name), steps: pen.steps, advance: CGFloat(slot.pointee.metrics.horiAdvance), bottom: CGFloat(box.yMin), top: CGFloat(box.yMax),
                             left: CGFloat(box.xMin), right: CGFloat(box.xMax))
        glyphs[index] = made
        return made
    }
}
