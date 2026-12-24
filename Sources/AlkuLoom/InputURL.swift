import Foundation
import LoomCore
import LoomUI

/// The library of the Mac's link window (input.urlformatter.loom): what counts as a link, and the address it opens.
public enum InputURL {
    private static let pattern = try? NSRegularExpression(pattern: #"^(?:([a-z][a-z0-9+.-]*)://)?(?:[^\s/?#@]+@)?((?:[\p{L}\p{N}_](?:[\p{L}\p{N}_-]*[\p{L}\p{N}])?\.)+[\p{L}][\p{L}\p{N}-]+|localhost|\d{1,3}(?:\.\d{1,3}){3})(?::\d{1,5})?(?:[/?#]\S*)?$"#, options: .caseInsensitive)

    /// The whole text as a link, with a scheme; nil when it is none.
    public static func detect(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines), whole = NSRange(location: 0, length: text.utf16.count)
        let lower = text.lowercased()
        if lower.hasPrefix("tg://") || lower.hasPrefix("ton://") || lower.hasPrefix("mailto:") || lower.hasPrefix("tel:") {
            return text.contains(where: \.isWhitespace) || text.hasSuffix(":") || text.hasSuffix("//") ? nil : text
        }
        // With a scheme written out, any host will do (http://intranet/page).
        if let scheme = ["http://", "https://", "ftp://"].first(where: lower.hasPrefix) {
            return !text.contains(where: \.isWhitespace) && URLComponents(string: text)?.host?.isEmpty == false && text.count > scheme.count ? text : nil
        }
        guard let match = pattern?.firstMatch(in: text, range: whole) else { return nil }
        guard match.range(at: 1).location == NSNotFound else { return nil }
        // An address of a person, not of a page.
        return text.contains("@") && !text.contains("/") ? "mailto:" + text : "http://" + text
    }

    static func normalize(_ text: String) -> String {
        guard var parts = URLComponents(string: text) else { return text }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        return parts.string ?? text
    }

    public static func install(into libraries: LoomLibraries) {
        libraries.implement("inputURL.decode") { args in
            guard let url = args.first?.asString else { return .null }
            return url.removingPercentEncoding.map { .string($0) } ?? .null
        }
        libraries.implement("inputURL.detect") { args in args.first?.asString.flatMap(detect).map { .string($0) } ?? .null }
        libraries.implement("inputURL.normalize") { args in .string(normalize(args.first?.asString ?? "")) }
        libraries.implement("inputURL.authority") { args in
            let text = args.first?.asString ?? "", hasScheme = text.contains("://")
            let parts = URLComponents(string: hasScheme ? text : "https://" + text)
            return .record(["hasScheme": .bool(hasScheme), "host": parts?.host.map { .string($0) } ?? .null, "user": parts?.user.map { .string($0) } ?? .null])
        }
        // The clipboard is not looked at: another program's text is read only when it is pasted.
        libraries.implementAction("inputURL.readClipboard") { _, call in call.reply() }
    }
}
