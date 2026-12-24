import AlkuPluginKit
import Foundation

// From the Mac's AlkuGramPythonRuntime.swift, unchanged but for the names.

/// `re` for plugins, on NSRegularExpression. Python counts string positions in code points, NSString in UTF-16
/// units, so every range is converted; Python's `(?P<name>…)`, `(?P=name)` and `\1` replacements are translated.
enum PythonRegex {
    static func handle(_ payload: String) -> String {
        guard let request = PluginPipe.object(payload), let op = request["op"] as? String, let string = request["string"] as? String else {
            return PluginPipe.json(["error": "bad request"])
        }
        if op == "escape" {
            return PluginPipe.json(["text": NSRegularExpression.escapedPattern(for: string)])
        }
        let rawPattern = request["pattern"] as? String ?? ""
        let flags = request["flags"] as? Int ?? 0
        var options: NSRegularExpression.Options = []
        if flags & 2 != 0 {
            options.insert(.caseInsensitive)
        }
        if flags & 8 != 0 {
            options.insert(.anchorsMatchLines)
        }
        if flags & 16 != 0 {
            options.insert(.dotMatchesLineSeparators)
        }
        var pattern = rawPattern.replacingOccurrences(of: "(?P<", with: "(?<")
        if let backReference = try? NSRegularExpression(pattern: #"\(\?P=(\w+)\)"#) {
            pattern = backReference.stringByReplacingMatches(in: pattern, range: NSRange(pattern.startIndex..., in: pattern), withTemplate: "\\\\k<$1>")
        }
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            return PluginPipe.json(["error": "invalid pattern: \(rawPattern)"])
        }
        let names = groupNames(rawPattern)
        let whole = NSRange(string.startIndex..., in: string)
        let offsets = CodePointOffsets(string)

        func spans(_ match: NSTextCheckingResult) -> [Any] {
            return (0 ..< match.numberOfRanges).map { index -> Any in
                let range = match.range(at: index)
                if range.location == NSNotFound {
                    return NSNull()
                }
                return [offsets.codePoints(range.location), offsets.codePoints(range.location + range.length)]
            }
        }
        func substring(_ range: NSRange) -> Any {
            if range.location == NSNotFound {
                return NSNull()
            }
            return (string as NSString).substring(with: range)
        }

        switch op {
        case "search", "match", "fullmatch":
            var matchOptions: NSRegularExpression.MatchingOptions = []
            if op != "search" {
                matchOptions.insert(.anchored)
            }
            var result = regex.firstMatch(in: string, options: matchOptions, range: whole)
            if op == "fullmatch", let match = result, match.range.length != whole.length {
                result = nil
            }
            let spansValue: Any
            if let result {
                spansValue = spans(result)
            } else {
                spansValue = NSNull()
            }
            return PluginPipe.json(["spans": spansValue, "names": names])
        case "findall":
            let items = regex.matches(in: string, range: whole).map { match -> Any in
                if match.numberOfRanges == 1 {
                    return substring(match.range)
                } else if match.numberOfRanges == 2 {
                    return substring(match.range(at: 1))
                } else {
                    return (1 ..< match.numberOfRanges).map { substring(match.range(at: $0)) }
                }
            }
            return PluginPipe.json(["items": items])
        case "finditer":
            return PluginPipe.json(["items": regex.matches(in: string, range: whole).map(spans), "names": names])
        case "split":
            let maxSplit = request["extra"] as? Int ?? 0
            var items: [Any] = []
            var last = 0
            for (count, match) in regex.matches(in: string, range: whole).enumerated() {
                if maxSplit > 0 && count >= maxSplit {
                    break
                }
                items.append((string as NSString).substring(with: NSRange(location: last, length: match.range.location - last)))
                for index in 1 ..< max(1, match.numberOfRanges) {
                    items.append(substring(match.range(at: index)))
                }
                last = match.range.location + match.range.length
            }
            items.append((string as NSString).substring(from: last))
            return PluginPipe.json(["items": items])
        case "sub":
            let extra = request["extra"] as? [String: Any] ?? [:]
            let count = extra["count"] as? Int ?? 0
            let template = pythonTemplate(extra["repl"] as? String ?? "")
            if count <= 0 {
                return PluginPipe.json(["text": regex.stringByReplacingMatches(in: string, range: whole, withTemplate: template)])
            }
            let result = NSMutableString(string: string)
            for match in regex.matches(in: string, range: whole).prefix(count).reversed() {
                let replacement = regex.replacementString(for: match, in: string, offset: 0, template: template)
                result.replaceCharacters(in: match.range, with: replacement)
            }
            return PluginPipe.json(["text": result as String])
        default:
            return PluginPipe.json(["error": "unsupported re operation \(op)"])
        }
    }

    /// Python's `\1` and `\g<1>` become `$1`; a literal `$` is escaped for NSRegularExpression.
    private static func pythonTemplate(_ repl: String) -> String {
        var result = ""
        var characters = Array(repl)
        var index = 0
        characters.append("\0")
        while index < characters.count - 1 {
            let character = characters[index]
            if character == "$" {
                result += "\\$"
            } else if character == "\\" {
                let next = characters[index + 1]
                if next.isNumber {
                    result += "$\(next)"
                    index += 1
                } else if next == "g", characters[index + 2] == "<", let close = characters[(index + 3)...].firstIndex(of: ">") {
                    result += "$" + String(characters[(index + 3) ..< close])
                    index = close
                } else if next == "n" {
                    result += "\n"
                    index += 1
                } else if next == "t" {
                    result += "\t"
                    index += 1
                } else {
                    result += "\\\\"
                }
            } else {
                result.append(character)
            }
            index += 1
        }
        return result
    }

    /// Named groups and their numbers, counted the way the regex engine numbers capturing groups.
    private static func groupNames(_ pattern: String) -> [String: Int] {
        var names: [String: Int] = [:]
        let characters = Array(pattern)
        var group = 0
        var index = 0
        var inClass = false
        while index < characters.count {
            let character = characters[index]
            if character == "\\" {
                index += 2
                continue
            }
            if inClass {
                if character == "]" {
                    inClass = false
                }
                index += 1
                continue
            }
            if character == "[" {
                inClass = true
            } else if character == "(" {
                let rest = String(characters[(index + 1)...].prefix(4))
                if !rest.hasPrefix("?") {
                    group += 1
                } else if rest.hasPrefix("?P<") || (rest.hasPrefix("?<") && !rest.hasPrefix("?<=") && !rest.hasPrefix("?<!")) {
                    group += 1
                    let start = index + (rest.hasPrefix("?P<") ? 4 : 3)
                    if let close = characters[start...].firstIndex(of: ">") {
                        names[String(characters[start ..< close])] = group
                    }
                }
            }
            index += 1
        }
        return names
    }

    private struct CodePointOffsets {
        private var table: [Int: Int] = [:]

        init(_ string: String) {
            var utf16 = 0
            var codePoints = 0
            for scalar in string.unicodeScalars {
                self.table[utf16] = codePoints
                utf16 += scalar.utf16.count
                codePoints += 1
            }
            self.table[utf16] = codePoints
        }

        func codePoints(_ utf16Offset: Int) -> Int {
            return self.table[utf16Offset] ?? utf16Offset
        }
    }
}
