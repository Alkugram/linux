import CGio
import Foundation

/// A stand-in for GeoClue on the session bus, for tests: one client, which may be refused.
public final class FakeGeoClue {
    static let xml = """
    <node>
      <interface name="org.freedesktop.GeoClue2.Manager"><method name="GetClient"><arg type="o" direction="out"/></method></interface>
      <interface name="org.freedesktop.GeoClue2.Client">
        <method name="Start"/><method name="Stop"/>
        <property name="DesktopId" type="s" access="readwrite"/>
        <property name="RequestedAccuracyLevel" type="u" access="readwrite"/>
        <property name="DistanceThreshold" type="u" access="readwrite"/>
        <signal name="LocationUpdated"><arg type="o"/><arg type="o"/></signal>
      </interface>
      <interface name="org.freedesktop.GeoClue2.Location">
        <property name="Latitude" type="d" access="read"/><property name="Longitude" type="d" access="read"/>
        <property name="Accuracy" type="d" access="read"/><property name="Heading" type="d" access="read"/>
      </interface>
    </node>
    """
    static let client = "/org/freedesktop/GeoClue2/Client/1"
    public let bus: DBusConnection
    public var allows = true
    public private(set) var calls: [String] = []
    public private(set) var settings: [String: String] = [:]
    private var places: [String: [String: Double]] = [:]
    private var last = "/"
    private var registrations: [guint] = []
    private var node: UnsafeMutablePointer<GDBusNodeInfo>?
    private static var vtable = GDBusInterfaceVTable(method_call: { _, _, _, _, method, _, invocation, data in
        guard let data, let method else { return }
        let server = Unmanaged<FakeGeoClue>.fromOpaque(data).takeUnretainedValue(), name = String(cString: method)
        server.calls.append(name)
        switch name {
        case "GetClient": g_dbus_method_invocation_return_value(invocation, DBusValue.tuple([.objectPath(FakeGeoClue.client)]).makeVariant())
        case "Start" where !server.allows: g_dbus_method_invocation_return_dbus_error(invocation, "org.freedesktop.DBus.Error.AccessDenied", "Not authorized")
        default: g_dbus_method_invocation_return_value(invocation, DBusValue.tuple([]).makeVariant())
        }
    }, get_property: { _, _, path, _, name, _, data in
        guard let data, let path, let name else { return nil }
        let server = Unmanaged<FakeGeoClue>.fromOpaque(data).takeUnretainedValue()
        return DBusValue.double(server.places[String(cString: path)]?[String(cString: name)] ?? 0).makeVariant()
    }, set_property: { _, _, _, _, name, value, _, data in
        guard let data, let name, let value else { return 0 }
        Unmanaged<FakeGeoClue>.fromOpaque(data).takeUnretainedValue().settings[String(cString: name)] = "\(DBusValue(value))"
        return 1
    }, padding: (nil, nil, nil, nil, nil, nil, nil, nil))

    public init(bus: DBusConnection) { self.bus = bus }

    public func start() -> Bool {
        node = g_dbus_node_info_new_for_xml(Self.xml, nil)
        register("/org/freedesktop/GeoClue2/Manager", 0)
        register(Self.client, 1)
        return bus.requestName("org.freedesktop.GeoClue2")
    }

    public func stop() {
        for id in registrations { g_dbus_connection_unregister_object(bus.connection, id) }
        registrations = []
        _ = bus.callSync("org.freedesktop.DBus", path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus", method: "ReleaseName", arguments: .tuple([.string("org.freedesktop.GeoClue2")]))
    }

    private func register(_ path: String, _ interface: Int) {
        registrations.append(g_dbus_connection_register_object(bus.connection, path, node?.pointee.interfaces?[interface], &Self.vtable, Unmanaged.passUnretained(self).toOpaque(), nil, nil))
    }

    public func move(latitude: Double, longitude: Double, accuracy: Double = 20, heading: Double = -1) {
        let path = "/org/freedesktop/GeoClue2/Location/\(places.count + 1)"
        places[path] = ["Latitude": latitude, "Longitude": longitude, "Accuracy": accuracy, "Heading": heading]
        register(path, 2)
        bus.emit(path: Self.client, interface: "org.freedesktop.GeoClue2.Client", signal: "LocationUpdated", arguments: .tuple([.objectPath(last), .objectPath(path)]))
        last = path
    }
}
