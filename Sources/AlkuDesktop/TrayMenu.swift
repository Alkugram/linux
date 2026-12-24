import Foundation

/// A menu for the desktop to draw (com.canonical.dbusmenu), one level deep: what the tray icon opens.
public final class TrayMenu {
    public struct Item: Equatable {
        public var id: String
        public var title: String
        /// A check mark; nil for a plain item.
        public var isOn: Bool?
        public static let separator = Item(id: "", title: "")
        public init(id: String, title: String, isOn: Bool? = nil) { self.id = id; self.title = title; self.isOn = isOn }
    }

    static let xml = """
    <node>
      <interface name="com.canonical.dbusmenu">
        <property name="Version" type="u" access="read"/><property name="TextDirection" type="s" access="read"/>
        <property name="Status" type="s" access="read"/><property name="IconThemePath" type="as" access="read"/>
        <method name="GetLayout"><arg type="i" name="parentId" direction="in"/><arg type="i" name="recursionDepth" direction="in"/><arg type="as" name="propertyNames" direction="in"/>
          <arg type="u" name="revision" direction="out"/><arg type="(ia{sv}av)" name="layout" direction="out"/></method>
        <method name="GetGroupProperties"><arg type="ai" name="ids" direction="in"/><arg type="as" name="propertyNames" direction="in"/><arg type="a(ia{sv})" name="properties" direction="out"/></method>
        <method name="GetProperty"><arg type="i" name="id" direction="in"/><arg type="s" name="name" direction="in"/><arg type="v" name="value" direction="out"/></method>
        <method name="Event"><arg type="i" name="id" direction="in"/><arg type="s" name="eventId" direction="in"/><arg type="v" name="data" direction="in"/><arg type="u" name="timestamp" direction="in"/></method>
        <method name="EventGroup"><arg type="a(isvu)" name="events" direction="in"/><arg type="ai" name="idErrors" direction="out"/></method>
        <method name="AboutToShow"><arg type="i" name="id" direction="in"/><arg type="b" name="needUpdate" direction="out"/></method>
        <method name="AboutToShowGroup"><arg type="ai" name="ids" direction="in"/><arg type="ai" name="updatesNeeded" direction="out"/><arg type="ai" name="idErrors" direction="out"/></method>
        <signal name="ItemsPropertiesUpdated"><arg type="a(ia{sv})" name="updatedProps"/><arg type="a(ias)" name="removedProps"/></signal>
        <signal name="LayoutUpdated"><arg type="u" name="revision"/><arg type="i" name="parent"/></signal>
        <signal name="ItemActivationRequested"><arg type="i" name="id"/><arg type="u" name="timestamp"/></signal>
      </interface>
    </node>
    """

    public var onPick: ((String) -> Void)?
    public private(set) var items: [Item] = []
    private var revision: UInt32 = 1
    private var object: DBusObject?

    init(bus: DBusConnection, path: String) {
        object = DBusObject(bus: bus, path: path, xml: Self.xml, property: { name in
            switch name {
            case "Version": return .uint32(3)
            case "TextDirection": return .string("ltr")
            case "Status": return .string("normal")
            case "IconThemePath": return .strings([])
            default: return nil
            }
        }, call: { [weak self] in self?.call($0, $1) })
    }

    public func set(_ items: [Item]) {
        guard items != self.items else { return }
        self.items = items
        revision += 1
        object?.emit("LayoutUpdated", [.uint32(revision), .int32(0)])
    }

    /// Item n has the id n + 1; 0 is the menu itself.
    private func properties(_ id: Int32) -> DBusValue? {
        if id == 0 { return .dict([("children-display", .string("submenu"))]) }
        guard items.indices.contains(Int(id) - 1) else { return nil }
        let item = items[Int(id) - 1]
        if item == .separator { return .dict([("type", .string("separator"))]) }
        // An underscore marks the letter to press: a real one is doubled.
        var fields: [(String, DBusValue)] = [("label", .string(item.title.replacingOccurrences(of: "_", with: "__"))), ("enabled", .bool(true)), ("visible", .bool(true))]
        if let on = item.isOn { fields += [("toggle-type", .string("checkmark")), ("toggle-state", .int32(on ? 1 : 0))] }
        return .dict(fields)
    }

    private func event(_ id: Int32, _ name: String?) {
        guard name == "clicked", items.indices.contains(Int(id) - 1), items[Int(id) - 1] != .separator else { return }
        let picked = items[Int(id) - 1].id
        // After the answer: Quit would leave the desktop waiting for it.
        DispatchQueue.main.async { [weak self] in self?.onPick?(picked) }
    }

    private func call(_ method: String, _ arguments: DBusValue) -> DBusValue? {
        let id = arguments[0]?.asInt32 ?? 0
        switch method {
        case "GetLayout":
            var children: [DBusValue] = []
            if id == 0, arguments[1]?.asInt32 != 0 {
                children = items.indices.map { .variant(.tuple([.int32(Int32($0 + 1)), properties(Int32($0 + 1))!, .array("v", [])])) }
            }
            return .tuple([.uint32(revision), .tuple([.int32(id), properties(id) ?? .dict([]), .array("v", children)])])
        case "GetGroupProperties":
            var ids = (arguments[0]?.asArray ?? []).compactMap(\.asInt32)
            if ids.isEmpty { ids = (0 ... Int32(items.count)).map { $0 } }
            return .tuple([.array("(ia{sv})", ids.compactMap { id in properties(id).map { .tuple([.int32(id), $0]) } })])
        case "GetProperty":
            guard case let .dict(fields)? = properties(id), let name = arguments[1]?.asString, let value = fields.first(where: { $0.0 == name }) else { return .tuple([.variant(.string(""))]) }
            return .tuple([.variant(value.1)])
        case "Event": event(id, arguments[1]?.asString)
        case "EventGroup":
            for entry in arguments[0]?.asArray ?? [] { if let id = entry[0]?.asInt32 { event(id, entry[1]?.asString) } }
            return .tuple([.array("i", [])])
        case "AboutToShow": return .tuple([.bool(false)])
        case "AboutToShowGroup": return .tuple([.array("i", []), .array("i", [])])
        default: break
        }
        return nil
    }
}
