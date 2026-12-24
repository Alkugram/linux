import Foundation

/// The app's icon in the desktop's tray: a StatusNotifierItem (KDE, Xfce, Cinnamon, Budgie, sway's waybar, and GNOME with the
/// AppIndicator extension). The desktop draws it; this tells it the picture, the tooltip and the menu, and hears its clicks.
/// `hasHost` says whether there is a tray at all: a desktop without one has nobody at org.kde.StatusNotifierWatcher.
public final class TrayIcon {
    public struct Picture: Equatable {
        public var width: Int, height: Int
        /// ARGB, 8 bits each, row by row, not premultiplied.
        public var argb: [UInt8]
        public init(width: Int, height: Int, argb: [UInt8]) { self.width = width; self.height = height; self.argb = argb }
    }

    static let watcher = "org.kde.StatusNotifierWatcher", watcherPath = "/StatusNotifierWatcher"
    static let path = "/StatusNotifierItem", menuPath = "/StatusNotifierItem/Menu"
    static let xml = """
    <node>
      <interface name="org.kde.StatusNotifierItem">
        <property name="Category" type="s" access="read"/><property name="Id" type="s" access="read"/><property name="Title" type="s" access="read"/>
        <property name="Status" type="s" access="read"/><property name="WindowId" type="i" access="read"/><property name="IconThemePath" type="s" access="read"/>
        <property name="IconName" type="s" access="read"/><property name="IconPixmap" type="a(iiay)" access="read"/>
        <property name="OverlayIconName" type="s" access="read"/><property name="OverlayIconPixmap" type="a(iiay)" access="read"/>
        <property name="AttentionIconName" type="s" access="read"/><property name="AttentionIconPixmap" type="a(iiay)" access="read"/><property name="AttentionMovieName" type="s" access="read"/>
        <property name="ToolTip" type="(sa(iiay)ss)" access="read"/><property name="ItemIsMenu" type="b" access="read"/><property name="Menu" type="o" access="read"/>
        <method name="Activate"><arg name="x" type="i" direction="in"/><arg name="y" type="i" direction="in"/></method>
        <method name="SecondaryActivate"><arg name="x" type="i" direction="in"/><arg name="y" type="i" direction="in"/></method>
        <method name="ContextMenu"><arg name="x" type="i" direction="in"/><arg name="y" type="i" direction="in"/></method>
        <method name="Scroll"><arg name="delta" type="i" direction="in"/><arg name="orientation" type="s" direction="in"/></method>
        <method name="ProvideXdgActivationToken"><arg name="token" type="s" direction="in"/></method>
        <signal name="NewTitle"/><signal name="NewIcon"/><signal name="NewAttentionIcon"/><signal name="NewOverlayIcon"/><signal name="NewToolTip"/>
        <signal name="NewStatus"><arg name="status" type="s"/></signal>
      </interface>
    </node>
    """

    private let bus: DBusConnection
    private let id: String, title: String
    public let menu: TrayMenu
    /// A click on the icon, with the token that lets the window come to the front (Wayland), where the desktop gives one.
    public var onActivate: ((String?) -> Void)?
    /// The desktop got a tray, or lost it; first told once the answer is there.
    public var onHost: ((Bool) -> Void)?
    /// nil until the desktop has answered.
    public private(set) var hasHost: Bool?
    public private(set) var isShown = false
    private var pictures: [Picture] = []
    private var tooltip = ""
    private var token: String?
    private var object: DBusObject?
    private var name = ""
    private static var count = 0

    public init(bus: DBusConnection, id: String = AppIdentity.id, title: String = AppIdentity.name) {
        self.bus = bus
        self.id = id
        self.title = title
        menu = TrayMenu(bus: bus, path: Self.menuPath)
    }

    /// Starts to follow the desktop's tray.
    public func start() {
        bus.subscribe(sender: "org.freedesktop.DBus", path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus", signal: "NameOwnerChanged") { [weak self] _, arguments in
            guard arguments[0]?.asString == Self.watcher else { return }
            // A new watcher (the panel restarted) knows nothing of the icon.
            if arguments[2]?.asString?.isEmpty == false { self?.ask() } else { self?.found(false) }
        }
        for signal in ["StatusNotifierHostRegistered", "StatusNotifierHostUnregistered"] {
            bus.subscribe(sender: Self.watcher, path: Self.watcherPath, interface: Self.watcher, signal: signal) { [weak self] _, _ in self?.ask() }
        }
        ask()
    }

    private func ask() {
        bus.call(Self.watcher, path: Self.watcherPath, interface: "org.freedesktop.DBus.Properties", method: "Get",
                 arguments: .tuple([.string(Self.watcher), .string("IsStatusNotifierHostRegistered")])) { [weak self] reply in
            var host = false
            if case let .success(value) = reply { host = value[0]?.asBool ?? false }
            self?.found(host)
            if host { self?.register() }
        }
    }

    private func found(_ host: Bool) {
        guard host != hasHost else { return }
        hasHost = host
        onHost?(host)
    }

    public func show(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        if shown {
            object = DBusObject(bus: bus, path: Self.path, xml: Self.xml, property: { [weak self] in self?.property($0) }, call: { [weak self] in self?.call($0, $1); return nil })
            Self.count += 1
            name = "org.kde.StatusNotifierItem-\(ProcessInfo.processInfo.processIdentifier)-\(Self.count)"
            // A sandbox may keep names back: the connection's own one does too.
            if !bus.requestName(name) { name = bus.uniqueName }
            if hasHost == true { register() }
        } else {
            // The watcher sees the name go and takes the icon away.
            if !name.hasPrefix(":") { bus.releaseName(name) }
            object = nil
        }
    }

    private func register() {
        guard isShown else { return }
        bus.call(Self.watcher, path: Self.watcherPath, interface: Self.watcher, method: "RegisterStatusNotifierItem", arguments: .tuple([.string(name)])) { reply in
            if case let .failure(error) = reply { FileHandle.standardError.write(Data("alkugram: tray icon: \(error)\n".utf8)) }
        }
    }

    /// The icon in the sizes a tray may want, and the text over it.
    public func set(_ pictures: [Picture], tooltip: String) {
        if pictures != self.pictures { self.pictures = pictures; object?.emit("NewIcon") }
        if tooltip != self.tooltip { self.tooltip = tooltip; object?.emit("NewToolTip") }
    }

    private static func pixmaps(_ pictures: [Picture]) -> DBusValue {
        .array("(iiay)", pictures.map { .tuple([.int32(Int32($0.width)), .int32(Int32($0.height)), .bytes($0.argb)]) })
    }

    func property(_ name: String) -> DBusValue? {
        switch name {
        case "Category": return .string("Communications")
        case "Id": return .string(id)
        case "Title": return .string(title)
        case "Status": return .string("Active")
        case "WindowId": return .int32(0)
        // The picture carries the count; the name is for a tray that takes no pictures.
        case "IconName": return .string(pictures.isEmpty ? id : "")
        case "IconPixmap": return Self.pixmaps(pictures)
        case "IconThemePath", "OverlayIconName", "AttentionIconName", "AttentionMovieName": return .string("")
        case "OverlayIconPixmap", "AttentionIconPixmap": return Self.pixmaps([])
        case "ToolTip": return .tuple([.string(""), Self.pixmaps([]), .string(title), .string(tooltip)])
        case "ItemIsMenu": return .bool(false)
        case "Menu": return .objectPath(Self.menuPath)
        default: return nil
        }
    }

    private func call(_ method: String, _ arguments: DBusValue) {
        switch method {
        case "ProvideXdgActivationToken": token = arguments[0]?.asString
        case "Activate", "SecondaryActivate":
            onActivate?(token)
            token = nil
        default: break
        }
    }
}
