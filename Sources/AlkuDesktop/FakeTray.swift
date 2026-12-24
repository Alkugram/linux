import Foundation

/// A stand-in for a desktop's tray (tests, and the build container, which has none): owns org.kde.StatusNotifierWatcher,
/// keeps the icons that register, reads and clicks them.
public final class FakeTray {
    static let xml = """
    <node>
      <interface name="org.kde.StatusNotifierWatcher">
        <method name="RegisterStatusNotifierItem"><arg name="service" type="s" direction="in"/></method>
        <method name="RegisterStatusNotifierHost"><arg name="service" type="s" direction="in"/></method>
        <property name="RegisteredStatusNotifierItems" type="as" access="read"/><property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
        <property name="ProtocolVersion" type="i" access="read"/>
        <signal name="StatusNotifierItemRegistered"><arg type="s"/></signal><signal name="StatusNotifierItemUnregistered"><arg type="s"/></signal>
        <signal name="StatusNotifierHostRegistered"/><signal name="StatusNotifierHostUnregistered"/>
      </interface>
    </node>
    """
    private let bus: DBusConnection
    private var object: DBusObject?
    public private(set) var items: [String] = []
    public var onItem: ((String) -> Void)?
    /// Whether a panel shows the icons.
    public var hasHost = true { didSet { if hasHost != oldValue { object?.emit(hasHost ? "StatusNotifierHostRegistered" : "StatusNotifierHostUnregistered") } } }

    public init(bus: DBusConnection) { self.bus = bus }

    public func start() -> Bool {
        object = DBusObject(bus: bus, path: TrayIcon.watcherPath, xml: Self.xml, property: { [weak self] name in
            switch name {
            case "IsStatusNotifierHostRegistered": return .bool(self?.hasHost ?? false)
            case "RegisteredStatusNotifierItems": return .strings(self?.items ?? [])
            default: return .int32(0)
            }
        }, call: { [weak self] method, arguments in
            if method == "RegisterStatusNotifierItem", let name = arguments[0]?.asString { self?.items.append(name); self?.onItem?(name) }
            return nil
        })
        bus.subscribe(sender: "org.freedesktop.DBus", path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus", signal: "NameOwnerChanged") { [weak self] _, arguments in
            if arguments[2]?.asString == "", let name = arguments[0]?.asString { self?.items.removeAll { $0 == name } }
        }
        return object != nil && bus.requestName(TrayIcon.watcher)
    }

    public func stop() {
        bus.releaseName(TrayIcon.watcher)
        object = nil
        items = []
    }

    public func get(_ item: String, _ property: String, done: @escaping (DBusValue?) -> Void) {
        bus.call(item, path: TrayIcon.path, interface: "org.freedesktop.DBus.Properties", method: "Get", arguments: .tuple([.string("org.kde.StatusNotifierItem"), .string(property)])) { reply in
            if case let .success(value) = reply { done(value[0]) } else { done(nil) }
        }
    }

    public func click(_ item: String, token: String? = nil) {
        if let token { bus.call(item, path: TrayIcon.path, interface: "org.kde.StatusNotifierItem", method: "ProvideXdgActivationToken", arguments: .tuple([.string(token)])) }
        bus.call(item, path: TrayIcon.path, interface: "org.kde.StatusNotifierItem", method: "Activate", arguments: .tuple([.int32(0), .int32(0)]))
    }

    /// The menu's titles with their numbers ("-" for a separator, "✓" before a checked item).
    public func menu(_ item: String, done: @escaping ([(id: Int32, title: String)]) -> Void) {
        bus.call(item, path: TrayIcon.menuPath, interface: "com.canonical.dbusmenu", method: "GetLayout", arguments: .tuple([.int32(0), .int32(-1), .strings([])])) { reply in
            guard case let .success(value) = reply, let children = value[1]?[2]?.asArray else { done([]); return }
            done(children.compactMap { child in
                guard case let .variant(entry) = child, let id = entry[0]?.asInt32, case let .dict(fields)? = entry[1] else { return nil }
                let field = { (name: String) in fields.first { $0.0 == name }?.1 }
                return (id, field("type")?.asString == "separator" ? "-" : (field("toggle-state")?.asInt32 == 1 ? "✓" : "") + (field("label")?.asString ?? ""))
            })
        }
    }

    public func pick(_ item: String, _ id: Int32) {
        bus.call(item, path: TrayIcon.menuPath, interface: "com.canonical.dbusmenu", method: "Event", arguments: .tuple([.int32(id), .string("clicked"), .variant(.int32(0)), .uint32(0)]))
    }
}
