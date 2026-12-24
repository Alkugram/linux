import AlkuCore
import Foundation
import TDClient

/// A YouTube or Vimeo video of a link preview, played by the site's own embedded player (docs/bots.md, "Videos of other sites").
/// Which previews count is the Mac's ExternalVideoLoader.isPlayable: the site's name is one of the two and there is a picture.
/// No address of a stream is ever looked for: only the player's documented address is made here, from the video's number.
public struct ExternalVideo: Equatable {
    public enum Site: String { case youTube = "YouTube", vimeo = "Vimeo" }
    public let site: Site
    public let id: String
    /// Vimeo's key of an unlisted video.
    var key: String?
    /// Where to begin, seconds.
    var start = 0
    /// The video's page, for "Watch on YouTube" and for the browser.
    public let page: String
    public let title: String
    public let size: CGSize

    /// The place these players are told they are shown at: YouTube answers "error 153" to a page without one.
    public static let origin = "https://alkugram.lol"

    public init?(_ preview: TDObject) {
        guard let site = preview.string("site_name").flatMap(Site.init(rawValue:)), ChatHistoryLibrary.previewPicture(preview.object("type")) != nil,
              let url = preview.string("url"), let found = Self.find(url, site) else { return nil }
        (self.site, id, key, start, page) = (site, found.id, found.key, found.start, url)
        title = preview.string("title").flatMap { $0.isEmpty ? nil : $0 } ?? site.rawValue
        let type = preview.object("type"), w = type?.int("width") ?? 0, h = type?.int("height") ?? 0
        size = w > 0 && h > 0 && w < 10_000 && h < 10_000 ? CGSize(width: Double(w), height: Double(h)) : CGSize(width: 1280, height: 720)
    }

    /// The video's number in an address of the site, nothing else of it.
    static func find(_ address: String, _ site: Site) -> (id: String, key: String?, start: Int)? {
        guard let url = URLComponents(string: address.contains("://") ? address : "https://" + address), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased() else { return nil }
        let path = url.path.split(separator: "/").map(String.init)
        func query(_ name: String) -> String? { url.queryItems?.first { $0.name == name }?.value }
        func matches(_ text: String?, _ length: ClosedRange<Int>, _ allowed: (Character) -> Bool) -> String? {
            text.flatMap { length.contains($0.count) && $0.allSatisfy(allowed) ? $0 : nil }
        }
        func letters(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "_" || c == "-") }
        switch site {
        case .youTube:
            var id: String?
            if host == "youtu.be" { id = path.first }
            else if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "www.youtube-nocookie.com" {
                if path.first == "watch" { id = query("v") }
                else if path.count >= 2, ["shorts", "embed", "live", "v"].contains(path[0]) { id = path[1] }
            }
            guard let id = matches(id, 11...11, letters) else { return nil }
            return (id, nil, seconds(query("t") ?? query("start") ?? ""))
        case .vimeo:
            guard host == "vimeo.com" || host.hasSuffix(".vimeo.com"), let at = path.firstIndex(where: { matches($0, 5...12) { $0.isASCII && $0.isNumber } != nil }) else { return nil }
            let key = matches(query("h") ?? (path.indices.contains(at + 1) ? path[at + 1] : nil), 6...20) { $0.isASCII && $0.isHexDigit }
            return (path[at], key, seconds(url.fragment.flatMap { $0.hasPrefix("t=") ? String($0.dropFirst(2)) : nil } ?? ""))
        }
    }

    /// "90", "90s", "1m30s", "1h2m3s".
    static func seconds(_ text: String) -> Int {
        var total = 0, number = 0
        for c in text.lowercased() {
            if let digit = c.isASCII ? c.wholeNumberValue : nil { number = min(number * 10 + digit, 1_000_000) }
            else if let unit = ["h": 3600, "m": 60, "s": 1][c] { total += number * unit; number = 0 }
            else { return 0 }
        }
        return min(total + number, 1_000_000)
    }

    /// The site's player: YouTube's without cookies until it plays, Vimeo's asked not to follow the viewer.
    public var player: String {
        switch site {
        case .youTube:
            return "https://www.youtube-nocookie.com/embed/\(id)?autoplay=1&playsinline=1&rel=0&enablejsapi=1&origin=\(Self.origin)" + (start > 0 ? "&start=\(start)" : "")
        case .vimeo:
            return "https://player.vimeo.com/video/\(id)?autoplay=1&dnt=1" + (key.map { "&h=\($0)" } ?? "") + (start > 0 ? "#t=\(start)s" : "")
        }
    }

    /// The page around the player. The frame may run its scripts, fill the screen and ask for a window (which goes to the browser);
    /// it cannot take the place of this page. `inside` stands in for the site in demo mode and tests: nothing is fetched then.
    public func html(inside: String? = nil) -> String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
        }
        let source = inside.map { "srcdoc=\"\(escaped($0))\"" } ?? "src=\"\(escaped(player))\""
        let pause = site == .youTube ? "{event:'command',func:'pauseVideo',args:[]}" : "{method:'pause'}"
        let policy = inside == nil ? "default-src 'none'; frame-src https://www.youtube-nocookie.com https://player.vimeo.com" : "default-src 'none'; frame-src 'self'"
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="\(policy); style-src 'unsafe-inline'; script-src 'unsafe-inline'">
        <style>html, body { margin: 0; height: 100%; background: #000; overflow: hidden } iframe { border: 0; width: 100%; height: 100%; display: block }</style></head>
        <body><iframe id="player" \(source) title="\(escaped(title))" referrerpolicy="origin" allow="autoplay; fullscreen" allowfullscreen
        sandbox="allow-scripts allow-same-origin allow-popups allow-presentation"></iframe>
        <script>function pausePlayer() { document.getElementById('player').contentWindow.postMessage(JSON.stringify(\(pause)), '*'); }</script></body></html>
        """
    }

    /// Demo mode's stand-in for the site.
    public static let stand = """
    <!DOCTYPE html><html><head><style>body { margin: 0; height: 100vh; display: flex; align-items: center; justify-content: center; font: 600 28px sans-serif; color: #fff;
    background: linear-gradient(135deg, #24344f, #713b57) }</style></head><body><p id="t">Demo player</p>
    <script>addEventListener('message', function (e) { if (String(e.data).indexOf('ause') > 0) document.getElementById('t').textContent = 'Paused'; });</script></body></html>
    """

    /// The window's content size: the video's shape, at most 960 wide and four fifths of the screen.
    public static func windowSize(_ video: CGSize, screen: CGSize) -> CGSize {
        let k = min(960 / video.width, screen.width * 0.8 / video.width, screen.height * 0.8 / video.height)
        return CGSize(width: max(320, (video.width * k).rounded()), height: max(200, (video.height * k).rounded()))
    }
}
