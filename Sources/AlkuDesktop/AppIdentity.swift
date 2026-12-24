import CGio
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Who the app is to the desktop (branch mac4-desktop): the application id org.alkugram.AlkuGram, which names its
/// .desktop file, its icon and, through GLib's program name, the window's WM_CLASS on X11 ("org.alkugram.AlkuGram",
/// "AlkuGram") and its app_id on Wayland, so the dock groups the window with the launcher and the badge.
public enum AppIdentity {
    public static let id = "org.alkugram.AlkuGram"
    public static let name = "AlkuGram"

    /// Before GTK starts: the program name (WM_CLASS's instance, Wayland's app_id) and the application name.
    public static func prepare() {
        g_set_prgname(id)
        g_set_application_name(name)
    }

    /// After GTK started: the windows' icon from the icon theme, with the app's own icons searched too.
    public static func apply(iconSearchPath: String?) {
        typealias WithText = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>) -> Void
        if let display = pointer("gdk_display_get_default") {
            if let iconSearchPath, let theme = pointer("gtk_icon_theme_get_for_display", display),
               let add = symbol("gtk_icon_theme_add_search_path") {
                unsafeBitCast(add, to: WithText.self)(theme, iconSearchPath)
            }
            // X11: WM_CLASS's class (GDK would capitalise the program name); Wayland's app_id is the program name.
            let type = g_type_name_from_instance(display.assumingMemoryBound(to: GTypeInstance.self)).map { String(cString: $0) }
            if type == "GdkX11Display", let setClass = symbol("gdk_x11_display_set_program_class") {
                unsafeBitCast(setClass, to: WithText.self)(display, name)
            }
        }
        call("gtk_window_set_default_icon_name", id)
    }

    // GTK and GDK are in the process already (Loom's host links them); they are looked up rather than imported, so
    // this module needs no GTK headers.
    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? { dlsym(UnsafeMutableRawPointer(bitPattern: 0), name) }

    private static func call(_ name: String, _ text: String) {
        typealias Function = @convention(c) (UnsafePointer<CChar>) -> Void
        guard let function = symbol(name) else { return }
        unsafeBitCast(function, to: Function.self)(text)
    }

    private static func pointer(_ name: String, _ argument: UnsafeMutableRawPointer? = nil) -> UnsafeMutableRawPointer? {
        guard let function = symbol(name) else { return nil }
        if let argument {
            typealias Function = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
            return unsafeBitCast(function, to: Function.self)(argument)
        }
        typealias Function = @convention(c) () -> UnsafeMutableRawPointer?
        return unsafeBitCast(function, to: Function.self)()
    }
}

/// The X11 top-level windows' WM_NAME, WM_CLASS and _NET_WM_ICON sizes (for checking the identity in a headless X
/// server, which has no xprop): libX11 is in the process when GTK runs on X11.
public enum X11Windows {
    public struct Info: CustomStringConvertible {
        public var name: String
        public var instance: String
        public var className: String
        public var iconSizes: [String]
        public var description: String { "WM_NAME \"\(name)\", WM_CLASS \"\(instance)\", \"\(className)\", _NET_WM_ICON \(iconSizes.isEmpty ? "none" : iconSizes.joined(separator: " "))" }
    }

    public static func list() -> [Info] {
        func fn<T>(_ name: String, _ type: T.Type) -> T? { dlsym(UnsafeMutableRawPointer(bitPattern: 0), name).map { unsafeBitCast($0, to: type) } }
        typealias Display = OpaquePointer
        guard let open = fn("XOpenDisplay", (@convention(c) (UnsafePointer<CChar>?) -> Display?).self),
              let root = fn("XDefaultRootWindow", (@convention(c) (Display) -> UInt).self),
              let query = fn("XQueryTree", (@convention(c) (Display, UInt, UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UnsafeMutablePointer<UInt>?>, UnsafeMutablePointer<UInt32>) -> Int32).self),
              let fetch = fn("XFetchName", (@convention(c) (Display, UInt, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32).self),
              let classHint = fn("XGetClassHint", (@convention(c) (Display, UInt, UnsafeMutableRawPointer) -> Int32).self),
              let atom = fn("XInternAtom", (@convention(c) (Display, UnsafePointer<CChar>, Int32) -> UInt).self),
              let property = fn("XGetWindowProperty", (@convention(c) (Display, UInt, UInt, Int, Int, Int32, UInt, UnsafeMutablePointer<UInt>, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>) -> Int32).self),
              let free = fn("XFree", (@convention(c) (UnsafeMutableRawPointer?) -> Int32).self),
              let close = fn("XCloseDisplay", (@convention(c) (Display) -> Int32).self),
              let display = open(nil) else { return [] }
        defer { _ = close(display) }
        var rootReturn: UInt = 0, parent: UInt = 0, count: UInt32 = 0
        var children: UnsafeMutablePointer<UInt>?
        guard query(display, root(display), &rootReturn, &parent, &children, &count) != 0, let children else { return [] }
        defer { _ = free(children) }
        let iconAtom = atom(display, "_NET_WM_ICON", 0)
        var result: [Info] = []
        for index in 0 ..< Int(count) {
            let window = children[index]
            // XClassHint: res_name, res_class.
            var hint: [UnsafeMutablePointer<CChar>?] = [nil, nil]
            guard hint.withUnsafeMutableBytes({ classHint(display, window, $0.baseAddress!) }) != 0 else { continue }
            var info = Info(name: "", instance: hint[0].map { String(cString: $0) } ?? "", className: hint[1].map { String(cString: $0) } ?? "", iconSizes: [])
            _ = free(hint[0]); _ = free(hint[1])
            var name: UnsafeMutablePointer<CChar>?
            if fetch(display, window, &name) != 0, let name { info.name = String(cString: name); _ = free(name) }
            var type: UInt = 0, format: Int32 = 0, items: UInt = 0, after: UInt = 0
            var data: UnsafeMutablePointer<UInt8>?
            if property(display, window, iconAtom, 0, 1 << 22, 0, 0, &type, &format, &items, &after, &data) == 0, let data {
                // CARDINAL[] in longs: width, height, pixels…, repeated.
                let longs = UnsafeRawPointer(data).assumingMemoryBound(to: UInt.self)
                var at = 0
                while at + 2 <= Int(items) {
                    let w = Int(longs[at]), h = Int(longs[at + 1])
                    info.iconSizes.append("\(w)x\(h)")
                    at += 2 + w * h
                }
                _ = free(data)
            }
            result.append(info)
        }
        return result
    }
}
