import AlkuCore
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// The `proxy` library behind the Mac's proxy.list.loom and proxy.edit.loom: TDLib's own list of proxies, which works before
/// signing in too, so Settings and the sign-in screen each have one of these over the same account. After every change
/// the list is read again.
public final class ProxyLibrary {
    private enum Check { case checking, available(Double), unavailable }

    let account: Account
    /// The editor to open: its title (a string's name) and state.
    public var onEdit: ((_ title: String, _ state: [String: Value]) -> Void)?
    /// Puts a link on the clipboard.
    public var copy: (String) -> Void = { _ in }
    /// The server refused a change.
    public var onError: (() -> Void)?
    /// The list, the switch or the connection changed.
    public var onChange: (() -> Void)?

    public private(set) var servers: [ProxyServer] = []
    public private(set) var isLoaded = false
    /// TDLib's connection, in the Mac's words: waitingForNetwork, connecting, updating, online.
    public private(set) var network = "connecting"
    private var checks: [Int: Check] = [:]
    /// The server the switch turns on: the one used last.
    private var selected = 0
    private var settingsEmit: [UUID: (Value) -> Void] = [:]
    private var serversEmit: [UUID: (Value) -> Void] = [:]
    private var draft: Draft?
    private var drafts = 0

    public init(account: Account) { self.account = account }

    public var active: ProxyServer? { servers.first(where: \.enabled) }
    public var isOnline: Bool { network == "online" || network == "updating" }

    // MARK: TDLib

    /// Tells it every update (`Account.onRawUpdate`).
    public func apply(_ update: TDObject) {
        guard update.type == "updateConnectionState", let state = update.object("state")?.type else { return }
        switch state {
        case "connectionStateWaitingForNetwork": network = "waitingForNetwork"
        case "connectionStateConnecting", "connectionStateConnectingToProxy": network = "connecting"
        case "connectionStateUpdating": network = "updating"
        case "connectionStateReady": network = "online"
        default: return
        }
        publish()
    }

    /// Reads the list; `checking` pings the servers that were not pinged since the page opened.
    public func load(checking: Bool = false) {
        account.client.send(TDObject("getProxies")) { [weak self] result in
            guard let self, result.type == "addedProxies" else { return }
            self.isLoaded = true
            self.servers = result.objects("proxies").compactMap(ProxyServer.init(added:))
            if let active = self.active { self.selected = active.id }
            else if !self.servers.contains(where: { $0.id == self.selected }) { self.selected = self.servers.max { $0.lastUsed < $1.lastUsed }?.id ?? 0 }
            self.publish()
            if checking { self.ping() }
        }
    }

    private func ping() {
        for server in servers where checks[server.id] == nil {
            guard server.kind != .web, let td = server.td else { continue }
            checks[server.id] = .checking
            account.client.send(TDObject("pingProxy", ["proxy": td])) { [weak self] result in
                self?.checks[server.id] = result.type == "seconds" ? .available(result.double("seconds") ?? 0) : .unavailable
                self?.publish()
            }
        }
        publish()
    }

    private func change(_ request: TDObject, then: ((TDObject) -> Void)? = nil) {
        account.client.send(request) { [weak self] result in
            guard let self else { return }
            if result.type == "error" { self.onError?() } else { then?(result) }
            self.load(checking: true)
        }
    }

    /// Adds a server and connects through it, as the Mac does with a new one and with a proxy link.
    public func add(_ server: ProxyServer, done: (() -> Void)? = nil) {
        guard let td = server.td else { return }
        change(TDObject("addProxy", ["proxy": td, "enable": true, "comment": ""])) { _ in done?() }
    }

    // MARK: Values

    private func publish() {
        for emit in settingsEmit.values { emit(settingsRecord()) }
        for emit in serversEmit.values { emit(serversList()) }
        onChange?()
    }

    func settingsRecord() -> Value {
        let current = active ?? servers.first { $0.id == selected }
        return .record(["enabled": .bool(active != nil), "selectedKind": current.map { .string($0.kind.rawValue) } ?? .null,
                        "serverCount": .int(servers.count), "calls": .bool(false)])
    }

    func serversList() -> Value {
        .list(servers.map { server in
            var availability = Value.null, seconds = Value.null
            switch checks[server.id] {
            case .checking?: availability = .string("checking")
            case .unavailable?: availability = .string("unavailable")
            case let .available(value)?: availability = .string("available"); seconds = .double(value)
            case nil: break
            }
            let address = server.kind == .web ? server.address : ""
            return .record(["id": .string(String(server.id)), "kind": .string(server.kind.rawValue), "host": .string(server.host), "port": .int(server.port),
                            "address": .string(address), "availability": availability, "seconds": seconds,
                            "selected": .bool(server.id == selected), "active": .bool(server.enabled), "network": server.enabled ? .string(network) : .null])
        })
    }

    private func subscribe(_ emitters: ReferenceWritableKeyPath<ProxyLibrary, [UUID: (Value) -> Void]>, _ emit: @escaping (Value) -> Void) -> () -> Void {
        let id = UUID()
        self[keyPath: emitters][id] = emit
        return { [weak self] in self?[keyPath: emitters][id] = nil }
    }

    // MARK: Library

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("proxy.settings") { [weak self] _, _, emit in
            guard let self else { return {} }
            emit(self.settingsRecord())
            return self.subscribe(\.settingsEmit, emit)
        }
        libraries.implementSource("proxy.servers") { [weak self] _, _, emit in
            guard let self else { return {} }
            emit(self.serversList())
            self.checks.removeAll()
            self.load(checking: true)
            return self.subscribe(\.serversEmit, emit)
        }
        func action(_ name: String, _ body: @escaping (ProxyLibrary, [Value]) -> Void) {
            libraries.implementAction("proxy." + name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        func id(_ args: [Value]) -> Int { Int(args.first?.text ?? "") ?? 0 }
        action("enable") { proxy, _ in
            guard let id = proxy.servers.first(where: { $0.id == proxy.selected })?.id ?? proxy.servers.first?.id else { return }
            proxy.change(TDObject("enableProxy", ["proxy_id": id]))
        }
        action("disable") { proxy, _ in proxy.change(TDObject("disableProxy")) }
        action("connect") { proxy, args in
            guard let server = proxy.servers.first(where: { $0.id == id(args) }) else { return }
            proxy.change(TDObject("enableProxy", ["proxy_id": server.id]))
        }
        action("remove") { proxy, args in
            guard let server = proxy.servers.first(where: { $0.id == id(args) }) else { return }
            proxy.change(TDObject("removeProxy", ["proxy_id": server.id]))
        }
        // TDLib's calls take the proxy by themselves: there is no switch for it (the list hides the row).
        action("useForCalls") { _, _ in }
        action("edit") { proxy, args in proxy.edit(proxy.servers.first { $0.id == id(args) }) }

        libraries.implementSource("proxy.preview") { [weak self] args, call, emit in
            guard let draft = self?.draft else { return {} }
            return draft.start(view: call.origin as? LoomView, args: args, emit: emit)
        }
        libraries.implementAction("proxy.check") { [weak self] args, call in
            if let draft = self?.draft, let event = args.first?.text { call.send(event, [draft.check(Array(args.dropFirst()))]) }
            call.reply()
        }
        action("clearSecrets") { proxy, _ in proxy.draft?.clear() }
        action("copyLink") { proxy, args in
            if let link = proxy.draft?.server(args).link, !link.isEmpty { proxy.copy(link) }
        }
        libraries.implementAction("proxy.save") { [weak self] args, call in
            defer { call.reply() }
            guard let self, let draft = self.draft else { return }
            let server = draft.server(args)
            guard let td = server.td else { return }
            let saved: (TDObject) -> Void = { _ in call.send("saved", []) }
            if draft.saved.id == 0 {
                self.change(TDObject("addProxy", ["proxy": td, "enable": true, "comment": ""]), then: saved)
            } else {
                self.checks[draft.saved.id] = nil
                self.change(TDObject("editProxy", ["proxy_id": draft.saved.id, "proxy": td, "enable": draft.saved.enabled, "comment": ""]), then: saved)
            }
        }
    }

    /// Opens the editor of a server, or of a new one.
    public func edit(_ server: ProxyServer?) {
        drafts += 1
        draft = Draft(server ?? ProxyServer(), number: drafts)
        let titles: [ProxyServer.Kind: String] = [.socks5: "ProxySettings.Socks5", .mtp: "ProxySettings.MTP", .web: "ProxySettings.WEB"]
        let edited = draft!.saved
        onEdit?(titles[edited.kind]!, [
            "savedKind": server.map { .string($0.kind.rawValue) } ?? .null, "kind": .string(edited.kind.rawValue), "host": .string(edited.address),
            "port": .string(edited.port > 0 ? String(edited.port) : ""), "username": edited.username.map(Value.string) ?? .null,
            "hasPassword": .bool(edited.password != nil),
        ])
    }

    /// `proxyqr:<n>`: the QR code of the link in the editor. The name says nothing of the link, which holds the secret.
    public func image(_ name: String) -> LoomCGImage? {
        guard let link = draft?.link(ofImage: name) else { return nil }
        return AuthScreen.qrImage(link, side: 256)
    }

    /// The server in the editor: its secret and password stay in their fields (Loom's secret fields) and here.
    private final class Draft {
        let saved: ProxyServer
        private let number: Int
        private weak var view: LoomView?
        private let secret = LoomSecretField(), password = LoomSecretField()
        private var filled: Set<String> = []
        private var args: [Value] = []
        private var emit: ((Value) -> Void)?
        private var link = "", links = 0, generation = 0

        init(_ server: ProxyServer, number: Int) {
            saved = server
            self.number = number
            secret.onAttach = { [weak self] in self?.fill("secret", server.secret) }
            password.onAttach = { [weak self] in self?.fill("password", server.password ?? "") }
        }

        /// A field shows the saved value the first time it is on screen.
        private func fill(_ name: String, _ text: String) {
            if filled.insert(name).inserted, !text.isEmpty { (name == "secret" ? secret : password).set(text) }
            DispatchQueue.main.async { [weak self] in self?.publish() }
        }

        func clear() {
            secret.clear()
            password.clear()
        }

        /// (kind, host, port, username, hasPassword) with the fields' secrets.
        func server(_ args: [Value]) -> ProxyServer {
            func arg(_ index: Int) -> String { args.indices.contains(index) && !args[index].isNull ? args[index].text.trimmingCharacters(in: .whitespaces) : "" }
            var server = ProxyServer()
            server.kind = ProxyServer.Kind(rawValue: arg(0)) ?? .socks5
            server.host = arg(1)
            server.port = server.kind == .web ? 443 : Int(arg(2)) ?? 0
            if server.kind == .web, let place = ProxyServer.webAddress(arg(1)) { (server.host, server.path) = place }
            if server.kind == .socks5 {
                server.username = arg(3).isEmpty ? nil : arg(3)
                let text = filled.contains("password") ? password.text : saved.password ?? ""
                if args.indices.contains(4), args[4].isTruthy, !text.isEmpty { server.password = text }
            } else {
                server.secret = filled.contains("secret") ? secret.text : saved.secret
            }
            return server
        }

        func start(view: LoomView?, args: [Value], emit: @escaping (Value) -> Void) -> () -> Void {
            if let view, view !== self.view {
                self.view = view
                filled.removeAll()
                view.bindSecretField("proxy.secret", secret)
                view.bindSecretField("proxy.password", password)
            }
            generation += 1
            let current = generation
            self.args = args
            self.emit = emit
            publish()
            return { [weak self] in if self?.generation == current { self?.emit = nil } }
        }

        private func publish() {
            let next = server(args).link
            if next != link { link = next; links += 1 }
            emit?(.record(["qr": .string(link.isEmpty ? "" : imageName)]))
        }

        private var imageName: String { "proxyqr:\(number).\(links)" }
        func link(ofImage name: String) -> String? { name == imageName && !link.isEmpty ? link : nil }

        func check(_ args: [Value]) -> Value {
            let server = server(args), isWeb = server.kind == .web
            let hex = isWeb ? ProxyServer.webSecret(server.secret)?.hex : ProxyServer.secretHex(server.secret)
            let isAddress = isWeb ? ProxyServer.webAddress(server.address) != nil : !server.host.isEmpty
            return .record(["kind": .string(server.kind.rawValue), "host": .string(server.host), "port": .int((1...65535).contains(server.port) ? server.port : 0),
                            "secretEmpty": .bool(server.secret.isEmpty), "convertedSecretValid": .bool(hex != nil), "secretParsed": .bool(hex != nil),
                            "addressParsed": .bool(isAddress), "convertedAddressValid": .bool(isAddress),
                            "changed": .bool(server.link != saved.link)])
        }
    }
}
