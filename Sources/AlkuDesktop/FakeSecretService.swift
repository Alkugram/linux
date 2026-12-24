import CGio
import Foundation

/// A stand-in for the desktop's keyring (for the build container, which has none, and for tests): owns
/// org.freedesktop.secrets on the session bus with one collection, which can be locked. Unlocking it always takes a prompt, which
/// `unlocks` answers. It prints calls, never secrets, and keeps items in memory or, with `file`, across starts.
public final class FakeSecretService {
    static let xml = """
    <node>
      <interface name="org.freedesktop.Secret.Service">
        <method name="OpenSession"><arg type="s" direction="in"/><arg type="v" direction="in"/><arg type="v" direction="out"/><arg type="o" direction="out"/></method>
        <method name="SearchItems"><arg type="a{ss}" direction="in"/><arg type="ao" direction="out"/><arg type="ao" direction="out"/></method>
        <method name="Unlock"><arg type="ao" direction="in"/><arg type="ao" direction="out"/><arg type="o" direction="out"/></method>
        <method name="ReadAlias"><arg type="s" direction="in"/><arg type="o" direction="out"/></method>
      </interface>
      <interface name="org.freedesktop.Secret.Collection">
        <method name="CreateItem">
          <arg type="a{sv}" direction="in"/><arg type="(oayays)" direction="in"/><arg type="b" direction="in"/><arg type="o" direction="out"/><arg type="o" direction="out"/>
        </method>
      </interface>
      <interface name="org.freedesktop.Secret.Item">
        <method name="GetSecret"><arg type="o" direction="in"/><arg type="(oayays)" direction="out"/></method>
        <method name="Delete"><arg type="o" direction="out"/></method>
      </interface>
      <interface name="org.freedesktop.Secret.Prompt">
        <method name="Prompt"><arg type="s" direction="in"/></method>
        <method name="Dismiss"/>
        <signal name="Completed"><arg type="b"/><arg type="v"/></signal>
      </interface>
    </node>
    """
    static let root = "/org/freedesktop/secrets", collection = root + "/collection/login", session = root + "/session/1", prompt = root + "/prompt/1"

    struct Item: Codable { var attributes: [String: String], secret: Data }

    public let bus: DBusConnection
    public var isLocked = false
    public var unlocks = true
    /// A desktop without a default collection.
    public var hasCollection = true
    public var log: (String) -> Void = { print($0); fflush(stdout) }
    public private(set) var calls: [String] = []
    private var items: [String: Item] = [:]
    public var count: Int { items.count }
    private let file: URL?
    private var next = 1
    private var registrations: [String: guint] = [:]
    private var node: UnsafeMutablePointer<GDBusNodeInfo>?
    private static var vtable = GDBusInterfaceVTable(method_call: { _, _, path, _, method, parameters, invocation, data in
        guard let data, let path, let method, let parameters else { return }
        let server = Unmanaged<FakeSecretService>.fromOpaque(data).takeUnretainedValue()
        if let reply = server.handle(String(cString: path), String(cString: method), DBusValue(parameters)) {
            g_dbus_method_invocation_return_value(invocation, reply.makeVariant())
        } else {
            g_dbus_method_invocation_return_dbus_error(invocation, "org.freedesktop.Secret.Error.IsLocked", "locked")
        }
    }, get_property: nil, set_property: nil, padding: (nil, nil, nil, nil, nil, nil, nil, nil))

    public init(bus: DBusConnection, file: URL? = nil) {
        self.bus = bus
        self.file = file
        if let file, let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: Item].self, from: data) { items = saved; next = saved.count + 1 }
    }

    public func start() -> Bool {
        var error: UnsafeMutablePointer<GError>?
        node = g_dbus_node_info_new_for_xml(Self.xml, &error)
        guard node != nil else { log("fake keyring: \(DBusError(error))"); return false }
        register(Self.root, 0)
        register(Self.collection, 1)
        register(Self.prompt, 3)
        for path in items.keys { register(path, 2) }
        return bus.requestName("org.freedesktop.secrets")
    }

    public func stop() {
        for id in registrations.values { g_dbus_connection_unregister_object(bus.connection, id) }
        registrations = [:]
        _ = bus.callSync("org.freedesktop.DBus", path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus", method: "ReleaseName",
                         arguments: .tuple([.string("org.freedesktop.secrets")]))
    }

    private func register(_ path: String, _ interface: Int) {
        var error: UnsafeMutablePointer<GError>?
        registrations[path] = g_dbus_connection_register_object(bus.connection, path, node?.pointee.interfaces?[interface], &Self.vtable,
                                                                 Unmanaged.passUnretained(self).toOpaque(), nil, &error)
    }

    /// Nil: the item is locked.
    private func handle(_ path: String, _ method: String, _ arguments: DBusValue) -> DBusValue? {
        calls.append(method)
        log("fake keyring: \(method)")
        switch method {
        case "OpenSession": return .tuple([.variant(.string("")), .objectPath(Self.session)])
        case "ReadAlias": return .tuple([.objectPath(hasCollection ? Self.collection : "/")])
        case "SearchItems":
            guard case let .texts(wanted)? = arguments[0] else { return .tuple([.objectPaths([]), .objectPaths([])]) }
            let found = items.filter { item in wanted.allSatisfy { item.value.attributes[$0.0] == $0.1 } }.keys.sorted()
            return .tuple([.objectPaths(isLocked ? [] : found), .objectPaths(isLocked ? found : [])])
        case "Unlock":
            return isLocked ? .tuple([.objectPaths([]), .objectPath(Self.prompt)]) : .tuple([.objectPaths(arguments[0]?.asObjectPaths ?? []), .objectPath("/")])
        case "Prompt":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
                if unlocks { isLocked = false }
                bus.emit(path: Self.prompt, interface: "org.freedesktop.Secret.Prompt", signal: "Completed",
                         arguments: .tuple([.bool(!unlocks), .variant(.objectPaths(unlocks ? [Self.collection] : []))]))
            }
            return .tuple([])
        case "CreateItem":
            guard !isLocked, case let .dict(properties)? = arguments[0], case let .texts(attributes)? = properties.first(where: { $0.0.hasSuffix(".Attributes") })?.1,
                  case let .bytes(secret)? = arguments[1]?[2] else { return nil }
            let item = Item(attributes: Dictionary(uniqueKeysWithValues: attributes), secret: Data(secret))
            let path = items.first { $0.value.attributes == item.attributes }?.key ?? Self.collection + "/\(next)"
            if items[path] == nil { next += 1; register(path, 2) }
            items[path] = item
            write()
            return .tuple([.objectPath(path), .objectPath("/")])
        case "GetSecret":
            guard !isLocked, let item = items[path] else { return nil }
            return .tuple([.tuple([.objectPath(Self.session), .bytes([]), .bytes([UInt8](item.secret)), .string("text/plain")])])
        case "Delete":
            guard !isLocked else { return nil }
            items[path] = nil
            write()
            if let id = registrations.removeValue(forKey: path) { g_dbus_connection_unregister_object(bus.connection, id) }
            return .tuple([.objectPath("/")])
        default: return .tuple([])
        }
    }

    private func write() { if let file { try? JSONEncoder().encode(items).write(to: file) } }
}
