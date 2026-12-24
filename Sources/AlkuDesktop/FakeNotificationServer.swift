import CGio
import Foundation

/// A stand-in for a desktop's notification daemon (for the build container, which has none, and for tests): owns
/// org.freedesktop.Notifications on the session bus, prints every call, answers Notify with increasing ids and, with
/// `clicks`, "clicks" each notification a moment later (ActionInvoked "default", then NotificationClosed reason 2).
public final class FakeNotificationServer {
    static let xml = """
    <node>
      <interface name="org.freedesktop.Notifications">
        <method name="Notify">
          <arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/>
          <arg type="s" direction="in"/><arg type="as" direction="in"/><arg type="a{sv}" direction="in"/><arg type="i" direction="in"/>
          <arg type="u" direction="out"/>
        </method>
        <method name="CloseNotification"><arg type="u" direction="in"/></method>
        <method name="GetCapabilities"><arg type="as" direction="out"/></method>
        <method name="GetServerInformation">
          <arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/>
        </method>
        <signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
        <signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
        <signal name="ActivationToken"><arg type="u"/><arg type="s"/></signal>
      </interface>
    </node>
    """

    public let bus: DBusConnection
    public var clicks: Double?
    public private(set) var calls: [(method: String, arguments: DBusValue)] = []
    public var log: (String) -> Void = { print($0); fflush(stdout) }
    private var next: UInt32 = 0
    private var registration: guint = 0
    private var node: UnsafeMutablePointer<GDBusNodeInfo>?
    private static var vtable = GDBusInterfaceVTable(method_call: { _, sender, _, _, method, parameters, invocation, data in
        guard let data, let method, let parameters else { return }
        let server = Unmanaged<FakeNotificationServer>.fromOpaque(data).takeUnretainedValue()
        let reply = server.handle(String(cString: method), DBusValue(parameters), sender: sender.map { String(cString: $0) } ?? "")
        g_dbus_method_invocation_return_value(invocation, reply.makeVariant())
    }, get_property: nil, set_property: nil, padding: (nil, nil, nil, nil, nil, nil, nil, nil))

    public init(bus: DBusConnection) { self.bus = bus }

    /// Registers the object and takes the name; false when another daemon has it.
    public func start() -> Bool {
        var error: UnsafeMutablePointer<GError>?
        node = g_dbus_node_info_new_for_xml(Self.xml, &error)
        guard let node, let interface = node.pointee.interfaces?[0] else { log("fake daemon: \(DBusError(error))"); return false }
        registration = g_dbus_connection_register_object(bus.connection, "/org/freedesktop/Notifications", interface, &Self.vtable,
                                                         Unmanaged.passUnretained(self).toOpaque(), nil, &error)
        guard registration != 0 else { log("fake daemon: \(DBusError(error))"); return false }
        return bus.requestName("org.freedesktop.Notifications")
    }

    /// Gives the name back, so that another server can start on this bus.
    public func stop() {
        if registration != 0 { g_dbus_connection_unregister_object(bus.connection, registration) }
        registration = 0
        bus.call("org.freedesktop.DBus", path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus", method: "ReleaseName",
                 arguments: .tuple([.string("org.freedesktop.Notifications")]))
    }

    func handle(_ method: String, _ arguments: DBusValue, sender: String) -> DBusValue {
        calls.append((method, arguments))
        log("fake daemon: \(method)\(arguments) from \(sender)")
        switch method {
        case "Notify":
            next += 1
            let id = next
            if let clicks {
                DispatchQueue.main.asyncAfter(deadline: .now() + clicks) { [weak self] in self?.click(id) }
            }
            return .tuple([.uint32(id)])
        case "CloseNotification":
            if let id = arguments[0]?.asUInt32 {
                bus.emit(path: "/org/freedesktop/Notifications", interface: "org.freedesktop.Notifications", signal: "NotificationClosed",
                         arguments: .tuple([.uint32(id), .uint32(3)]))
            }
            return .tuple([])
        case "GetCapabilities":
            return .tuple([.strings(["actions", "body", "body-markup", "icon-static", "persistence"])])
        case "GetServerInformation":
            return .tuple([.string("alkugram-fake"), .string("AlkuGram"), .string("1.0"), .string("1.2")])
        default:
            return .tuple([])
        }
    }

    /// Acts as a click on notification `id`.
    public func click(_ id: UInt32, action: String = "default") {
        log("fake daemon: clicking notification \(id)")
        bus.emit(path: "/org/freedesktop/Notifications", interface: "org.freedesktop.Notifications", signal: "ActivationToken",
                 arguments: .tuple([.uint32(id), .string("token-\(id)")]))
        bus.emit(path: "/org/freedesktop/Notifications", interface: "org.freedesktop.Notifications", signal: "ActionInvoked",
                 arguments: .tuple([.uint32(id), .string(action)]))
        bus.emit(path: "/org/freedesktop/Notifications", interface: "org.freedesktop.Notifications", signal: "NotificationClosed",
                 arguments: .tuple([.uint32(id), .uint32(2)]))
    }
}
