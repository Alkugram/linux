import CPango
import Foundation

final class PangoShared {
    static let shared = PangoShared()
    let lock = NSRecursiveLock()
    let map: UnsafeMutablePointer<PangoFontMap>
    let context: OpaquePointer
    private(set) lazy var families: Set<String> = {
        var list: UnsafeMutablePointer<UnsafeMutablePointer<PangoFontFamily>?>?
        var count: Int32 = 0
        pango_font_map_list_families(map, &list, &count)
        var names = Set<String>()
        for i in 0..<Int(count) {
            if let family = list?[i], let name = pango_font_family_get_name(family) { names.insert(String(cString: name).lowercased()) }
        }
        g_free(list)
        return names
    }()

    private init() {
        map = pango_cairo_font_map_new()
        context = pango_font_map_create_context(map)
        let options = cairo_font_options_create()
        cairo_font_options_set_hint_style(options, CAIRO_HINT_STYLE_NONE)
        cairo_font_options_set_hint_metrics(options, CAIRO_HINT_METRICS_OFF)
        cairo_font_options_set_antialias(options, CAIRO_ANTIALIAS_GRAY)
        pango_cairo_context_set_font_options(context, options)
        cairo_font_options_destroy(options)
        pango_cairo_context_set_resolution(context, 72)
        pango_context_set_round_glyph_positions(context, 0)
    }

    struct MetricsKey: Hashable {
        var family: String
        var size: Float
        var weight: Int32
        var italic: Bool
    }

    var metricsCache: [MetricsKey: [Float]] = [:]

    func description(family: String, size: Float, weight: Int32, italic: Bool) -> OpaquePointer {
        let desc = pango_font_description_new()!
        pango_font_description_set_family(desc, family)
        pango_font_description_set_absolute_size(desc, Double(size) * Double(PANGO_SCALE))
        pango_font_description_set_weight(desc, PangoWeight(UInt32(max(100, min(1000, weight)))))
        pango_font_description_set_style(desc, italic ? PANGO_STYLE_ITALIC : PANGO_STYLE_NORMAL)
        return desc
    }
}

public enum FontSystem {
    public static func createFontFace(_ family: String, _ weight: Int32, _ italic: Bool) throws -> FontFace? {
        FontFace(family: family, weight: weight, italic: italic)
    }

    public static func createTextLayout(_ text: String) throws -> TextLayout? {
        TextLayout(text)
    }

    public static func hasFamily(_ family: String) -> Bool {
        let shared = PangoShared.shared
        shared.lock.lock()
        defer { shared.lock.unlock() }
        return shared.families.contains(family.lowercased())
    }
}

public final class FontFace {
    public let family: String
    public let weight: Int32
    public let italic: Bool

    init(family: String, weight: Int32, italic: Bool) {
        self.family = family
        self.weight = weight
        self.italic = italic
    }

    public var exists: Bool { FontSystem.hasFamily(family) }

    public func metrics(_ size: Float) throws -> [Float] {
        let shared = PangoShared.shared
        shared.lock.lock()
        defer { shared.lock.unlock() }
        let key = PangoShared.MetricsKey(family: family, size: size, weight: weight, italic: italic)
        if let hit = shared.metricsCache[key] { return hit }
        let result = measure(size, shared)
        shared.metricsCache[key] = result
        return result
    }

    private func measure(_ size: Float, _ shared: PangoShared) -> [Float] {
        let desc = shared.description(family: family, size: size, weight: weight, italic: italic)
        defer { pango_font_description_free(desc) }
        guard let font = pango_font_map_load_font(shared.map, shared.context, desc) else { return [] }
        defer { g_object_unref(font) }
        let metrics = pango_font_get_metrics(font, nil)
        defer { pango_font_metrics_unref(metrics) }
        let scale = Float(PANGO_SCALE)
        let ascent = Float(pango_font_metrics_get_ascent(metrics)) / scale
        let descent = Float(pango_font_metrics_get_descent(metrics)) / scale
        let height = Float(pango_font_metrics_get_height(metrics)) / scale
        var cap: Float = ascent * 0.7
        var x: Float = ascent * 0.5
        if let hb = pango_font_get_hb_font(font) {
            var xs: Int32 = 0, ys: Int32 = 0
            hb_font_get_scale(hb, &xs, &ys)
            var position: hb_position_t = 0
            if ys != 0, hb_ot_metrics_get_position(hb, HB_OT_METRICS_TAG_CAP_HEIGHT, &position) != 0 {
                cap = Float(position) / Float(ys) * size
            }
            if ys != 0, hb_ot_metrics_get_position(hb, HB_OT_METRICS_TAG_X_HEIGHT, &position) != 0 {
                x = Float(position) / Float(ys) * size
            }
        }
        return [ascent, descent, max(0, height - ascent - descent), cap, x]
    }
}

public final class TextLayout {
    struct Span {
        var start: Int
        var length: Int
        var family: String
        var size: Float
        var weight: Int32
        var italic: Bool
        var tabular: Bool
        var kern: Float
        var tag: Int32
    }

    let units: [UInt16]
    private(set) var spans: [Span] = []

    init(_ text: String) {
        units = Array(text.utf16)
    }

    public var length: Int32 { Int32(units.count) }

    public func addSpan(_ start: Int32, _ length: Int32, _ family: String, _ size: Float, _ weight: Int32, _ italic: Bool, _ tabular: Int32, _ kern: Float, _ tag: Int32) throws {
        spans.append(Span(start: Int(start), length: Int(length), family: family, size: size, weight: weight, italic: italic, tabular: tabular != 0, kern: kern, tag: tag))
    }

    public func createLine(_ start: Int32, _ length: Int32) throws -> TextLine? {
        let first = min(max(Int(start), 0), units.count)
        let end = min(first + max(Int(length), 0), units.count)
        return TextLine(layout: self, start: first, end: end)
    }

    public func suggestLineBreak(_ start: Int32, _ width: Float) throws -> Int32 {
        let first = Int(start)
        var end = first + suggestBreak(first, width, PANGO_WRAP_WORD_CHAR)
        while end < units.count, units[end] == 0x20 || units[end] == 0x09 || units[end] == 0x3000 { end += 1 }
        return Int32(end - first)
    }

    public func suggestClusterBreak(_ start: Int32, _ width: Float) throws -> Int32 {
        Int32(suggestBreak(Int(start), width, PANGO_WRAP_CHAR))
    }

    private func suggestBreak(_ start: Int, _ width: Float, _ wrap: PangoWrapMode) -> Int {
        let first = min(max(start, 0), units.count)
        guard first < units.count else { return 0 }
        let shared = PangoShared.shared
        shared.lock.lock()
        defer { shared.lock.unlock() }
        let piece = Piece(self, first, units.count)
        let layout = piece.makeLayout(singleParagraph: false)
        defer { g_object_unref(UnsafeMutableRawPointer(layout)) }
        let limit = min(Double(max(width, 0)) * Double(PANGO_SCALE), Double(Int32.max / 2))
        pango_layout_set_width(layout, Int32(limit))
        pango_layout_set_wrap(layout, wrap)
        guard pango_layout_get_line_count(layout) > 1, let second = pango_layout_get_line_readonly(layout, 1) else { return units.count - first }
        return max(1, piece.unit(atByte: Int(second.pointee.start_index)))
    }

    func tag(at index: Int) -> Int32 {
        for span in spans where index >= span.start && index < span.start + span.length { return span.tag }
        return spans.last?.tag ?? 0
    }
}

struct Piece {
    let layout: TextLayout
    let start: Int
    let end: Int
    let bytes: [UInt8]
    let byteOfUnit: [Int]
    let unitOfByte: [Int]

    init(_ layout: TextLayout, _ start: Int, _ end: Int) {
        self.layout = layout
        self.start = start
        self.end = end
        let text = String(decoding: layout.units[start..<end], as: UTF16.self)
        var bytes: [UInt8] = []
        var byteOfUnit: [Int] = []
        var unitOfByte: [Int] = []
        for scalar in text.unicodeScalars {
            let encoded = Array(String(scalar).utf8)
            for _ in 0..<scalar.utf16.count { byteOfUnit.append(bytes.count) }
            for _ in 0..<encoded.count { unitOfByte.append(byteOfUnit.count - scalar.utf16.count) }
            bytes += encoded
        }
        byteOfUnit.append(bytes.count)
        unitOfByte.append(byteOfUnit.count - 1)
        self.bytes = bytes
        self.byteOfUnit = byteOfUnit
        self.unitOfByte = unitOfByte
    }

    func unit(atByte byte: Int) -> Int {
        unitOfByte[min(max(byte, 0), unitOfByte.count - 1)]
    }

    func byte(atUnit unit: Int) -> Int {
        byteOfUnit[min(max(unit, 0), byteOfUnit.count - 1)]
    }

    func makeLayout(singleParagraph: Bool) -> OpaquePointer {
        let shared = PangoShared.shared
        let pango = pango_layout_new(shared.context)!
        var text = bytes
        text.append(0)
        text.withUnsafeBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) { pango_layout_set_text(pango, $0, Int32(bytes.count)) }
        }
        pango_layout_set_single_paragraph_mode(pango, singleParagraph ? 1 : 0)
        let attrs = pango_attr_list_new()
        for span in layout.spans {
            let lower = max(span.start, start), upper = min(span.start + span.length, end)
            guard lower < upper || (span.start == start && start == end) else { continue }
            let from = UInt32(byte(atUnit: lower - start)), to = UInt32(byte(atUnit: upper - start))
            func insert(_ attr: UnsafeMutablePointer<PangoAttribute>?) {
                guard let attr else { return }
                attr.pointee.start_index = from
                attr.pointee.end_index = to
                pango_attr_list_insert(attrs, attr)
            }
            let desc = shared.description(family: span.family, size: span.size, weight: span.weight, italic: span.italic)
            insert(pango_attr_font_desc_new(desc))
            if span.start <= start || lower == start { pango_layout_set_font_description(pango, desc) }
            pango_font_description_free(desc)
            if span.kern != 0 { insert(pango_attr_letter_spacing_new(Int32(span.kern * Float(PANGO_SCALE)))) }
            if span.tabular { insert(pango_attr_font_features_new("tnum")) }
            insert(pango_attr_foreground_new(UInt16(truncatingIfNeeded: span.tag), UInt16(truncatingIfNeeded: span.tag >> 16), 0))
        }
        let hyphens = pango_attr_insert_hyphens_new(0)!
        hyphens.pointee.start_index = 0
        hyphens.pointee.end_index = UInt32.max
        pango_attr_list_insert(attrs, hyphens)
        pango_layout_set_attributes(pango, attrs)
        pango_attr_list_unref(attrs)
        return pango
    }
}

final class TextRunGlyphs {
    let font: UnsafeMutablePointer<PangoFont>?
    let glyphs: UnsafeMutablePointer<PangoGlyphString>
    let x: Float

    init(font: UnsafeMutablePointer<PangoFont>?, glyphs: UnsafeMutablePointer<PangoGlyphString>, x: Float) {
        if let font { g_object_ref(font) }
        self.font = font
        self.glyphs = pango_glyph_string_copy(glyphs)
        self.x = x
    }

    deinit {
        pango_glyph_string_free(glyphs)
        if let font { g_object_unref(font) }
    }
}

public final class TextLine {
    public let start: Int32
    public let length: Int32
    public let width: Float
    public let ascent: Float
    public let descent: Float
    public let leading: Float
    public let trailingWhitespaceWidth: Float
    public let isRightToLeft: Bool
    private let runData: [Int32]
    private let glyphData: [Float]
    let drawn: [TextRunGlyphs]

    init(layout: TextLayout, start: Int, end: Int) {
        self.start = Int32(start)
        length = Int32(end - start)
        var visibleEnd = end
        while visibleEnd > start, [0x0A, 0x0D, 0x2028, 0x2029, 0x85].contains(layout.units[visibleEnd - 1]) { visibleEnd -= 1 }
        let shared = PangoShared.shared
        shared.lock.lock()
        defer { shared.lock.unlock() }
        let piece = Piece(layout, start, visibleEnd)
        let pango = piece.makeLayout(singleParagraph: true)
        defer { g_object_unref(UnsafeMutableRawPointer(pango)) }
        let scale = Float(PANGO_SCALE)
        var runs: [Int32] = []
        var glyphs: [Float] = []
        var drawn: [TextRunGlyphs] = []
        var x: Float = 0
        var rightToLeft = false
        var ascent: Float = 0, descent: Float = 0
        if let line = pango_layout_get_line_readonly(pango, 0) {
            rightToLeft = pango_layout_line_get_resolved_direction(line) == PANGO_DIRECTION_RTL
            var logical = PangoRectangle()
            pango_layout_line_get_extents(line, nil, &logical)
            ascent = Float(-logical.y) / scale
            descent = Float(logical.height + logical.y) / scale
            var node = line.pointee.runs
            var runIndex: Float = 0
            while let current = node {
                node = current.pointee.next
                guard let data = current.pointee.data else { continue }
                let run = data.assumingMemoryBound(to: PangoGlyphItem.self)
                guard let item = run.pointee.item, let string = run.pointee.glyphs else { continue }
                let itemStart = Int(item.pointee.offset)
                let firstUnit = piece.unit(atByte: itemStart)
                let lastUnit = piece.unit(atByte: itemStart + Int(item.pointee.length))
                let count = Int(string.pointee.num_glyphs)
                runs += [Int32(start + firstUnit), Int32(lastUnit - firstUnit), Int32(count), Int32(item.pointee.analysis.level), layout.tag(at: start + firstUnit)]
                drawn.append(TextRunGlyphs(font: item.pointee.analysis.font, glyphs: string, x: x))
                for g in 0..<count {
                    let info = string.pointee.glyphs[g]
                    let advance = Float(info.geometry.width) / scale
                    let cluster = start + piece.unit(atByte: itemStart + Int(string.pointee.log_clusters[g]))
                    glyphs += [x, Float(info.geometry.y_offset) / scale, advance, Float(cluster), runIndex]
                    x += advance
                }
                runIndex += 1
            }
        }
        let used = Set(stride(from: 4, to: runs.count, by: 5).map { runs[$0] })
        var requested: (ascent: Float, descent: Float)?
        for span in layout.spans where used.contains(span.tag) || (used.isEmpty && span.start <= start) {
            guard let m = try? FontFace(family: span.family, weight: span.weight, italic: span.italic).metrics(span.size), m.count >= 2 else { continue }
            requested = (max(requested?.ascent ?? 0, m[0]), max(requested?.descent ?? 0, m[1]))
        }
        if let requested {
            ascent = requested.ascent
            descent = requested.descent
        }
        var whitespaceStart = end
        while whitespaceStart > start, let scalar = Unicode.Scalar(layout.units[whitespaceStart - 1]), scalar.properties.isWhitespace { whitespaceStart -= 1 }
        var trailing: Float = 0
        for g in stride(from: 0, to: glyphs.count, by: 5) where Int(glyphs[g + 3]) >= whitespaceStart { trailing += glyphs[g + 2] }
        width = x
        self.ascent = ascent
        self.descent = descent
        leading = 0
        trailingWhitespaceWidth = trailing
        isRightToLeft = rightToLeft
        runData = runs
        glyphData = glyphs
        self.drawn = drawn
    }

    public func runs() throws -> [Int32] { runData }

    public func glyphs() throws -> [Float] { glyphData }

    public func imageBounds(_ run: Int32, _ x: Float, _ y: Float) throws -> [Float] {
        let index = Int(run)
        guard index >= 0, index < drawn.count else { return [] }
        let shared = PangoShared.shared
        shared.lock.lock()
        defer { shared.lock.unlock() }
        var ink = PangoRectangle()
        pango_glyph_string_extents(drawn[index].glyphs, drawn[index].font, &ink, nil)
        let scale = Float(PANGO_SCALE)
        guard ink.width > 0, ink.height > 0 else { return [] }
        return [x + drawn[index].x + Float(ink.x) / scale, y + Float(ink.y) / scale, Float(ink.width) / scale, Float(ink.height) / scale]
    }
}
