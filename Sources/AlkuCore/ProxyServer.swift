import Foundation
import TDClient

/// A proxy server as TDLib keeps it (`addedProxy`), with the Mac's three kinds and its links.
public struct ProxyServer: Equatable {
    public enum Kind: String { case socks5, mtp, web }

    /// TDLib's id; 0 for one that is not added yet.
    public var id = 0
    public var kind = Kind.socks5
    public var host = ""
    public var port = 0
    /// SOCKS5 only; nil: without credentials.
    public var username: String?
    public var password: String?
    /// MTProto and web, as hex.
    public var secret = ""
    /// Web only: the relay page's folder.
    public var path = ""
    public var enabled = false
    public var lastUsed = 0

    public init() {}

    /// nil for a kind the Mac has no page for (HTTP).
    public init?(added: TDObject) {
        guard let proxy = added.object("proxy"), let type = proxy.object("type") else { return nil }
        switch type.type {
        case "proxyTypeSocks5":
            kind = .socks5
            username = type.string("username").flatMap { $0.isEmpty ? nil : $0 }
            password = type.string("password").flatMap { $0.isEmpty ? nil : $0 }
        case "proxyTypeMtproto":
            kind = .mtp
            secret = type.string("secret") ?? ""
        case "proxyTypeWeb":
            kind = .web
            secret = type.string("secret") ?? ""
            path = type.string("path") ?? ""
        default: return nil
        }
        id = Int(added.int("id") ?? 0)
        host = proxy.string("server") ?? ""
        port = Int(proxy.int("port") ?? 0)
        enabled = added.bool("is_enabled")
        lastUsed = Int(added.int("last_used_date") ?? 0)
    }

    /// TDLib's `proxy` object; nil while something is missing or wrong.
    public var td: [String: Any]? {
        guard !host.isEmpty, (1...65535).contains(port) else { return nil }
        let type: [String: Any]
        switch kind {
        case .socks5: type = ["@type": "proxyTypeSocks5", "username": username ?? "", "password": password ?? ""]
        case .mtp:
            guard let secret = Self.secretHex(secret) else { return nil }
            type = ["@type": "proxyTypeMtproto", "secret": secret]
        case .web:
            guard port == 443, Self.webAddress(address) != nil, let secret = Self.webSecret(secret)?.hex else { return nil }
            type = ["@type": "proxyTypeWeb", "path": path, "secret": secret]
        }
        return ["@type": "proxy", "server": host, "port": port, "type": type]
    }

    /// The link that adds the server in any Telegram client; empty while something is missing. The Mac shares `tg://…`;
    /// https://t.me opens the same and also works where no Telegram is installed yet.
    public var link: String {
        guard td != nil else { return "" }
        func escaped(_ text: String) -> String {
            text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ""
        }
        switch kind {
        case .socks5:
            var link = "https://t.me/socks?server=\(escaped(host))&port=\(port)"
            if let username, !username.isEmpty { link += "&user=\(escaped(username))" }
            if let password, !password.isEmpty { link += "&pass=\(escaped(password))" }
            return link
        case .mtp: return "https://t.me/proxy?server=\(escaped(host))&port=\(port)&secret=\(Self.secretHex(secret) ?? "")"
        case .web:
            guard let secret = Self.webSecret(secret)?.hex else { return "" }
            // Under a folder the secret is marked (0x70, base64), so that clients which know no folders refuse the link.
            let marked = Data([Self.webMarker] + stride(from: 0, to: secret.count, by: 2).compactMap { UInt8(secret.dropFirst($0).prefix(2), radix: 16) })
            let written = path.isEmpty ? secret : marked.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return "https://t.me/webproxy?server=\(escaped(address))&secret=\(written)"
        }
    }

    /// Reads a proxy link (t.me/proxy, t.me/socks, t.me/webproxy, tg://proxy, tg://socks, tg://webproxy); nil for anything else.
    public init?(link: String) {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text.contains("://") ? text : "https://" + text), let scheme = parts.scheme?.lowercased() else { return nil }
        let command: String
        switch scheme {
        case "tg": command = parts.host?.lowercased() ?? ""
        case "http", "https":
            guard ["t.me", "telegram.me", "telegram.dog"].contains(parts.host?.lowercased() ?? "") else { return nil }
            command = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        default: return nil
        }
        var values: [String: String] = [:]
        for item in parts.queryItems ?? [] { values[item.name] = item.value }
        host = values["server"] ?? ""
        port = Int(values["port"] ?? "") ?? 0
        switch command {
        case "proxy": kind = .mtp; secret = Self.secretHex(values["secret"] ?? "") ?? ""
        case "socks": kind = .socks5; username = values["user"]; password = values["pass"]
        case "webproxy":
            guard let place = Self.webAddress(values["server"] ?? values["host"] ?? ""), let found = Self.webSecret(values["secret"] ?? ""),
                  place.path.isEmpty || found.marked else { return nil }
            (kind, host, path, port, secret) = (.web, place.host, place.path, 443, found.hex)
        default: return nil
        }
        guard td != nil else { return nil }
    }

    // MARK: Web proxies (WebProxyConfiguration)

    /// The host and, for a relay in a folder, "/" and the folder: how a web proxy's address is written.
    public var address: String { path.isEmpty ? host : host + "/" + path }

    /// Reads such an address; nil unless it is a domain name and a plain folder.
    public static func webAddress(_ text: String) -> (host: String, path: String)? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        func plain(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }
        let host = parts[0].lowercased(), labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, host.utf8.count <= 253, labels.allSatisfy({ label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" && label.allSatisfy { plain($0) || $0 == "-" }
        }), let last = labels.last, !last.allSatisfy(\.isNumber), !(last.hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit)) else { return nil }
        guard parts.count == 2 else { return (host, "") }
        var path = parts[1]
        if path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty, path.count <= 128, path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ segment in
            segment.first.map(plain) == true && segment.allSatisfy { plain($0) || $0 == "-" || $0 == "_" }
        }) else { return nil }
        return (host, path)
    }

    private static let webMarker: UInt8 = 0x70

    /// A web proxy's secret in hexadecimal: 16 bytes, or 0xdd and 16 bytes; in a link maybe after the mark of one with a folder.
    public static func webSecret(_ text: String) -> (hex: String, marked: Bool)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func secret(_ bytes: [UInt8]?) -> (String, Bool)? {
            guard var bytes else { return nil }
            let marked = bytes.count >= 17 && bytes[0] == webMarker
            if marked { bytes.removeFirst() }
            guard bytes.count == 16 || (bytes.count == 17 && bytes[0] == 0xdd) else { return nil }
            return (bytes.map { String(format: "%02x", $0) }.joined(), marked)
        }
        return secret(hexBytes(text)) ?? secret(base64Bytes(text))
    }

    private static func hexBytes(_ text: String) -> [UInt8]? {
        guard !text.isEmpty, text.count % 2 == 0, text.allSatisfy(\.isHexDigit) else { return nil }
        let digits = Array(text)
        return stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) }
    }
    private static func base64Bytes(_ text: String) -> [UInt8]? {
        guard !text.isEmpty else { return nil }
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base.hasSuffix("=") { base.removeLast() }
        base += String(repeating: "=", count: (4 - base.count % 4) % 4)
        return Data(base64Encoded: base).map(Array.init)
    }

    /// An MTProto secret in hexadecimal, from hex or base64 (MTProxySecret.parse): 16 bytes; 0xdd and 16 bytes; 0xee,
    /// 16 bytes and a domain.
    public static func secretHex(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bytes = hexBytes(text) ?? base64Bytes(text) else { return nil }
        guard bytes.count == 16 || (bytes.count == 17 && bytes[0] == 0xdd) || (bytes.count > 17 && bytes[0] == 0xee) else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
