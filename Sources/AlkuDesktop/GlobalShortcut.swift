import CGio
import Foundation

/// One key that works outside the app's windows, through the desktop's GlobalShortcuts portal (GNOME 48, KDE Plasma and
/// others). The desktop asks the user in its own dialog, may give another key than the one asked for, and tells when it is
/// pressed and let go; the app never sees other keys.
public final class GlobalShortcut {
    public enum State: Equatable {
        case off
        /// The desktop has no such portal.
        case missing
        case asking
        /// The user or the desktop said no.
        case refused
        /// Works; the key in the desktop's words (may be empty).
        case on(String)
    }

    public private(set) var state = State.off { didSet { if state != oldValue { onState?(state) } } }
    public var onState: ((State) -> Void)?
    /// Pressed (true) and let go.
    public var onPress: ((Bool) -> Void)?

    static let portal = "org.freedesktop.portal.Desktop", path = "/org/freedesktop/portal/desktop", interface = "org.freedesktop.portal.GlobalShortcuts"
    private let id: String, app: String, service: String
    private let connect: () -> DBusConnection?
    private var bus: DBusConnection?
    private var session: String?
    private var serial = 0

    /// `app`: the desktop file's name, which the portal shows and remembers the choice by. `service` is another name in tests.
    public init(id: String, app: String, service: String = "org.freedesktop.portal.Desktop", connect: @escaping () -> DBusConnection? = { DBusConnection.privateSession() }) {
        self.id = id
        self.app = app
        self.service = service
        self.connect = connect
    }

    deinit { end() }

    private func end() {
        if let bus, let session { bus.call(service, path: session, interface: "org.freedesktop.portal.Session", method: "Close") }
        session = nil
        bus = nil
    }

    public func stop() {
        serial += 1
        end()
        state = .off
    }

    /// Asks the desktop for the key; `trigger` as in the shortcuts specification ("CTRL+SHIFT+m"), "" leaves it to the user.
    public func start(description: String, trigger: String) {
        serial += 1
        let current = serial
        end()
        guard let bus = connect() else { state = .missing; return }
        self.bus = bus
        state = .asking
        // An app outside a sandbox says who it is, before anything else on this connection; older portals do not know this.
        bus.call(service, path: Self.path, interface: "org.freedesktop.host.portal.Registry", method: "Register", arguments: .tuple([.string(app), .dict([])])) { [weak self] _ in
            guard let self, self.serial == current else { return }
            bus.subscribe(sender: self.service, path: Self.path, interface: Self.interface, signal: nil) { [weak self] signal, value in
                guard let self, self.serial == current, let session = self.session, value[0]?.asString == session, value[1]?.asString == self.id else { return }
                if signal == "Activated" { self.onPress?(true) } else if signal == "Deactivated" { self.onPress?(false) }
            }
            self.request("CreateSession", current, ["session_handle_token": .string("alkugram\(current)")], { [$0] }) { [weak self] results in
                guard let self else { return }
                guard let session = results?["session_handle"]?.asString else { self.state = results == nil ? .refused : .missing; return }
                self.session = session
                bus.subscribe(sender: self.service, path: session, interface: "org.freedesktop.portal.Session", signal: "Closed") { [weak self] _, _ in
                    guard let self, self.serial == current else { return }
                    self.session = nil
                    self.state = .refused
                }
                var about: [(String, DBusValue)] = [("description", .string(description))]
                if !trigger.isEmpty { about.append(("preferred_trigger", .string(trigger))) }
                let shortcuts = DBusValue.array("(sa{sv})", [.tuple([.string(self.id), .dict(about)])])
                self.request("BindShortcuts", current, [:], { [.objectPath(session), shortcuts, .string(""), $0] }) { [weak self] results in
                    guard let self else { return }
                    let bound = results?["shortcuts"]?.asArray?.first { $0[0]?.asString == self.id }
                    guard results != nil, let bound else { self.state = .refused; return }
                    self.state = .on(bound[1]?.asDict?["trigger_description"]?.asString ?? "")
                }
            }
        }
    }

    /// A portal's method: its answer comes as a signal of a request object, whose path is known before the call.
    private func request(_ method: String, _ current: Int, _ options: [String: DBusValue], _ arguments: (DBusValue) -> [DBusValue], done: @escaping ([String: DBusValue]?) -> Void) {
        guard let bus else { return }
        let token = "alkugram_\(method.lowercased())_\(current)", sender = bus.uniqueName.dropFirst().replacingOccurrences(of: ".", with: "_")
        var answered = false
        bus.subscribe(sender: service, path: "\(Self.path)/request/\(sender)/\(token)", interface: "org.freedesktop.portal.Request", signal: "Response") { [weak self] _, value in
            guard let self, self.serial == current, !answered else { return }
            answered = true
            done(value[0]?.asUInt32 == 0 ? value[1]?.asDict ?? [:] : nil)
        }
        let all = DBusValue.dict([("handle_token", .string(token))] + options.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        bus.call(service, path: Self.path, interface: Self.interface, method: method, arguments: .tuple(arguments(all))) { [weak self] answer in
            guard let self, self.serial == current, case let .failure(error) = answer else { return }
            FileHandle.standardError.write(Data("alkugram: global shortcut: \(error.message)\n".utf8))
            self.end()
            self.state = .missing
        }
    }
}

extension DBusConnection {
    /// A connection of its own to the session bus.
    public static func privateSession() -> DBusConnection? {
        guard let address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, nil, nil) else { return nil }
        defer { g_free(address) }
        let flags = GDBusConnectionFlags(rawValue: G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT.rawValue | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION.rawValue)
        guard let connection = g_dbus_connection_new_for_address_sync(address, flags, nil, nil, nil) else { return nil }
        g_dbus_connection_set_exit_on_close(connection, 0)
        return DBusConnection(connection)
    }
}

extension DBusValue {
    var asDict: [String: DBusValue]? {
        switch self {
        case let .dict(pairs): return Dictionary(pairs) { $1 }
        case let .variant(value): return value.asDict
        default: return nil
        }
    }
}

/// A stand-in for the desktop's portal (tests and demo mode).
public final class FakeShortcutPortal {
    public var refuses = false
    public private(set) var asked: [String] = []
    private let bus: DBusConnection
    private var main: DBusObject?
    private var sender = "", session = ""

    public init(bus: DBusConnection) { self.bus = bus }

    /// `client`: the unique name of the connection that will ask.
    public func start(name: String, client: @escaping () -> String) -> Bool {
        let xml = """
        <node><interface name="\(GlobalShortcut.interface)">
        <method name="CreateSession"><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
        <method name="BindShortcuts"><arg type="o" direction="in"/><arg type="a(sa{sv})" direction="in"/><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
        </interface></node>
        """
        main = DBusObject(bus: bus, path: GlobalShortcut.path, xml: xml) { [unowned self] method, arguments in
            let options = (method == "CreateSession" ? arguments[0] : arguments[3])?.asDict ?? [:]
            sender = client().dropFirst().replacingOccurrences(of: ".", with: "_")
            let path = "\(GlobalShortcut.path)/request/\(sender)/\(options["handle_token"]?.asString ?? "")"
            asked.append(method)
            var results: [(String, DBusValue)] = []
            if method == "CreateSession" {
                session = "\(GlobalShortcut.path)/session/\(sender)/\(options["session_handle_token"]?.asString ?? "")"
                results = [("session_handle", .string(session))]
            } else if let shortcut = arguments[1]?.asArray?.first {
                let trigger = shortcut[1]?.asDict?["preferred_trigger"]?.asString ?? ""
                asked.append(trigger)
                results = [("shortcuts", .array("(sa{sv})", [.tuple([shortcut[0] ?? .string(""), .dict([("trigger_description", .string("Press \(trigger)"))])])]))]
            }
            let answer = DBusValue.tuple([.uint32(refuses && method == "BindShortcuts" ? 1 : 0), .dict(results)])
            DispatchQueue.main.async { [bus] in bus.emit(path: path, interface: "org.freedesktop.portal.Request", signal: "Response", arguments: answer) }
            return .tuple([.objectPath(path)])
        }
        return main != nil && bus.requestName(name)
    }

    public func press(_ down: Bool, id: String) {
        bus.emit(path: GlobalShortcut.path, interface: GlobalShortcut.interface, signal: down ? "Activated" : "Deactivated",
                 arguments: .tuple([.objectPath(session), .string(id), .int64(0), .dict([])]))
    }
}
