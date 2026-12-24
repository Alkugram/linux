import CGtk
import Foundation

/// The main window's full screen state (Loom's window has no call for it: GTK's own is used).
enum FullScreen {
    private static func window<T>(titled matches: (String) -> Bool = { !others.contains($0) }, _ body: (UnsafeMutablePointer<GtkWindow>) -> T) -> T? {
        guard let list = gtk_window_get_toplevels() else { return nil }
        for index in 0..<g_list_model_get_n_items(list) {
            guard let item = g_list_model_get_item(list, index) else { continue }
            defer { g_object_unref(item) }
            let window = item.assumingMemoryBound(to: GtkWindow.self)
            if gtk_window_get_transient_for(window) == nil, matches(gtk_window_get_title(window).map { String(cString: $0) } ?? "") { return body(window) }
        }
        return nil
    }

    /// The main window, for what is put into it (Widgets+Host.swift).
    static var mainWindow: UnsafeMutableRawPointer? { window { UnsafeMutableRawPointer($0) } }

    static var isOn: Bool { window { gtk_window_is_fullscreen($0) != 0 } ?? false }

    /// Full screen or maximized: a size that is not the user's own.
    static var fillsScreen: Bool { window { gtk_window_is_fullscreen($0) != 0 || gtk_window_is_maximized($0) != 0 } ?? false }

    /// What the window is to be opened with to look as it does now. Its content is less high by the title bar, which GTK counts in:
    /// opened with the content's size the window got lower with every start.
    static var restorableSize: CGSize? {
        window { window -> CGSize? in
            var width: Int32 = 0, height: Int32 = 0
            gtk_window_get_default_size(window, &width, &height)
            return width > 0 && height > 0 ? CGSize(width: Double(width), height: Double(height)) : nil
        } ?? nil
    }

    private static func widget(_ window: UnsafeMutablePointer<GtkWindow>) -> UnsafeMutablePointer<GtkWidget> { UnsafeMutableRawPointer(window).assumingMemoryBound(to: GtkWidget.self) }
    /// The main window on the screen, or put away (Tray+Host.swift): `window.show()` brings it back.
    static var isShown: Bool { window { gtk_widget_get_visible(widget($0)) != 0 } ?? false }
    static var isWayland: Bool {
        guard let display = gdk_display_get_default() else { return false }
        return String(cString: g_type_name_from_instance(UnsafeMutableRawPointer(display).assumingMemoryBound(to: GTypeInstance.self))) == "GdkWaylandDisplay"
    }
    /// Whether windows can be see-through: always on Wayland, on X11 only while a compositor runs.
    static var isComposited: Bool { gdk_display_get_default().map { gdk_display_is_composited($0) != 0 } ?? true }
    /// The size of the monitor the main window is on.
    static var monitorSize: CGSize? {
        window { window -> CGSize? in
            guard let display = gdk_display_get_default(), let surface = gtk_native_get_surface(OpaquePointer(window)),
                  let monitor = gdk_display_get_monitor_at_surface(display, surface) else { return nil }
            var area = GdkRectangle()
            gdk_monitor_get_geometry(monitor, &area)
            return area.width > 0 && area.height > 0 ? CGSize(width: Double(area.width), height: Double(area.height)) : nil
        } ?? nil
    }
    static func hide() { _ = window { gtk_widget_set_visible(widget($0), 0) } }
    static func minimize() { _ = window { gtk_window_minimize($0) } }

    /// The titles of other windows (a video chat's), so that they are not taken for the main one.
    static var others: Set<String> = []

    /// GTK's window by its title, the main one without.
    static func pointer(titled title: String?) -> UnsafeMutableRawPointer? {
        window(titled: { title == nil ? !others.contains($0) : $0 == title }) { UnsafeMutableRawPointer($0) }
    }

    /// Another window, by its title.
    static func set(_ on: Bool, titled title: String) {
        _ = window(titled: { $0 == title }) { if on { gtk_window_fullscreen($0) } else { gtk_window_unfullscreen($0) } }
    }

    static func set(_ on: Bool) {
        _ = window { if on { gtk_window_fullscreen($0) } else { gtk_window_unfullscreen($0) } }
    }

    /// The main window cannot be made smaller than this (GTK's size request; Loom's window has no call for it).
    static func setMinimumSize(width: Double, height: Double) {
        _ = window { gtk_widget_set_size_request(UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWidget.self), Int32(width), Int32(height)) }
    }

    /// Brings a window to the front with the token of the click that asked for it (xdg-activation, or X11's startup id).
    static func activate(_ token: String, titled title: String? = nil) {
        _ = window(titled: { title == nil ? !others.contains($0) : $0 == title }) { gtk_window_set_startup_id($0, token) }
    }

    /// Which buttons the title bar has and at which side, as a skin wants them (gtk-decoration-layout).
    static func setButtons(_ layout: String) {
        guard let settings = gtk_settings_get_default() else { return }
        var value = GValue()
        g_value_init(&value, GType(16 << 2)) // G_TYPE_STRING
        g_value_set_string(&value, layout)
        g_object_set_property(UnsafeMutableRawPointer(settings).assumingMemoryBound(to: GObject.self), "gtk-decoration-layout", &value)
        g_value_unset(&value)
    }

    /// The title bar and GTK's own menus and dialogs, light or dark as the app's theme is.
    static func setDark(_ dark: Bool) {
        guard let settings = gtk_settings_get_default() else { return }
        var value = GValue()
        g_value_init(&value, GType(5 << 2)) // G_TYPE_BOOLEAN
        g_value_set_boolean(&value, dark ? 1 : 0)
        g_object_set_property(UnsafeMutableRawPointer(settings).assumingMemoryBound(to: GObject.self), "gtk-application-prefer-dark-theme", &value)
        g_value_unset(&value)
    }
}
