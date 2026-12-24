import AlkuCore
import AlkuTheme
import Foundation

/// The colours of code blocks (InstantPageCodeHighlight and generateSyntaxThemeParams on the Mac): the block is drawn in one
/// colour first, read off the main thread by `CodeHighlighter`, and drawn again in its colours.
public final class CodeColors {
    public static let shared = CodeColors()

    private struct Key: Hashable { let language: String, code: String }
    private let queue = DispatchQueue(label: "alkugram.code", qos: .userInitiated)
    /// Nil while a block is being read.
    private var known: [Key: [CodeHighlighter.Span]?] = [:]
    private var order: [Key] = []
    private var bytes = 0
    private var waiting = 0
    private var observers: [() -> Void] = []
    private var announced = false

    static let maximumKept = 4 * 1024 * 1024
    static let maximumWaiting = 128

    public init() {}

    /// Called on the main thread after blocks were read: whoever draws them draws again.
    public func onReady(_ action: @escaping () -> Void) { observers.append(action) }

    /// The parts of a code block, or nil: not read yet (it is being read then), too long, or in no known language. Main thread.
    public func spans(_ code: String, language: String?) -> [CodeHighlighter.Span]? {
        guard let language = CodeHighlighter.language(language), code.utf8.prefix(CodeHighlighter.maximumBytes + 1).count <= CodeHighlighter.maximumBytes else { return nil }
        let key = Key(language: language, code: code)
        if let spans = known[key] { return spans }
        guard waiting < Self.maximumWaiting else { return nil }
        waiting += 1
        known[key] = .some(nil)
        order.append(key)
        bytes += code.utf8.count
        while bytes > Self.maximumKept, order.count > 1 {
            let old = order.removeFirst()
            known[old] = nil
            bytes -= old.code.utf8.count
        }
        queue.async {
            let spans = CodeHighlighter.spans(code, language: language)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.waiting -= 1
                guard self.known[key] != nil else { return }
                self.known[key] = .some(spans ?? [])
                self.announce()
            }
        }
        return nil
    }

    /// Several blocks read at once are drawn at once.
    private func announce() {
        guard !announced else { return }
        announced = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            guard let self else { return }
            self.announced = false
            for observer in self.observers { observer() }
        }
    }
}

/// generateSyntaxThemeParams: what each part of the code is drawn in, from the theme's own colours.
struct CodeTones: Equatable {
    var text: RGBA, gray: RGBA, red: RGBA, green: RGBA, blue: RGBA, purple: RGBA

    init(palette: Palette, incoming: Bool) {
        let side = incoming ? "incoming" : "outgoing"
        // Without bubbles the Mac's links are in the accent colour.
        let link = palette.bubbled ? palette["linkBubble_" + side] : palette.accent
        let plain = [palette["textBubble_" + side], palette["grayTextBubble_" + side], palette["redBubble_" + side], palette["greenBubble_" + side], link]
        let tones = plain.map { palette.isDark ? $0.lighter(0.05) : $0.darker(0.15) }
        text = tones[0]; gray = tones[1]; red = tones[2]; green = tones[3]; blue = tones[4]
        purple = palette.isDark ? palette["peerAvatarVioletTop"].lighter(0.05) : tones[4].darker(0.15)
    }

    func color(_ kind: CodeHighlighter.Kind) -> RGBA {
        switch kind {
        case .comment, .punctuation: return gray
        case .property: return purple
        case .tag, .boolean, .number, .inserted, .function: return green
        case .constant, .symbol, .deleted, .attributeName, .className: return red
        case .string, .builtin, .variable: return text
        case .operator, .attributeValue, .keyword: return blue
        }
    }
}
