import CGio
import Foundation

/// A D-Bus value, built into a GVariant for GDBus (and read back from replies and signals).
public indirect enum DBusValue: Equatable, CustomStringConvertible {
    case string(String)
    case objectPath(String)
    case bool(Bool)
    case byte(UInt8)
    case int32(Int32)
    case uint32(UInt32)
    case int64(Int64)
    case double(Double)
    /// `as`
    case strings([String])
    /// `ao`
    case objectPaths([String])
    /// `a{ss}`, in key order.
    case texts([(String, String)])
    /// `ay`
    case bytes([UInt8])
    /// `a{sv}`, in key order.
    case dict([(String, DBusValue)])
    case tuple([DBusValue])
    case variant(DBusValue)
    /// An array of anything else, with its elements' signature ("(iiay)").
    case array(String, [DBusValue])

    public static func == (a: DBusValue, b: DBusValue) -> Bool { a.description == b.description && a.signature == b.signature }

    /// The D-Bus type signature.
    public var signature: String {
        switch self {
        case .string: return "s"
        case .objectPath: return "o"
        case .bool: return "b"
        case .byte: return "y"
        case .int32: return "i"
        case .uint32: return "u"
        case .int64: return "x"
        case .double: return "d"
        case .strings: return "as"
        case .objectPaths: return "ao"
        case .texts: return "a{ss}"
        case .bytes: return "ay"
        case .dict: return "a{sv}"
        case let .tuple(items): return "(" + items.map(\.signature).joined() + ")"
        case .variant: return "v"
        case let .array(type, _): return "a" + type
        }
    }

    public var description: String {
        switch self {
        case let .string(s): return "\"\(s)\""
        case let .objectPath(s): return "objectpath \"\(s)\""
        case let .bool(b): return b ? "true" : "false"
        case let .byte(b): return "byte \(b)"
        case let .int32(i): return "int32 \(i)"
        case let .uint32(u): return "uint32 \(u)"
        case let .int64(i): return "int64 \(i)"
        case let .double(d): return "\(d)"
        case let .strings(list): return "[" + list.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
        case let .objectPaths(list): return "[" + list.map { "objectpath \"\($0)\"" }.joined(separator: ", ") + "]"
        case let .texts(pairs): return "{" + pairs.map { "\"\($0.0)\": \"\($0.1)\"" }.joined(separator: ", ") + "}"
        case let .bytes(bytes): return "<\(bytes.count) bytes>"
        case let .dict(pairs): return "{" + pairs.map { "\"\($0.0)\": \($0.1)" }.joined(separator: ", ") + "}"
        case let .tuple(items): return "(" + items.map(\.description).joined(separator: ", ") + ")"
        case let .variant(v): return "<\(v)>"
        case let .array(_, items): return "[" + items.map(\.description).joined(separator: ", ") + "]"
        }
    }

    public var asString: String? {
        switch self {
        case let .string(s), let .objectPath(s): return s
        case let .variant(v): return v.asString
        default: return nil
        }
    }

    public var asUInt32: UInt32? {
        switch self {
        case let .uint32(u): return u
        case let .int32(i): return UInt32(bitPattern: i)
        case let .variant(v): return v.asUInt32
        default: return nil
        }
    }

    public var asDouble: Double? {
        switch self {
        case let .double(d): return d
        case let .int64(i): return Double(i)
        case let .variant(v): return v.asDouble
        default: return nil
        }
    }

    public var asObjectPaths: [String]? {
        switch self {
        case let .objectPaths(list): return list
        case let .variant(v): return v.asObjectPaths
        default: return nil
        }
    }

    public var asInt32: Int32? {
        switch self {
        case let .int32(i): return i
        case let .uint32(u): return Int32(bitPattern: u)
        case let .variant(v): return v.asInt32
        default: return nil
        }
    }

    public var asBool: Bool? {
        switch self {
        case let .bool(b): return b
        case let .variant(v): return v.asBool
        default: return nil
        }
    }

    public var asStrings: [String]? {
        switch self {
        case let .strings(list): return list
        case let .variant(v): return v.asStrings
        default: return nil
        }
    }

    public var asArray: [DBusValue]? {
        switch self {
        case let .array(_, items): return items
        case let .variant(v): return v.asArray
        default: return nil
        }
    }

    public subscript(index: Int) -> DBusValue? {
        if case let .tuple(items) = self, items.indices.contains(index) { return items[index] }
        return nil
    }

    /// A new floating GVariant (a container that takes it consumes it).
    func makeVariant() -> OpaquePointer {
        switch self {
        case let .string(s): return g_variant_new_string(s)
        case let .objectPath(s): return g_variant_new_object_path(s)
        case let .bool(b): return g_variant_new_boolean(b ? 1 : 0)
        case let .byte(b): return g_variant_new_byte(b)
        case let .int32(i): return g_variant_new_int32(i)
        case let .uint32(u): return g_variant_new_uint32(u)
        case let .int64(i): return g_variant_new_int64(gint64(i))
        case let .double(d): return g_variant_new_double(d)
        case let .strings(list): return Self.array("s", list.map { g_variant_new_string($0) })
        case let .objectPaths(list): return Self.array("o", list.map { g_variant_new_object_path($0) })
        case let .texts(pairs): return Self.array("{ss}", pairs.map { g_variant_new_dict_entry(g_variant_new_string($0.0), g_variant_new_string($0.1)) })
        case let .bytes(bytes):
            let type = g_variant_type_new("y")
            defer { g_variant_type_free(type) }
            return bytes.withUnsafeBytes { g_variant_new_fixed_array(type, $0.baseAddress, gsize(bytes.count), 1) }
        case let .dict(pairs):
            return Self.array("{sv}", pairs.map { g_variant_new_dict_entry(g_variant_new_string($0.0), g_variant_new_variant($0.1.makeVariant())) })
        case let .tuple(items):
            var children: [OpaquePointer?] = items.map { $0.makeVariant() }
            return g_variant_new_tuple(&children, gsize(children.count))
        case let .variant(v): return g_variant_new_variant(v.makeVariant())
        case let .array(type, items): return Self.array(type, items.map { $0.makeVariant() })
        }
    }

    /// Built into a GVariant and read back (for tests).
    func roundTrip() -> DBusValue {
        let variant = g_variant_ref_sink(makeVariant())!
        defer { g_variant_unref(variant) }
        return DBusValue(variant)
    }

    private static func array(_ type: String, _ children: [OpaquePointer?]) -> OpaquePointer {
        let childType = g_variant_type_new(type)
        defer { g_variant_type_free(childType) }
        var children = children
        return g_variant_new_array(childType, &children, gsize(children.count))
    }

    /// Reads a GVariant (the basic types, arrays of strings and bytes, `a{sv}`, tuples and variants).
    init(_ variant: OpaquePointer) {
        let type = String(cString: g_variant_get_type_string(variant))
        func children() -> [OpaquePointer] {
            (0 ..< Int(g_variant_n_children(variant))).map { g_variant_get_child_value(variant, gsize($0)) }
        }
        func read(_ child: OpaquePointer) -> DBusValue {
            defer { g_variant_unref(child) }
            return DBusValue(child)
        }
        switch type {
        case "s": self = .string(String(cString: g_variant_get_string(variant, nil)))
        case "o": self = .objectPath(String(cString: g_variant_get_string(variant, nil)))
        case "b": self = .bool(g_variant_get_boolean(variant) != 0)
        case "y": self = .byte(g_variant_get_byte(variant))
        case "i": self = .int32(g_variant_get_int32(variant))
        case "u": self = .uint32(g_variant_get_uint32(variant))
        case "x": self = .int64(Int64(g_variant_get_int64(variant)))
        case "d": self = .double(g_variant_get_double(variant))
        case "v":
            let inner = g_variant_get_variant(variant)!
            self = .variant(read(inner))
        case "as": self = .strings(children().map { read($0).asString ?? "" })
        case "ao": self = .objectPaths(children().map { read($0).asString ?? "" })
        case "a{ss}":
            self = .texts(children().map { entry in
                defer { g_variant_unref(entry) }
                return (read(g_variant_get_child_value(entry, 0)!).asString ?? "", read(g_variant_get_child_value(entry, 1)!).asString ?? "")
            })
        case "ay": self = .bytes(children().map { if case let .byte(b) = read($0) { return b } else { return 0 } })
        case "a{sv}":
            self = .dict(children().map { entry in
                defer { g_variant_unref(entry) }
                let key = g_variant_get_child_value(entry, 0)!, value = g_variant_get_child_value(entry, 1)!
                // a{sv}'s values are variants: kept as what they hold, as `.dict` builds them.
                var held = read(value)
                if case let .variant(inner) = held { held = inner }
                return (read(key).asString ?? "", held)
            })
        default:
            if type.hasPrefix("(") {
                self = .tuple(children().map(read))
            } else if type.hasPrefix("a"), !type.hasPrefix("a{") {
                self = .array(String(type.dropFirst()), children().map(read))
            } else {
                self = .string(String(cString: g_variant_print(variant, 1)))
            }
        }
    }
}

/// A connection to the session (or the system) bus through GDBus. Replies and signals arrive on the GLib main context, which the
/// GTK loop runs (the main thread).
public final class DBusConnection {
    let connection: OpaquePointer
    private var subscriptions: [guint] = []

    init(_ connection: OpaquePointer) { self.connection = connection }

    deinit {
        for id in subscriptions { g_dbus_connection_signal_unsubscribe(connection, id) }
        g_object_unref(gpointer(connection))
    }

    /// The session bus, or nil (with the reason) when there is none (no DBUS_SESSION_BUS_ADDRESS, no daemon).
    public static func session() -> Result<DBusConnection, DBusError> {
        var error: UnsafeMutablePointer<GError>?
        guard let connection = g_bus_get_sync(G_BUS_TYPE_SESSION, nil, &error) else { return .failure(DBusError(error)) }
        return .success(DBusConnection(connection))
    }

    /// The system bus (GeoClue lives there), or nil with the reason.
    public static func system() -> Result<DBusConnection, DBusError> {
        var error: UnsafeMutablePointer<GError>?
        guard let connection = g_bus_get_sync(G_BUS_TYPE_SYSTEM, nil, &error) else { return .failure(DBusError(error)) }
        return .success(DBusConnection(connection))
    }

    /// This connection's unique name on the bus (":1.42").
    public var uniqueName: String { g_dbus_connection_get_unique_name(connection).map { String(cString: $0) } ?? "" }

    /// Calls a method; `done` gets the reply's arguments (a tuple) or the error, on the main context.
    public func call(_ destination: String, path: String, interface: String, method: String, arguments: DBusValue = .tuple([]),
                     timeout: Int32 = 5000, done: ((Result<DBusValue, DBusError>) -> Void)? = nil) {
        let box = Unmanaged.passRetained(CallBox(self, done)).toOpaque()
        g_dbus_connection_call(connection, destination, path, interface, method, arguments.makeVariant(), nil, G_DBUS_CALL_FLAGS_NONE,
                               timeout, nil, { _, result, data in
            let box = Unmanaged<CallBox>.fromOpaque(data!).takeRetainedValue()
            var error: UnsafeMutablePointer<GError>?
            let reply = g_dbus_connection_call_finish(box.bus.connection, result, &error)
            if let reply {
                let value = DBusValue(reply)
                g_variant_unref(reply)
                box.done?(.success(value))
            } else {
                box.done?(.failure(DBusError(error)))
            }
        }, box)
    }

    /// Calls a method and waits for the reply (for short calls at start and in tests).
    public func callSync(_ destination: String, path: String, interface: String, method: String, arguments: DBusValue = .tuple([]),
                         timeout: Int32 = 2000) -> Result<DBusValue, DBusError> {
        var error: UnsafeMutablePointer<GError>?
        guard let reply = g_dbus_connection_call_sync(connection, destination, path, interface, method, arguments.makeVariant(), nil,
                                                      G_DBUS_CALL_FLAGS_NONE, timeout, nil, &error) else { return .failure(DBusError(error)) }
        defer { g_variant_unref(reply) }
        return .success(DBusValue(reply))
    }

    /// Sends a signal (to everyone listening, or to `destination`).
    @discardableResult
    public func emit(path: String, interface: String, signal: String, arguments: DBusValue, destination: String? = nil) -> Bool {
        var error: UnsafeMutablePointer<GError>?
        let ok = g_dbus_connection_emit_signal(connection, destination, path, interface, signal, arguments.makeVariant(), &error) != 0
        if !ok { FileHandle.standardError.write(Data("alkugram: D-Bus signal \(signal): \(DBusError(error).message)\n".utf8)) }
        g_dbus_connection_flush_sync(connection, nil, nil)
        return ok
    }

    /// Listens to a signal; `handle` gets its member name and arguments.
    public func subscribe(sender: String?, path: String?, interface: String, signal: String?, handle: @escaping (String, DBusValue) -> Void) {
        let box = Unmanaged.passRetained(SignalBox(handle)).toOpaque()
        let id = g_dbus_connection_signal_subscribe(connection, sender, interface, signal, path, nil, G_DBUS_SIGNAL_FLAGS_NONE, { _, _, _, _, member, parameters, data in
            guard let data, let parameters else { return }
            let box = Unmanaged<SignalBox>.fromOpaque(data).takeUnretainedValue()
            box.handle(member.map { String(cString: $0) } ?? "", DBusValue(parameters))
        }, box, { data in
            if let data { Unmanaged<SignalBox>.fromOpaque(data).release() }
        })
        subscriptions.append(id)
    }

    /// Asks for a well-known name (RequestName with DO_NOT_QUEUE); true when this connection owns it now.
    public func requestName(_ name: String) -> Bool {
        let reply = callSync("org.freedesktop.DBus", path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus", method: "RequestName",
                             arguments: .tuple([.string(name), .uint32(4)]))
        if case let .success(value) = reply, let code = value[0]?.asUInt32 { return code == 1 || code == 4 }
        return false
    }

    /// Gives a name back.
    public func releaseName(_ name: String) {
        call("org.freedesktop.DBus", path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus", method: "ReleaseName", arguments: .tuple([.string(name)]))
    }

    private final class CallBox {
        let bus: DBusConnection
        let done: ((Result<DBusValue, DBusError>) -> Void)?
        init(_ bus: DBusConnection, _ done: ((Result<DBusValue, DBusError>) -> Void)?) { self.bus = bus; self.done = done }
    }

    private final class SignalBox {
        let handle: (String, DBusValue) -> Void
        init(_ handle: @escaping (String, DBusValue) -> Void) { self.handle = handle }
    }
}

public struct DBusError: Error, CustomStringConvertible {
    public let message: String

    init(_ error: UnsafeMutablePointer<GError>?) {
        message = error.map { String(cString: $0.pointee.message) } ?? "unknown error"
        name = error.flatMap { g_dbus_error_get_remote_error($0) }.map { text in
            defer { g_free(text) }
            return String(cString: text)
        }
        if let error { g_error_free(error) }
    }

    /// The service's own name for it ("org.freedesktop.DBus.Error.ServiceUnknown").
    public let name: String?

    public init(message: String, name: String? = nil) { self.message = message; self.name = name }

    public var description: String { message }
}

/// Runs the GLib main context for a while (for tests and the fake daemon; the app's GTK loop does it otherwise).
public func runGLibLoop(for seconds: Double, until done: () -> Bool = { false }) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end, !done() {
        _ = g_main_context_iteration(nil, 0)
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002))
    }
}
