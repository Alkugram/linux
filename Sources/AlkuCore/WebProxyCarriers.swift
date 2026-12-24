import Foundation
import TDClient

/// A relay page of a web proxy, wherever it runs (WebKitGTK in the app, a stand-in in tests).
public protocol WebProxyPage: AnyObject {
    /// `data`: bytes in base64, or a text.
    func send(_ data: String, binary: Bool)
    func close()
}

/// Web proxies (`proxyTypeWeb`): TDLib sends its traffic through an HTTPS page of the proxy's, which the app keeps open out of
/// sight and passes messages to and from (`updateWebProxyCarrier…`). The page's address opens the proxy: it is neither
/// written to a log nor shown.
public final class WebProxyCarriers {
    public enum Failure: Equatable { case load(Int), terminated }
    public struct Request {
        public var url: String, origin: String, pathPrefix: String, object: String
        public init(url: String, origin: String, pathPrefix: String, object: String) {
            (self.url, self.origin, self.pathPrefix, self.object) = (url, origin, pathPrefix, object)
        }
    }
    /// Opens a page; nil: this system cannot (no WebKitGTK, no sandbox for it).
    public typealias Open = (_ request: Request, _ message: @escaping (_ data: String, _ binary: Bool) -> Void, _ failed: @escaping (Failure) -> Void) -> WebProxyPage?

    private final class Carrier {
        var page: WebProxyPage?
        var spoke = false, isClosing = false
    }

    private let client: TDClient
    private let open: Open
    private var carriers: [Int64: Carrier] = [:]
    /// Told once, when a page cannot be opened here at all.
    public var onUnsupported: (() -> Void)?
    /// How long a page has to end its session after it was told to.
    var farewell = 0.2

    public init(client: TDClient, open: @escaping Open) {
        self.client = client
        self.open = open
    }

    public var count: Int { carriers.count }

    /// Tells it every update (`Account.onRawUpdate`).
    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateWebProxyCarrierOpened":
            if let carrier = update.object("carrier"), let id = carrier.int("id") { opened(id, carrier) }
        case "updateWebProxyCarrierData":
            guard let id = update.int("carrier_id"), let carrier = carriers[id], !carrier.isClosing else { return }
            carrier.page?.send(update.string("data") ?? "", binary: true)
        case "updateWebProxyCarrierClosed":
            if let id = update.int("carrier_id") { closed(id) }
        case "updateAuthorizationState":
            if update.object("authorization_state")?.type == "authorizationStateClosed" { for id in Array(carriers.keys) { drop(id) } }
        default: break
        }
    }

    private func opened(_ id: Int64, _ info: TDObject) {
        // Only to test a proxy: a page of every saved proxy's would run (the Mac says "not tested" too).
        guard !info.bool("is_temporary") else { return report(id, ["@type": "webProxyCarrierErrorRefused"]) }
        guard let url = info.string("url"), let origin = info.string("origin"), let prefix = info.string("path_prefix"), let object = info.string("bridge_object_name"),
              origin.hasPrefix("https://"), url.hasPrefix(origin + prefix), Self.isPlain(prefix) else {
            return report(id, ["@type": "webProxyCarrierErrorLoadFailed", "message": "wrong address"])
        }
        drop(id)
        let carrier = Carrier()
        carriers[id] = carrier
        carrier.page = open(Request(url: url, origin: origin, pathPrefix: prefix, object: object), { [weak self, weak carrier] data, binary in
            guard let self, let carrier, !carrier.isClosing, self.carriers[id] === carrier else { return }
            carrier.spoke = true
            let message: [String: Any] = binary ? ["@type": "webProxyCarrierMessageBinary", "data": data] : ["@type": "webProxyCarrierMessageText", "text": data]
            self.client.send(TDObject("processWebProxyCarrierMessage", ["carrier_id": id, "message": message]))
        }, { [weak self, weak carrier] failure in
            guard let self, let carrier, !carrier.isClosing, self.carriers[id] === carrier else { return }
            switch failure {
            case let .load(code): self.report(id, ["@type": "webProxyCarrierErrorLoadFailed", "message": "error \(code)"])
            case .terminated: self.report(id, ["@type": "webProxyCarrierErrorTerminated"])
            }
        })
        guard carrier.page == nil else { return }
        carriers[id] = nil
        report(id, ["@type": "webProxyCarrierErrorUnsupported"])
        onUnsupported?()
    }

    /// The rules of what the page may load are made of it.
    static func isPlain(_ prefix: String) -> Bool {
        prefix.hasPrefix("/") && prefix.hasSuffix("/") && prefix.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/-_".contains($0)) }
    }

    private func report(_ id: Int64, _ error: [String: Any]) { client.send(TDObject("reportWebProxyCarrierError", ["carrier_id": id, "error": error])) }

    private func closed(_ id: Int64) {
        guard let carrier = carriers[id], !carrier.isClosing else { return }
        guard carrier.spoke else { drop(id); return }
        carrier.isClosing = true
        carrier.page?.send(#"{"t":"close"}"#, binary: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + farewell) { [weak self] in if self?.carriers[id] === carrier { self?.drop(id) } }
    }

    private func drop(_ id: Int64) { carriers.removeValue(forKey: id)?.page?.close() }
}
