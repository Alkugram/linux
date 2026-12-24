import AlkuCore
import CAlkuFetch
import Foundation
import TDClient

/// The one door to the services that are neither Telegram's nor AlkuGram's: gift markets, a price feed, explorers of the
/// blockchain (docs/market.md lists every request). It keeps to their limits, remembers answers, sends one request at a time
/// to each address and follows the proxy set in the app.
///
/// In shots, demo mode and tests (`OutsideGate`) nothing leaves this computer, whatever the settings say. Demo mode and tests
/// give it `local` addresses, a server on 127.0.0.1 (`MarketStandIn`).
public final class MarketService {
    /// The user decided that this client asks them where the Mac does. False would shut every question for good.
    public static let isAllowed = true

    public enum Site: String, CaseIterable, Sendable {
        case portals, portalsPictures, mrkt, kucoin, tonapi, toncenter, fragment

        /// The service's name, as the source of what is shown.
        public var title: String {
            switch self {
            case .portals, .portalsPictures: return "Portals"
            case .mrkt: return "MRKT"
            case .kucoin: return "KuCoin"
            case .tonapi: return "tonapi.io"
            case .toncenter: return "toncenter.com"
            case .fragment: return "Fragment"
            }
        }
        /// Seconds from one request to the next.
        var pause: TimeInterval {
            switch self {
            case .portals: return 0.6
            case .mrkt: return 0.8
            case .toncenter: return 1.1 // it answers one a second without a key
            default: return 0.3
            }
        }
    }

    /// Every address there is. No other file names one.
    public static let addresses: [Site: String] = [
        .portals: "https://portal-market.com/api", .portalsPictures: "https://storage.portal-market.com/portals-market", .mrkt: "https://api.tgmrkt.io/api/v1",
        .kucoin: "https://api.kucoin.com/api/v1", .tonapi: "https://tonapi.io/v2", .toncenter: "https://toncenter.com/api/v3", .fragment: "https://fragment.com",
    ]
    public static func local(port: UInt16) -> [Site: String] {
        Dictionary(uniqueKeysWithValues: Site.allCases.map { ($0, "http://127.0.0.1:\(port)/\($0.rawValue)") })
    }

    public enum Failure: Error, Equatable {
        /// Not in this run (`OutsideGate`).
        case notAllowed
        /// The feature's switch is off.
        case switchedOff
        /// The proxy set in the app cannot carry web requests, and going past it would show the address it hides.
        case proxy
        case busy, tooMany
        case refused(Int), offline(String), unreadable
    }

    public final class Answer {
        public let data: Data, date: Date
        public private(set) lazy var json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        public var object: [String: Any]? { json as? [String: Any] }
        init(data: Data, date: Date) { self.data = data; self.date = date }
    }

    /// A request ready to go, and what came back.
    struct Wire: Sendable { var url: String, method: String, headers: [String], body: Data?, proxy: String?, isLocal: Bool }
    struct Reply: Sendable { var status = 0, headers: [String] = [], data = Data(), error: String? }
    enum Route: Equatable { case direct, through(String), closed }

    static let bodyLimit = 4 << 20, timeLimit = 15.0, waitingLimit = 40, keptLimit = 200
    /// How long a refusal or a failure is remembered, and how long a site that asked for a pause is left alone.
    static let failurePause = 45.0, busyPause = 600.0

    let settings: LocalSettings
    private let bases: [Site: String]
    /// Whether this run may ask the real addresses.
    private let allowed: Bool
    var route: () async -> Route
    /// Demo mode's proxies are inventions; what stays on this computer needs none.
    public var isProxyForLocal = true
    var transport: @Sendable (Wire) async -> Reply = MarketService.fetch
    var now: () -> Date = { Date() }
    var sleep: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }

    private struct Kept { var result: Result<Answer, Failure>, until: Date, signed: Bool }
    private var kept: [String: Kept] = [:]
    private var running: [String: Task<Result<Answer, Failure>, Never>] = [:]
    private var last: [Site: Task<Void, Never>] = [:]
    private(set) var waiting: [Site: Int] = [:]
    private var next: [Site: Date] = [:], resting: [Site: Date] = [:]
    private var cookies: [String: String] = [:]

    public convenience init(account: Account, settings: LocalSettings, addresses: [Site: String] = MarketService.addresses, allowed: Bool = OutsideGate.isOpen) {
        self.init(settings: settings, addresses: addresses, allowed: allowed) { [weak account] in
            guard let account, let list = try? await account.client.request(TDObject("getProxies")), list.type == "addedProxies" else { return .closed }
            return MarketService.route(list)
        }
    }

    init(settings: LocalSettings, addresses: [Site: String], allowed: Bool = OutsideGate.isOpen, route: @escaping () async -> Route) {
        self.settings = settings
        bases = addresses
        self.allowed = allowed
        self.route = route
    }

    // MARK: - May it

    /// A request to this address may be sent: this run may ask, or it does not leave this computer.
    static func mayGo(_ url: URL, _ allowed: Bool) -> Bool { stays(url) || (isAllowed && allowed && url.scheme == "https") }
    static func stays(_ url: URL) -> Bool { url.scheme == "http" && url.host == "127.0.0.1" }

    /// Whether anything can be asked at all; without it nothing is prepared either.
    public var isOpen: Bool { (Self.isAllowed && allowed) || bases.values.allSatisfy { URL(string: $0).map(Self.stays) == true } }
    /// `feature` nil: a question the Mac asks without a switch.
    public func may(_ feature: AlkuGramSwitch?) -> Bool { isOpen && feature?.isOn(in: settings) != false }
    /// Prices come with a sign-in to the markets, as on the Mac: their servers are told whose account this is.
    public var maySignIn: Bool { may(.giftMarketPrices) }

    // MARK: - Asking

    /// Asks `site`, or answers from what it said less than `keep` seconds ago. `feature` is the switch the question belongs to, if it has one;
    /// `signed`: the headers or the body tell who the user is.
    @MainActor func ask(_ site: Site, _ path: String, query: [(String, String)] = [], headers: [String: String] = [:], body: [String: Any]? = nil,
             for feature: AlkuGramSwitch?, signed: Bool = false, keep: TimeInterval = 600) async throws -> Answer {
        func check() throws {
            guard isOpen else { throw Failure.notAllowed }
            guard may(feature), !signed || maySignIn else { throw Failure.switchedOff }
        }
        try check()
        guard let url = address(site, path, query), Self.mayGo(url, allowed) else { throw Failure.notAllowed }
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
        let key = "\(signed) \(url.absoluteString) \(data.map { String(decoding: $0, as: UTF8.self) } ?? "")"
        if let old = kept[key], old.until > now() { return try old.result.get() }
        if let same = running[key] { return try await same.value.get() }
        guard waiting[site, default: 0] < Self.waitingLimit else { throw Failure.tooMany }
        waiting[site, default: 0] += 1
        let before = last[site]
        let task = Task { @MainActor () -> Result<Answer, Failure> in
            await before?.value
            defer { self.waiting[site, default: 1] -= 1 }
            // It waited: the switches may have been turned since.
            do { try check() } catch { self.running[key] = nil; return .failure(error as? Failure ?? .switchedOff) }
            var lines = ["Accept": "application/json"].merging(headers) { $1 }
            if data != nil { lines["Content-Type"] = "application/json" }
            let result = await self.send(site, url, lines, data, signed: signed)
            // The sign-in may have been turned off, which forgets all it brought.
            if !signed || self.maySignIn { self.keep(result, key, signed: signed, for: keep) }
            self.running[key] = nil
            return result
        }
        running[key] = task
        last[site] = Task { _ = await task.value }
        return try await task.value.get()
    }

    private func address(_ site: Site, _ path: String, _ query: [(String, String)]) -> URL? {
        guard let base = bases[site] else { return nil }
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func escaped(_ text: String, _ more: String = "") -> String { text.addingPercentEncoding(withAllowedCharacters: plain.union(CharacterSet(charactersIn: more))) ?? "" }
        let items = query.map { escaped($0.0) + "=" + escaped($0.1) }.joined(separator: "&")
        return URL(string: base + escaped(path, "/") + (items.isEmpty ? "" : "?" + items))
    }

    @MainActor private func send(_ site: Site, _ url: URL, _ headers: [String: String], _ body: Data?, signed: Bool) async -> Result<Answer, Failure> {
        for attempt in 0..<2 {
            if let rest = resting[site], rest > now() { return .failure(.busy) }
            if let time = next[site], time > now() { await sleep(time.timeIntervalSince(now())) }
            var proxy: String?
            switch Self.stays(url) && !isProxyForLocal ? .direct : await route() {
            case .closed: return .failure(.proxy)
            case .through(let address): proxy = address
            case .direct: break
            }
            guard Self.mayGo(url, allowed) else { return .failure(.notAllowed) }
            var lines = headers.map { "\($0.key): \($0.value)" }.sorted()
            if signed, !cookies.isEmpty { lines.append("Cookie: " + cookies.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")) }
            guard !lines.contains(where: { $0.unicodeScalars.contains { $0.value < 32 } }) else { return .failure(.unreadable) }
            let reply = await transport(Wire(url: url.absoluteString, method: body == nil ? "GET" : "POST", headers: lines, body: body, proxy: proxy, isLocal: Self.stays(url)))
            next[site] = now().addingTimeInterval(site.pause)
            if let error = reply.error { return .failure(.offline(error)) }
            if signed { takeCookies(reply.headers) }
            if reply.status == 429 {
                let asked = reply.headers.lazy.compactMap { Self.header($0, "retry-after") }.first.flatMap(TimeInterval.init) ?? 1.5
                guard attempt == 0, asked <= 5 else {
                    resting[site] = now().addingTimeInterval(max(asked, Self.busyPause))
                    return .failure(.busy)
                }
                next[site] = now().addingTimeInterval(max(asked, site.pause))
                continue
            }
            guard reply.status == 200 else { return .failure(.refused(reply.status)) }
            return .success(Answer(data: reply.data, date: now()))
        }
        return .failure(.busy)
    }

    private func keep(_ result: Result<Answer, Failure>, _ key: String, signed: Bool, for time: TimeInterval) {
        kept = kept.filter { $0.value.until > now() }
        if kept.count >= Self.keptLimit, let oldest = kept.min(by: { $0.value.until < $1.value.until })?.key { kept[oldest] = nil }
        if case .success = result { kept[key] = Kept(result: result, until: now().addingTimeInterval(time), signed: signed) } else {
            kept[key] = Kept(result: result, until: now().addingTimeInterval(Self.failurePause), signed: signed)
        }
    }

    /// Forgets what a market said to the signed-in user, and its cookies.
    func signOut() {
        cookies = [:]
        kept = kept.filter { !$0.value.signed }
    }

    /// Only for the market that was signed in to, in memory.
    private func takeCookies(_ headers: [String]) {
        for pair in headers.compactMap({ Self.header($0, "set-cookie") }) {
            let parts = (pair.split(separator: ";").first ?? "").split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { cookies[parts[0]] = parts[1] }
        }
    }

    private static func header(_ line: String, _ name: String) -> String? {
        guard let colon = line.firstIndex(of: ":"), line[..<colon].lowercased() == name else { return nil }
        return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }

    // MARK: - The proxy

    /// A SOCKS5 proxy carries web requests, names included. MTProto and web proxies speak only Telegram's protocol; past them, or
    /// past one of a kind the app has no page for, nothing is sent.
    static func route(_ proxies: TDObject) -> Route {
        guard let active = proxies.objects("proxies").first(where: { $0.bool("is_enabled") }) else { return .direct }
        guard let server = ProxyServer(added: active), server.kind == .socks5, (1...65535).contains(server.port), !server.host.isEmpty else { return .closed }
        func escaped(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        let host = server.host.contains(":") ? "[\(server.host)]" : server.host
        guard host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-._:[]".contains($0)) }) else { return .closed }
        let user = server.username.map { escaped($0) + ":" + escaped(server.password ?? "") + "@" } ?? ""
        return .through("socks5h://\(user)\(host):\(server.port)")
    }

    // MARK: - The wire

    private static let queue = DispatchQueue(label: "alkugram.market", attributes: .concurrent)

    /// The system's libcurl: no redirects (an answer that sends elsewhere is refused), no cookies of its own, nothing kept.
    @Sendable static func fetch(_ wire: Wire) async -> Reply {
        // The gate counts again here, whatever the service was made with.
        guard let url = URL(string: wire.url), mayGo(url, OutsideGate.isOpen) else { return Reply(error: "not allowed") }
        return await withCheckedContinuation { done in
            queue.async { done.resume(returning: run(wire)) }
        }
    }

    private static func run(_ wire: Wire) -> Reply {
        var strings = wire.headers.map { UnsafePointer(strdup($0)) } + [nil]
        let url = strdup(wire.url), method = strdup(wire.method), proxy = wire.proxy.map { strdup($0) } ?? nil
        defer { for pointer in strings { free(UnsafeMutableRawPointer(mutating: pointer)) }; free(url); free(method); free(proxy) }
        var answer = alkufetch_answer()
        let body = wire.body.map(Array.init) ?? []
        strings.withUnsafeMutableBufferPointer { headers in
            body.withUnsafeBytes { bytes in
                var request = alkufetch_request()
                request.url = UnsafePointer(url)
                request.method = UnsafePointer(method)
                request.headers = UnsafePointer(headers.baseAddress)
                request.body = wire.body == nil ? nil : bytes.baseAddress?.assumingMemoryBound(to: CChar.self)
                request.body_length = bytes.count
                request.limit = bodyLimit
                request.timeout_ms = Int(timeLimit * 1000)
                request.allow_local = wire.isLocal ? 1 : 0
                request.proxy = UnsafePointer(proxy)
                request.no_redirects = 1
                alkufetch_run(&request, &answer)
            }
        }
        defer { alkufetch_free(&answer) }
        if let error = answer.error { return Reply(error: String(cString: error)) }
        var reply = Reply(status: Int(answer.status))
        if let headers = answer.headers { reply.headers = String(cString: headers).split(whereSeparator: \.isNewline).map(String.init) }
        if let data = answer.body { reply.data = Data(bytes: data, count: answer.body_length) }
        return reply
    }
}
