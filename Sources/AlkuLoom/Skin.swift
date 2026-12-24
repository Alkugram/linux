import AlkuTheme
import Foundation

/// How the whole window looks: the Mac's design, which this client draws by itself, or a skin over it (docs/skins.md).
/// A skin is a folder in the format of Telegram's own skins (format 2 of telegram-macos `docs/loom/skins/architecture.md`):
/// sizes, colours, icons and other drawings of the prelude's components. What a skin does not bring, or brings broken, stays
/// the Mac's.
public struct Skin {
    /// The Mac's design: no skin at all.
    public static let builtInID = "macos"
    /// The skin this run wears. Set once, before the first document is compiled and the first palette read.
    nonisolated(unsafe) public static var current: Skin?

    public struct Component { public var name: String, source: String }

    public private(set) var id = "", name = "", author = "", platform = "any", version = ""
    var parent: String?
    /// Not finished: named by `--skin` only, never offered in Settings.
    public private(set) var isDraft = false
    /// Comes with AlkuGram. Only such a skin may replace whole screens, and draw those of sign-in, passcodes and money.
    public private(set) var isBundled = false
    public private(set) var tokens: [String: Double] = [:]
    public private(set) var colors = PaletteSkin()
    /// The palette colour an icon is tinted with, by the icon's name.
    public private(set) var iconRoles: [String: String] = [:]
    /// Pictures instead of ours, `icons/<name>.png` and `<name>@2x.png`.
    public private(set) var iconFiles: [String: URL] = [:]
    /// The parents' first: `BuiltIn()` of a component is the one before it.
    public private(set) var components: [Component] = []
    public private(set) var screens: [String: String] = [:]
    public private(set) var fontFamily: String?
    /// The window's buttons in GTK's words (`close,minimize,maximize:`); nil leaves the desktop's own order.
    public private(set) var windowButtons: String?

    public struct Failure: Error, CustomStringConvertible {
        public let description: String
        init(_ text: String) { description = text }
    }

    static let maximumFile = 512 << 10, maximumTotal = 16 << 20, maximumFiles = 3000

    public static func isID(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && text != builtInID && text.first != "-"
            && text.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    /// Reads one folder, without its parent.
    init(folder: URL, isBundled: Bool) throws {
        self.isBundled = isBundled
        func object(_ name: String) throws -> [String: Any]? {
            guard let data = try Skin.data(folder.appendingPathComponent(name)) else { return nil }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure("\(name) is not a JSON object") }
            return object
        }
        guard let manifest = try object("manifest.json") else { throw Failure("there is no manifest.json") }
        guard manifest["formatVersion"] as? Int == 2 else { throw Failure("manifest.json: formatVersion must be 2") }
        guard let id = manifest["id"] as? String, Skin.isID(id) else { throw Failure("manifest.json: id must be small letters, digits and dashes") }
        self.id = id
        name = String((manifest["name"] as? String ?? id).prefix(60))
        author = String((manifest["author"] as? String ?? "").prefix(60))
        platform = manifest["platform"] as? String ?? "any"
        version = manifest["version"] as? String ?? ""
        parent = manifest["extends"] as? String
        isDraft = manifest["draft"] as? Bool ?? manifest["abstract"] as? Bool ?? false

        if let style = try object("style.json") {
            for (key, value) in style["tokens"] as? [String: Any] ?? [:] { if let number = (value as? NSNumber)?.doubleValue { tokens[key] = number } }
            fontFamily = style["fontFamily"] as? String
            if let window = style["window"] as? [String: Any], let side = window["buttons"] as? String {
                guard let layout = ["left": "close,minimize,maximize:", "right": ":minimize,maximize,close"][side] else { throw Failure("style.json: window.buttons is left or right") }
                windowButtons = layout
            }
        }
        if let palette = try object("palette.json") {
            func read(_ part: String) throws -> [String: PaletteSkin.Pair] {
                try (palette[part] as? [String: Any] ?? [:]).mapValues { value in
                    guard let pair = value as? [String: String], let day = pair["day"].flatMap(RGBA.init), let night = pair["night"].flatMap(RGBA.init) else {
                        throw Failure("palette.json: every colour of \(part) needs day and night, as #rrggbb")
                    }
                    return PaletteSkin.Pair(day: day, night: night)
                }
            }
            colors = PaletteSkin(loom: try read("loom"), native: try read("native"))
        }
        iconRoles = try object("theme.json")?["icons"] as? [String: String] ?? [:]
        for file in Skin.files(folder.appendingPathComponent("icons")) where file.pathExtension == "png" {
            iconFiles[file.deletingPathExtension().lastPathComponent] = file
        }
        for file in Skin.files(folder.appendingPathComponent("components")) where file.pathExtension == "loom" {
            if let data = try Skin.data(file) { components.append(Component(name: file.deletingPathExtension().lastPathComponent, source: String(decoding: data, as: UTF8.self))) }
        }
        if isBundled {
            for file in Skin.files(folder) + Skin.files(folder.appendingPathComponent("replacements")) where file.pathExtension == "loom" && !file.lastPathComponent.hasSuffix(".test.loom") {
                if let data = try Skin.data(file) { screens[file.deletingPathExtension().lastPathComponent] = String(decoding: data, as: UTF8.self) }
            }
        }
    }

    /// This skin over the one it extends.
    func over(_ base: Skin) -> Skin {
        var result = self
        result.tokens = base.tokens.merging(tokens) { $1 }
        result.colors = PaletteSkin(loom: base.colors.loom.merging(colors.loom) { $1 }, native: base.colors.native.merging(colors.native) { $1 })
        result.iconRoles = base.iconRoles.merging(iconRoles) { $1 }
        result.iconFiles = base.iconFiles.merging(iconFiles) { $1 }
        result.components = base.components + components
        result.screens = base.screens.merging(screens) { $1 }
        result.fontFamily = fontFamily ?? base.fontFamily
        result.windowButtons = windowButtons ?? base.windowButtons
        return result
    }

    private static func files(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
    }

    /// nil when there is no such file. Never follows a link out of the skin.
    private static func data(_ file: URL) throws -> Data? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) else { return nil }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw Failure("\(file.lastPathComponent) is not a plain file") }
        guard (attributes[.size] as? NSNumber)?.intValue ?? 0 <= maximumFile else { throw Failure("\(file.lastPathComponent) is too large") }
        return try Data(contentsOf: file)
    }
}

/// The skins there are: AlkuGram's own (`Skins` of this package) and the ones the user added, beside the settings.
public struct SkinStore {
    public static let settingsKey = "appearance.skin"
    let bundled: URL?, added: URL

    public init(_ settings: LocalSettings) {
        self.init(bundled: Bundle.module.url(forResource: "Skins", withExtension: nil), added: settings.url.deletingLastPathComponent().appendingPathComponent("skins", isDirectory: true))
    }
    init(bundled: URL?, added: URL) { self.bundled = bundled; self.added = added }

    private func folder(_ id: String) -> (url: URL, isBundled: Bool)? {
        guard Skin.isID(id) else { return nil }
        for (root, own) in [(bundled, true), (added, false)] {
            if let url = root?.appendingPathComponent(id, isDirectory: true), FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path) { return (url, own) }
        }
        return nil
    }

    /// A skin with everything it extends.
    public func skin(_ id: String) throws -> Skin {
        guard let place = folder(id) else { throw Skin.Failure("there is no skin \(id)") }
        return try whole(Skin(folder: place.url, isBundled: place.isBundled))
    }

    /// `--skin <folder>`: one that is being made, from where it is.
    public func skin(at url: URL) throws -> Skin { try whole(Skin(folder: url, isBundled: false)) }

    private func whole(_ skin: Skin) throws -> Skin {
        var chain = [skin]
        while let parent = chain[chain.count - 1].parent {
            guard chain.count < 5, !chain.contains(where: { $0.id == parent }) else { throw Skin.Failure("\(skin.id): its parents go round or are too many") }
            guard let place = folder(parent) else { throw Skin.Failure("\(skin.id) extends \(parent), which is not here") }
            chain.append(try Skin(folder: place.url, isBundled: place.isBundled))
        }
        let base = chain.removeLast()
        return chain.reversed().reduce(base) { $1.over($0) }
    }

    /// The ones to choose from; broken and unfinished ones are left out.
    public var all: [Skin] {
        var result: [Skin] = []
        for root in [bundled, added].compactMap({ $0 }) {
            for id in ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted() where !result.contains(where: { $0.id == id }) {
                if let skin = try? skin(id), !skin.isDraft { result.append(skin) }
            }
        }
        return result
    }

    /// Copies a skin's folder beside the settings, in place of an older version of it.
    @discardableResult public func add(_ folder: URL) throws -> Skin {
        let manager = FileManager.default
        let skin = try skin(at: folder)
        if let there = self.folder(skin.id), there.isBundled { throw Skin.Failure("\(skin.id) is the name of a skin of AlkuGram") }
        // Checked before a byte is copied: plain files only, and not somebody's whole disk.
        var total = 0, count = 0
        for case let file as URL in manager.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]) ?? .init() {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            guard values.isRegularFile == true || values.isDirectory == true else { throw Skin.Failure("\(file.lastPathComponent) is not a plain file") }
            total += values.fileSize ?? 0; count += 1
            guard total <= Skin.maximumTotal, count <= Skin.maximumFiles else { throw Skin.Failure("the folder is too large for a skin") }
        }
        try manager.createDirectory(at: added, withIntermediateDirectories: true)
        let place = added.appendingPathComponent(skin.id, isDirectory: true), fresh = added.appendingPathComponent(".new-" + UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: fresh) }
        try manager.copyItem(at: folder, to: fresh)
        if manager.fileExists(atPath: place.path) { try manager.removeItem(at: place) }
        try manager.moveItem(at: fresh, to: place)
        return skin
    }

    /// Only one the user added.
    public func remove(_ id: String) {
        if let place = folder(id), !place.isBundled { try? FileManager.default.removeItem(at: place.url) }
    }
}

/// Puts a skin's sizes and components into the Mac's prelude.
struct SkinPrelude {
    private(set) var text: String
    /// The sizes alone: for the screens a skin the user added must not redraw.
    private(set) var sizesOnly: String
    private(set) var problems: [String] = []

    /// Sign-in, passcodes, money and what gives an account away.
    static func isGuarded(_ screen: String) -> Bool {
        ["auth.", "alkugram.auth", "passcode.", "settings.passcode", "settings.twostep", "settings.sessions", "sessions.", "payments.", "wallet.", "stars.", "monetization.", "recovery.", "hiddenchats."]
            .contains { screen.hasPrefix($0) }
    }

    init(_ prelude: String, skin: Skin) {
        text = prelude
        for (name, value) in skin.tokens.sorted(by: { $0.key < $1.key }) {
            guard value.isFinite, (0...4000).contains(value) else { problems.append("\(name): \(value) is no size"); continue }
            guard let line = text.range(of: "(?m)^let \(NSRegularExpression.escapedPattern(for: name)) = [0-9.]+$", options: .regularExpression) else {
                problems.append("\(name): this version of AlkuGram has no such size"); continue
            }
            text.replaceSubrange(line, with: "let \(name) = " + (value == value.rounded() ? String(Int(value)) : String(value)))
        }
        sizesOnly = text
        guard !skin.components.isEmpty else { return }
        var known = Dictionary(Self.components(in: text).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let first = known
        var layers: [String: Int] = [:], extra: [String] = []
        for part in skin.components {
            guard let old = known[part.name], let original = first[part.name] else { problems.append("\(part.name): this version of AlkuGram has no such component"); continue }
            let found = Self.components(in: part.source)
            guard found.count == 1, let new = found.first, new.name == part.name else { problems.append("\(part.name): its file must hold this one component"); continue }
            guard Self.plain(new.parameters) == Self.plain(original.parameters) else { problems.append("\(part.name): keep its parameters and defaults: (\(original.parameters))"); continue }
            if let reason = Self.refusal(new, original: original, known: first) { problems.append("\(part.name): \(reason)"); continue }
            var body = new.body
            if body.contains("BuiltIn()") {
                let layer = (layers[part.name] ?? 0) + 1, inner = "\(part.name)BuiltIn\(layer)"
                layers[part.name] = layer
                let call = inner + "(" + Self.names(original.parameters).map { "\($0): \($0)" }.joined(separator: ", ") + ")"
                extra.append("component \(inner)(\(old.parameters)) \(old.body)")
                body = body.replacingOccurrences(of: "BuiltIn()", with: call + (original.takesContent ? " { content }" : ""))
            }
            known[part.name] = Part(name: part.name, parameters: original.parameters, body: body)
        }
        // From the end, so that the places before stay right.
        for part in Self.components(in: text).reversed() {
            if let new = known[part.name], new.body != part.body { text.replaceSubrange(part.range!, with: "component \(new.name)(\(new.parameters)) \(new.body)") }
        }
        if !extra.isEmpty { text += "\n" + extra.joined(separator: "\n") }
    }

    struct Part {
        var name: String, parameters: String
        /// With its braces.
        var body: String
        var range: Range<String.Index>?
        var takesContent: Bool { body.range(of: "(?<![\\w.\"])content(?![\\w(:\"])", options: .regularExpression) != nil }
    }

    /// The components at the top of a Loom source.
    static func components(in source: String) -> [Part] {
        var result: [Part] = [], from = source.startIndex
        while let head = source.range(of: "(?m)^component [A-Za-z_][A-Za-z0-9_]*\\(", options: .regularExpression, range: from..<source.endIndex) {
            let open = source.index(before: head.upperBound)
            guard let close = end(of: open, in: source), let brace = source[close...].firstIndex(where: { !$0.isWhitespace }), source[brace] == "{",
                  let last = end(of: brace, in: source) else { from = head.upperBound; continue }
            result.append(Part(name: String(source[source.index(head.lowerBound, offsetBy: 10)..<open]), parameters: String(source[head.upperBound..<source.index(before: close)]),
                               body: String(source[brace..<last]), range: head.lowerBound..<last))
            from = last
        }
        return result
    }

    /// The place after the bracket that closes the one at `start`; brackets in strings and comments do not count, those of `\( )` in
    /// a string do.
    private static func end(of start: String.Index, in source: String) -> String.Index? {
        var stack: [Character] = [], i = start
        while i < source.endIndex {
            let c = source[i], next = source.index(after: i)
            if stack.last == "\"" {
                if c == "\\", next < source.endIndex {
                    if source[next] == "(" { stack.append("(") }
                    i = source.index(after: next); continue
                }
                if c == "\"" { stack.removeLast() }
            } else if c == "/", next < source.endIndex, source[next] == "/" {
                i = source[i...].firstIndex(where: \.isNewline) ?? source.endIndex; continue
            } else if c == "\"" { stack.append(c)
            } else if "([{".contains(c) { stack.append(c)
            } else if ")]}".contains(c) {
                guard let open = stack.popLast(), ["(": ")", "[": "]", "{": "}"][open] == c else { return nil }
                if stack.isEmpty { return next }
            }
            i = next
        }
        return nil
    }

    private static func plain(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    /// `a, b = [1, 2]` → a, b.
    static func names(_ parameters: String) -> [String] {
        var depth = 0, quoted = false, parts = [""]
        for c in parameters {
            if c == "\"" { quoted.toggle() }
            if !quoted { if "([{".contains(c) { depth += 1 } else if ")]}".contains(c) { depth -= 1 } }
            if c == ",", depth == 0, !quoted { parts.append("") } else { parts[parts.count - 1].append(c) }
        }
        return parts.map { String($0.prefix { $0 != "=" }).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// A component only draws. It is compiled with the app's rights, so one that asks for data, does something by itself or sends
    /// what the Mac's never sends is not taken.
    private static func refusal(_ part: Part, original: Part, known: [String: Part]) -> String? {
        let own = original.body
        for call in matches("(?<![\\w.)}\\]])([A-Za-z_]\\w*\\.[A-Za-z_]\\w*)\\s*\\(", in: part.body) where !call.hasPrefix("text.") && !own.contains(call + "(") {
            return "it may not call \(call)"
        }
        for handler in matches("\\.(on[A-Z]\\w*)", in: part.body) where !["onTap", "onHover", "onPress", "onMenu"].contains(handler) && !own.contains("." + handler) {
            return "it may not use \(handler)"
        }
        var events = Set<String>(), seen: Set<String> = [part.name], next = [original]
        while let one = next.popLast() {
            events.formUnion(matches("emit\\(\\s*(\"[^\"]*\"|[^\",)\\s]+)", in: one.body))
            for name in matches("(?<![\\w.])([A-Z]\\w*)", in: one.body) where seen.insert(name).inserted { if let other = known[name] { next.append(other) } }
        }
        for event in matches("emit\\(\\s*(\"[^\"]*\"|[^\",)\\s]+)", in: part.body) where !events.contains(event) { return "it may not send \(event)" }
        return nil
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
    }
}
