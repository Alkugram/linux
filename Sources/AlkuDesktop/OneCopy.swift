import Foundation

/// One running copy: the first owns the app's name on the session bus and answers as an org.freedesktop.Application; a later start
/// hands it the links it was given and leaves.
public final class OneCopy {
    static let path = "/org/alkugram/AlkuGram"
    static let xml = """
    <node>
      <interface name="org.freedesktop.Application">
        <method name="Activate"><arg type="a{sv}" name="platform_data" direction="in"/></method>
        <method name="Open"><arg type="as" name="uris" direction="in"/><arg type="a{sv}" name="platform_data" direction="in"/></method>
        <method name="ActivateAction"><arg type="s" name="action_name" direction="in"/><arg type="av" name="parameter" direction="in"/><arg type="a{sv}" name="platform_data" direction="in"/></method>
      </interface>
    </node>
    """
    private let bus: DBusConnection
    private let name: String
    private var object: DBusObject?
    private var waiting: [(links: [String], token: String?)] = []
    /// Another start: its links, and the token that lets the window come to the front. What came before this was set waits for it.
    public var onStart: (([String], String?) -> Void)? {
        didSet {
            guard let onStart else { return }
            let early = waiting
            waiting = []
            for start in early { onStart(start.links, start.token) }
        }
    }

    public init(bus: DBusConnection, name: String = AppIdentity.id) {
        self.bus = bus
        self.name = name
    }

    /// Becomes the running copy; false when there is one.
    public func claim() -> Bool {
        // The object first: whoever finds the name may call at once.
        object = DBusObject(bus: bus, path: Self.path, xml: Self.xml) { [weak self] method, arguments in
            self?.started(links: method == "Open" ? arguments[0]?.asStrings ?? [] : [], data: method == "ActivateAction" ? nil : arguments[method == "Open" ? 1 : 0])
            return nil
        }
        if object != nil, bus.requestName(name) { return true }
        object = nil
        return false
    }

    /// Gives the name back (the app starts again on another account).
    public func leave() {
        guard object != nil else { return }
        object = nil
        _ = bus.callSync("org.freedesktop.DBus", path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus", method: "ReleaseName", arguments: .tuple([.string(name)]))
    }

    private func started(links: [String], data: DBusValue?) {
        var token: String?
        if case let .dict(fields)? = data { token = (fields.first { $0.0 == "activation-token" } ?? fields.first { $0.0 == "desktop-startup-id" })?.1.asString }
        let links = links.filter(Self.isLink)
        if let onStart { onStart(links, token) } else { waiting.append((links, token)) }
    }

    /// Brings the running copy to the front and gives it the links; false when it does not answer.
    public func passOn(_ links: [String], environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        var data: [(String, DBusValue)] = []
        for (key, variable) in [("activation-token", "XDG_ACTIVATION_TOKEN"), ("desktop-startup-id", "DESKTOP_STARTUP_ID")] {
            if let token = environment[variable], !token.isEmpty { data.append((key, .string(token))) }
        }
        let reply = bus.callSync(name, path: Self.path, interface: "org.freedesktop.Application", method: links.isEmpty ? "Activate" : "Open",
                                 arguments: .tuple(links.isEmpty ? [.dict(data)] : [.strings(links), .dict(data)]), timeout: 15000)
        if case .success = reply { return true }
        return false
    }

    /// What a start may bring along: Telegram's own links, nothing else.
    public static func isLink(_ text: String) -> Bool {
        let text = text.lowercased()
        return text.hasPrefix("tg:") || ["https://t.me/", "http://t.me/", "https://telegram.me/", "http://telegram.me/"].contains { text.hasPrefix($0) }
    }
}
