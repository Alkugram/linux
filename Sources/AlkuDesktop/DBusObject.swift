import CGio
import Foundation

/// An object of this app on the bus: an interface from introspection XML, its calls and its properties. It goes when this is let go.
final class DBusObject {
    typealias Call = (_ method: String, _ arguments: DBusValue) -> DBusValue?
    let path: String, interface: String
    private let bus: DBusConnection
    private let call: Call
    private let property: (String) -> DBusValue?
    private var id: guint = 0
    private let node: UnsafeMutablePointer<GDBusNodeInfo>

    private static var vtable = GDBusInterfaceVTable(method_call: { _, _, _, _, method, parameters, invocation, data in
        guard let data, let method, let parameters else { return }
        let object = Unmanaged<DBusObject>.fromOpaque(data).takeUnretainedValue()
        let answer = object.call(String(cString: method), DBusValue(parameters)) ?? .tuple([])
        g_dbus_method_invocation_return_value(invocation, answer.makeVariant())
    }, get_property: { _, _, _, _, name, _, data in
        guard let data, let name else { return nil }
        return Unmanaged<DBusObject>.fromOpaque(data).takeUnretainedValue().property(String(cString: name))?.makeVariant()
    }, set_property: nil, padding: (nil, nil, nil, nil, nil, nil, nil, nil))

    /// `xml` has one interface. `call` answers with the method's results as a tuple, or nil where it has none.
    init?(bus: DBusConnection, path: String, xml: String, property: @escaping (String) -> DBusValue? = { _ in nil }, call: @escaping Call) {
        var error: UnsafeMutablePointer<GError>?
        guard let node = g_dbus_node_info_new_for_xml(xml, &error) else { Self.report(path, error); return nil }
        self.node = node
        self.bus = bus
        self.path = path
        self.call = call
        self.property = property
        interface = node.pointee.interfaces?[0].map { String(cString: $0.pointee.name) } ?? ""
        id = g_dbus_connection_register_object(bus.connection, path, node.pointee.interfaces?[0], &Self.vtable, Unmanaged.passUnretained(self).toOpaque(), nil, &error)
        guard id != 0 else { Self.report(path, error); return nil }
    }

    deinit {
        if id != 0 { g_dbus_connection_unregister_object(bus.connection, id) }
        g_dbus_node_info_unref(node)
    }

    func emit(_ signal: String, _ arguments: [DBusValue] = []) { bus.emit(path: path, interface: interface, signal: signal, arguments: .tuple(arguments)) }

    private static func report(_ path: String, _ error: UnsafeMutablePointer<GError>?) {
        FileHandle.standardError.write(Data("alkugram: D-Bus object \(path): \(DBusError(error))\n".utf8))
    }
}
