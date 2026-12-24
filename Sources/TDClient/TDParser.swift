import Foundation

/// Reads TDLib's JSON into the same values `JSONSerialization` gives (`NSNumber`, `NSNull`, `String`, `[Any]`, `[String: Any]`),
/// but keeps one copy of what repeats: field names, type names, small numbers, and small objects seen before (permissions,
/// notification settings, senders). An account's chats and users are thousands of objects that differ in a few fields, and
/// they stay in memory for the whole run. An instance belongs to one thread at a time.
final class TDParser {
    private struct Failure: Error {}
    private struct Shared { let bytes: [UInt8]; let value: [String: Any] }

    private static let yes = NSNumber(value: true), no = NSNumber(value: false), null = NSNull()
    private static let small: [NSNumber] = (-1...1023).map { NSNumber(value: $0) }
    static let longestShared = 640, mostShared = 4096, mostNames = 8192, deepest = 400

    private var names: [UInt64: String] = [:]
    private var seen: Set<UInt64> = []
    private var shared: [UInt64: Shared] = [:]
    private var pairs: [(String, Any)] = []
    private var bytes = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
    private var at = 0
    private var depth = 0

    func parse(_ text: UnsafeBufferPointer<UInt8>) -> [String: Any]? {
        bytes = text; at = 0; depth = 0
        defer { bytes = UnsafeBufferPointer(start: nil, count: 0); pairs.removeAll(keepingCapacity: pairs.capacity < 4096) }
        do {
            skip()
            guard at < bytes.count, bytes[at] == UInt8(ascii: "{") else { return nil }
            let object = try self.object()
            skip()
            return at == bytes.count ? object : nil
        } catch { return nil }
    }

    private func skip() {
        while at < bytes.count, bytes[at] == 0x20 || bytes[at] == 0x0a || bytes[at] == 0x0d || bytes[at] == 0x09 { at += 1 }
    }

    private func next() throws -> UInt8 {
        skip()
        guard at < bytes.count else { throw Failure() }
        return bytes[at]
    }

    private func value(named name: String) throws -> Any {
        switch try next() {
        case UInt8(ascii: "{"): return try object()
        case UInt8(ascii: "["): return try list()
        case UInt8(ascii: "\""): return try string(kept: name == "@type")
        case UInt8(ascii: "t"): try word("true"); return Self.yes
        case UInt8(ascii: "f"): try word("false"); return Self.no
        case UInt8(ascii: "n"): try word("null"); return Self.null
        default: return try number()
        }
    }

    private func word(_ word: StaticString) throws {
        let count = word.utf8CodeUnitCount
        guard at + count <= bytes.count, memcmp(bytes.baseAddress! + at, word.utf8Start, count) == 0 else { throw Failure() }
        at += count
    }

    private func object() throws -> [String: Any] {
        let start = at, first = pairs.count
        depth += 1
        defer { depth -= 1 }
        guard depth < Self.deepest else { throw Failure() }
        at += 1
        if try next() == UInt8(ascii: "}") { at += 1; return [:] }
        while true {
            guard try next() == UInt8(ascii: "\"") else { throw Failure() }
            let name = try string(kept: true)
            guard try next() == UInt8(ascii: ":") else { throw Failure() }
            at += 1
            pairs.append((name, try value(named: name)))
            let mark = try next()
            at += 1
            if mark == UInt8(ascii: "}") { break }
            guard mark == UInt8(ascii: ",") else { throw Failure() }
        }
        defer { pairs.removeSubrange(first...) }
        guard at - start <= Self.longestShared else { return made(from: first) }
        let slice = UnsafeBufferPointer(rebasing: bytes[start..<at]), key = Self.hash(slice)
        if let known = shared[key] {
            return Self.same(known.bytes, slice) ? known.value : made(from: first)
        }
        let object = made(from: first)
        // Kept from the second time on, so what comes only once costs a number.
        if seen.remove(key) != nil {
            if shared.count >= Self.mostShared { shared.removeAll(keepingCapacity: true) }
            shared[key] = Shared(bytes: Array(slice), value: object)
        } else {
            if seen.count >= Self.mostShared * 4 { seen.removeAll(keepingCapacity: true) }
            seen.insert(key)
        }
        return object
    }

    private func made(from first: Int) -> [String: Any] {
        var object = [String: Any](minimumCapacity: pairs.count - first)
        for index in first..<pairs.count { object[pairs[index].0] = pairs[index].1 }
        return object
    }

    private func list() throws -> [Any] {
        depth += 1
        defer { depth -= 1 }
        guard depth < Self.deepest else { throw Failure() }
        at += 1
        if try next() == UInt8(ascii: "]") { at += 1; return [] }
        var list: [Any] = []
        while true {
            list.append(try value(named: ""))
            let mark = try next()
            at += 1
            if mark == UInt8(ascii: "]") { return list }
            guard mark == UInt8(ascii: ",") else { throw Failure() }
        }
    }

    private func number() throws -> NSNumber {
        let start = at
        var whole = true
        while at < bytes.count {
            let byte = bytes[at]
            if byte == UInt8(ascii: ".") || byte == UInt8(ascii: "e") || byte == UInt8(ascii: "E") || byte == UInt8(ascii: "+") { whole = false }
            else if !(byte >= 0x30 && byte <= 0x39) && byte != UInt8(ascii: "-") { break }
            at += 1
        }
        guard at > start else { throw Failure() }
        let text = String(decoding: bytes[start..<at], as: UTF8.self)
        if whole, text != "-0", let value = Int(text) {
            return value >= -1 && value <= 1023 ? Self.small[value + 1] : NSNumber(value: value)
        }
        guard let value = Double(text), value.isFinite else { throw Failure() }
        return NSNumber(value: value)
    }

    private func string(kept: Bool) throws -> String {
        at += 1
        let start = at
        while at < bytes.count, bytes[at] != UInt8(ascii: "\""), bytes[at] != UInt8(ascii: "\\") { at += 1 }
        guard at < bytes.count else { throw Failure() }
        if bytes[at] == UInt8(ascii: "\"") {
            let slice = UnsafeBufferPointer(rebasing: bytes[start..<at])
            at += 1
            // Strings of up to 15 bytes live in the value itself.
            guard kept, slice.count > 15 else { return String(decoding: slice, as: UTF8.self) }
            let key = Self.hash(slice)
            if let name = names[key], Self.same(name, slice) { return name }
            let name = String(decoding: slice, as: UTF8.self)
            if names.count < Self.mostNames, names[key] == nil { names[key] = name }
            return name
        }
        var text = Array(bytes[start..<at])
        while true {
            guard at < bytes.count else { throw Failure() }
            let byte = bytes[at]
            at += 1
            if byte == UInt8(ascii: "\"") { return String(decoding: text, as: UTF8.self) }
            guard byte == UInt8(ascii: "\\") else { text.append(byte); continue }
            guard at < bytes.count else { throw Failure() }
            let escaped = bytes[at]
            at += 1
            switch escaped {
            case UInt8(ascii: "n"): text.append(0x0a)
            case UInt8(ascii: "t"): text.append(0x09)
            case UInt8(ascii: "r"): text.append(0x0d)
            case UInt8(ascii: "b"): text.append(0x08)
            case UInt8(ascii: "f"): text.append(0x0c)
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): text.append(escaped)
            case UInt8(ascii: "u"): text.append(contentsOf: try character().utf8)
            default: throw Failure()
            }
        }
    }

    /// What follows `\u`; a character outside the first plane is written as two.
    private func character() throws -> String {
        let high = try unit()
        guard high >= 0xd800 && high < 0xe000 else { return String(Unicode.Scalar(high)!) }
        guard high < 0xdc00, at + 1 < bytes.count, bytes[at] == UInt8(ascii: "\\"), bytes[at + 1] == UInt8(ascii: "u") else { throw Failure() }
        at += 2
        let low = try unit()
        guard low >= 0xdc00 && low < 0xe000 else { throw Failure() }
        return String(Unicode.Scalar(0x10000 + ((high - 0xd800) << 10) + (low - 0xdc00))!)
    }

    private func unit() throws -> UInt32 {
        guard at + 4 <= bytes.count else { throw Failure() }
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard let digit = Character(Unicode.Scalar(bytes[at])).hexDigitValue else { throw Failure() }
            value = value << 4 | UInt32(digit)
            at += 1
        }
        return value
    }

    private static func hash(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return hash
    }
    private static func same(_ a: [UInt8], _ b: UnsafeBufferPointer<UInt8>) -> Bool {
        a.count == b.count && memcmp(a, b.baseAddress!, b.count) == 0
    }
    private static func same(_ a: String, _ b: UnsafeBufferPointer<UInt8>) -> Bool { a.utf8.count == b.count && a.utf8.elementsEqual(b) }
}
