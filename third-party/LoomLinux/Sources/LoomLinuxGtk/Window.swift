import CGtk
import Foundation
import LoomLinux

public struct Modifiers: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let shift = Modifiers(rawValue: 1 << 0)
    public static let capsLock = Modifiers(rawValue: 1 << 1)
    public static let control = Modifiers(rawValue: 1 << 2)
    public static let alt = Modifiers(rawValue: 1 << 3)
    public static let superKey = Modifiers(rawValue: 1 << 4)
    public static let button1 = Modifiers(rawValue: 1 << 5)
    public static let button3 = Modifiers(rawValue: 1 << 6)

    init(gdk state: UInt32) {
        var flags: Modifiers = []
        if state & GDK_SHIFT_MASK.rawValue != 0 { flags.insert(.shift) }
        if state & GDK_LOCK_MASK.rawValue != 0 { flags.insert(.capsLock) }
        if state & GDK_CONTROL_MASK.rawValue != 0 { flags.insert(.control) }
        if state & GDK_ALT_MASK.rawValue != 0 { flags.insert(.alt) }
        if state & (GDK_SUPER_MASK.rawValue | GDK_META_MASK.rawValue) != 0 { flags.insert(.superKey) }
        if state & GDK_BUTTON1_MASK.rawValue != 0 { flags.insert(.button1) }
        if state & GDK_BUTTON3_MASK.rawValue != 0 { flags.insert(.button3) }
        self = flags
    }
}

public struct PointerEvent: Sendable {
    public enum Kind: Sendable { case pressed, released, moved, entered, left }
    public var kind: Kind
    public var x: Double
    public var y: Double
    public var button: Int
    public var clicks: Int
    public var modifiers: Modifiers
}

public struct ScrollEvent: Sendable {
    public enum Kind: Sendable { case began, scrolled, ended, decelerate }
    public var kind: Kind
    public var dx: Double
    public var dy: Double
    public var precise: Bool
    public var modifiers: Modifiers

    public init(kind: Kind, dx: Double, dy: Double, precise: Bool, modifiers: Modifiers = []) {
        self.kind = kind
        self.dx = dx
        self.dy = dy
        self.precise = precise
        self.modifiers = modifiers
    }
}

public struct KeyEvent: Sendable {
    public var down: Bool
    public var keyval: UInt32
    public var keycode: UInt32
    public var text: String
    public var plain: String
    public var modifiers: Modifiers
}

public struct DropEvent: Sendable {
    public enum Kind: Sendable { case entered, moved, dropped, left }
    public var kind: Kind
    public var x: Double
    public var y: Double
    public var files: [String]
    public var text: String
    public var hasText: Bool
    public var hasImage: Bool

    public init(kind: Kind, x: Double, y: Double, files: [String], text: String, hasText: Bool, hasImage: Bool) {
        self.kind = kind
        self.x = x
        self.y = y
        self.files = files
        self.text = text
        self.hasText = hasText
        self.hasImage = hasImage
    }
}

public enum Change: Sendable {
    case resized
    case scaled
    case focused(Bool)
}

public enum Gtk {
    public static func start() -> Bool {
        gtk_init_check() != 0
    }

    public static func iterate(wait: Bool) {
        g_main_context_iteration(nil, wait ? 1 : 0)
    }

    public static func every(milliseconds: UInt32, _ body: @escaping () -> Bool) {
        let box = Unmanaged.passRetained(Callback(body)).toOpaque()
        g_timeout_add_full(G_PRIORITY_DEFAULT, milliseconds, Callback.source, box, Callback.release)
    }

    public static func idle(_ body: @escaping () -> Void) {
        let box = Unmanaged.passRetained(Callback { body(); return false }).toOpaque()
        g_idle_add_full(G_PRIORITY_HIGH_IDLE + 10, Callback.source, box, Callback.release)
    }

    public static func beep() {
        if let display = gdk_display_get_default() { gdk_display_beep(display) }
    }

    public static func setClipboardText(_ text: String) {
        guard let display = gdk_display_get_default(), let clipboard = gdk_display_get_clipboard(display) else { return }
        gdk_clipboard_set_text(clipboard, text)
    }

    public static func readClipboardText(_ done: @escaping (String?) -> Void) {
        guard let display = gdk_display_get_default(), let clipboard = gdk_display_get_clipboard(display) else {
            done(nil)
            return
        }
        let box = Unmanaged.passRetained(TextCallback(done)).toOpaque()
        gdk_clipboard_read_text_async(clipboard, nil, TextCallback.finished, box)
    }

    private static var clipboard: OpaquePointer? { gdk_display_get_default().flatMap { gdk_display_get_clipboard($0) } }

    /// What the clipboard offers besides text, known without reading it.
    public static var clipboardOffers: (text: Bool, files: Bool, image: Bool) {
        guard let clipboard, let formats = gdk_clipboard_get_formats(clipboard) else { return (false, false, false) }
        func has(_ type: GType, _ mimes: [String]) -> Bool {
            gdk_content_formats_contain_gtype(formats, type) != 0 || mimes.contains { gdk_content_formats_contain_mime_type(formats, $0) != 0 }
        }
        return (has(GType(16 << 2), ["text/plain", "text/plain;charset=utf-8"]), has(gdk_file_list_get_type(), ["text/uri-list"]),
                has(gdk_texture_get_type(), ["image/png", "image/jpeg", "image/tiff", "image/webp", "image/bmp"]))
    }

    /// The paths of the files on the clipboard; empty when there are none or they cannot be read.
    public static func readClipboardFiles(_ done: @escaping ([String]) -> Void) {
        guard let clipboard else { return done([]) }
        let box = Unmanaged.passRetained(FilesCallback(done)).toOpaque()
        gdk_clipboard_read_value_async(clipboard, gdk_file_list_get_type(), G_PRIORITY_DEFAULT, nil, FilesCallback.finished, box)
    }

    /// The picture on the clipboard as PNG data.
    public static func readClipboardImage(_ done: @escaping ([UInt8]?) -> Void) {
        guard let clipboard else { return done(nil) }
        let box = Unmanaged.passRetained(ImageCallback(done)).toOpaque()
        gdk_clipboard_read_texture_async(clipboard, nil, ImageCallback.finished, box)
    }

    public static func setClipboardFiles(_ paths: [String]) {
        guard let clipboard else { return }
        var files: UnsafeMutablePointer<GSList>?
        for path in paths { files = g_slist_append(files, UnsafeMutableRawPointer(g_file_new_for_path(path))) }
        let list = gdk_file_list_new_from_list(files)
        var value = GValue()
        g_value_init(&value, gdk_file_list_get_type())
        g_value_take_boxed(&value, UnsafeRawPointer(list))
        gdk_clipboard_set_value(clipboard, &value)
        g_value_unset(&value)
        g_slist_free_full(files, { g_object_unref($0) })
    }

    /// Puts an encoded picture on the clipboard; false when it cannot be read.
    @discardableResult
    public static func setClipboardImage(_ encoded: [UInt8]) -> Bool {
        guard let clipboard, let bytes = g_bytes_new(encoded, gsize(encoded.count)) else { return false }
        defer { g_bytes_unref(bytes) }
        guard let texture = gdk_texture_new_from_bytes(bytes, nil) else { return false }
        gdk_clipboard_set_texture(clipboard, texture)
        g_object_unref(UnsafeMutableRawPointer(texture))
        return true
    }

    private final class FilesCallback {
        let done: ([String]) -> Void
        init(_ done: @escaping ([String]) -> Void) { self.done = done }

        static let finished: GAsyncReadyCallback = { source, result, data in
            let callback = Unmanaged<FilesCallback>.fromOpaque(data!).takeRetainedValue()
            callback.done(NativeWindow.contents(gdk_clipboard_read_value_finish(OpaquePointer(source), result, nil)).files)
        }
    }

    private final class ImageCallback {
        let done: ([UInt8]?) -> Void
        init(_ done: @escaping ([UInt8]?) -> Void) { self.done = done }

        static let finished: GAsyncReadyCallback = { source, result, data in
            let callback = Unmanaged<ImageCallback>.fromOpaque(data!).takeRetainedValue()
            guard let texture = gdk_clipboard_read_texture_finish(OpaquePointer(source), result, nil) else { return callback.done(nil) }
            defer { g_object_unref(UnsafeMutableRawPointer(texture)) }
            guard let bytes = gdk_texture_save_to_png_bytes(texture) else { return callback.done(nil) }
            defer { g_bytes_unref(bytes) }
            var size: gsize = 0
            let start = g_bytes_get_data(bytes, &size)
            callback.done(start.map { [UInt8](UnsafeRawBufferPointer(start: $0, count: Int(size))) })
        }
    }

    final class Callback {
        let body: () -> Bool
        init(_ body: @escaping () -> Bool) { self.body = body }

        static let source: GSourceFunc = { data in
            Unmanaged<Callback>.fromOpaque(data!).takeUnretainedValue().body() ? 1 : 0
        }

        static let release: GDestroyNotify = { data in
            Unmanaged<Callback>.fromOpaque(data!).release()
        }
    }

    final class TextCallback {
        let done: (String?) -> Void
        init(_ done: @escaping (String?) -> Void) { self.done = done }

        static let finished: GAsyncReadyCallback = { source, result, data in
            let callback = Unmanaged<TextCallback>.fromOpaque(data!).takeRetainedValue()
            let text = gdk_clipboard_read_text_finish(OpaquePointer(source), result, nil)
            defer { g_free(text) }
            callback.done(text.map { String(cString: $0) })
        }
    }
}

private let debug = ProcessInfo.processInfo.environment["LOOM_LINUX_DEBUG"] != nil

private func connect(_ instance: UnsafeMutableRawPointer, _ signal: String, _ handler: GCallback, _ data: UnsafeMutableRawPointer) {
    g_signal_connect_data(instance, signal, handler, data, nil, GConnectFlags(rawValue: 0))
}

private func raw<T>(_ pointer: UnsafeMutablePointer<T>) -> UnsafeMutableRawPointer { UnsafeMutableRawPointer(pointer) }
private func raw(_ pointer: OpaquePointer) -> UnsafeMutableRawPointer { UnsafeMutableRawPointer(pointer) }

public final class NativeWindow {
    private static var open: [NativeWindow] = []

    private let window: UnsafeMutablePointer<GtkWidget>
    private let isPopover: Bool
    private weak var parent: NativeWindow?
    private var popovers: [NativeWindow] = []
    private var detached = false
    private let area: UnsafeMutablePointer<GtkWidget>
    private let im: UnsafeMutablePointer<GtkIMContext>
    private let keys: OpaquePointer
    private var frame: Canvas?
    private var tick: UInt32 = 0
    private var imActive = false
    public private(set) var isOpen = true
    public private(set) var width: Int
    public private(set) var height: Int
    public private(set) var scale: Int = 1
    public private(set) var pointer = (x: 0.0, y: 0.0)

    public var onChange: ((Change) -> Void)?
    public var onCloseRequest: (() -> Bool)?
    public var onPointer: ((PointerEvent) -> Void)?
    public var onScroll: ((ScrollEvent) -> Void)?
    public var onKey: ((KeyEvent) -> Bool)?
    public var onCommit: ((String) -> Void)?
    public var onPreedit: ((String, Int) -> Void)?
    public var onTick: ((Double) -> Bool)?
    public var onDrop: ((DropEvent) -> Bool)?
    private var dropTarget: OpaquePointer?

    public init(title: String, width: Int, height: Int) {
        self.width = width
        self.height = height
        window = gtk_window_new()
        isPopover = false
        area = Surface.make()
        im = gtk_im_multicontext_new()
        keys = gtk_event_controller_key_new()
        let gtkWindow = OpaquePointer(window)
        gtk_window_set_title(UnsafeMutablePointer(gtkWindow), title)
        gtk_window_set_default_size(UnsafeMutablePointer(gtkWindow), Int32(width), Int32(height))
        gtk_window_set_child(UnsafeMutablePointer(gtkWindow), area)
        gtk_widget_set_focusable(area, 1)
        let me = Unmanaged.passUnretained(self).toOpaque()
        connect(raw(window), "close-request", unsafeBitCast(Self.closeRequested, to: GCallback.self), me)
        attach()
    }

    /// A borderless surface over `parent`, placed in its coordinates: menus and other popups. It is a popover
    /// without arrow, styling or autohide, so it can lie partly outside the parent and never takes the keyboard.
    public init(popupOver parent: NativeWindow) {
        width = 1
        height = 1
        Self.stylePopovers()
        window = gtk_popover_new()
        isPopover = true
        area = Surface.make()
        im = gtk_im_multicontext_new()
        keys = gtk_event_controller_key_new()
        let popover = UnsafeMutablePointer<GtkPopover>(OpaquePointer(window))
        gtk_popover_set_has_arrow(popover, 0)
        gtk_popover_set_autohide(popover, 0)
        gtk_popover_set_position(popover, GTK_POS_BOTTOM)
        gtk_widget_add_css_class(window, "loom-popup")
        gtk_popover_set_child(popover, area)
        g_object_ref_sink(raw(window))
        gtk_widget_set_parent(window, parent.area)
        self.parent = parent
        parent.popovers.append(self)
        attach()
    }

    private static var styled = false

    private static func stylePopovers() {
        guard !styled, let display = gdk_display_get_default() else { return }
        styled = true
        let css = gtk_css_provider_new()
        gtk_css_provider_load_from_string(css, "popover.loom-popup, popover.loom-popup > contents { background: none; border: none; box-shadow: none; padding: 0; margin: 0; min-width: 0; min-height: 0; }")
        gtk_style_context_add_provider_for_display(display, OpaquePointer(css), UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    }

    private func attach() {
        Self.open.append(self)
        let me = Unmanaged.passUnretained(self).toOpaque()
        gtk_drawing_area_set_draw_func(UnsafeMutablePointer(OpaquePointer(area)), Self.draw, me, nil)
        connect(raw(area), "resize", unsafeBitCast(Self.resized, to: GCallback.self), me)
        connect(raw(window), "destroy", unsafeBitCast(Self.destroyed, to: GCallback.self), me)
        connect(raw(area), "notify::scale-factor", unsafeBitCast(Self.scaled, to: GCallback.self), me)

        let click = gtk_gesture_click_new()!
        gtk_gesture_single_set_button(click, 0)
        connect(raw(click), "pressed", unsafeBitCast(Self.pressed, to: GCallback.self), me)
        connect(raw(click), "released", unsafeBitCast(Self.released, to: GCallback.self), me)
        gtk_widget_add_controller(area, click)

        let motion = gtk_event_controller_motion_new()!
        connect(raw(motion), "motion", unsafeBitCast(Self.moved, to: GCallback.self), me)
        connect(raw(motion), "enter", unsafeBitCast(Self.entered, to: GCallback.self), me)
        connect(raw(motion), "leave", unsafeBitCast(Self.left, to: GCallback.self), me)
        gtk_widget_add_controller(area, motion)

        let scroll = gtk_event_controller_scroll_new(GtkEventControllerScrollFlags(rawValue: GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES.rawValue | GTK_EVENT_CONTROLLER_SCROLL_KINETIC.rawValue))!
        connect(raw(scroll), "scroll", unsafeBitCast(Self.scrolled, to: GCallback.self), me)
        connect(raw(scroll), "scroll-begin", unsafeBitCast(Self.scrollBegan, to: GCallback.self), me)
        connect(raw(scroll), "scroll-end", unsafeBitCast(Self.scrollEnded, to: GCallback.self), me)
        connect(raw(scroll), "decelerate", unsafeBitCast(Self.decelerated, to: GCallback.self), me)
        gtk_widget_add_controller(area, scroll)

        connect(raw(keys), "key-pressed", unsafeBitCast(Self.keyPressed, to: GCallback.self), me)
        connect(raw(keys), "key-released", unsafeBitCast(Self.keyReleased, to: GCallback.self), me)
        gtk_widget_add_controller(area, keys)

        let focus = gtk_event_controller_focus_new()!
        connect(raw(focus), "enter", unsafeBitCast(Self.focusIn, to: GCallback.self), me)
        connect(raw(focus), "leave", unsafeBitCast(Self.focusOut, to: GCallback.self), me)
        gtk_widget_add_controller(area, focus)

        connect(raw(im), "commit", unsafeBitCast(Self.committed, to: GCallback.self), me)
        connect(raw(im), "preedit-changed", unsafeBitCast(Self.preeditChanged, to: GCallback.self), me)
        gtk_im_context_set_client_widget(im, area)
    }

    private static func of(_ data: UnsafeMutableRawPointer?) -> NativeWindow {
        Unmanaged<NativeWindow>.fromOpaque(data!).takeUnretainedValue()
    }

    public func show() {
        if isPopover {
            gtk_popover_popup(UnsafeMutablePointer(OpaquePointer(window)))
        } else {
            gtk_window_present(UnsafeMutablePointer(OpaquePointer(window)))
            gtk_widget_grab_focus(area)
        }
        scale = Int(gtk_widget_get_scale_factor(area))
    }

    public func close() {
        guard isOpen else { return }
        if isPopover {
            ticking = false
            gtk_popover_popdown(UnsafeMutablePointer(OpaquePointer(window)))
            isOpen = false
            frame = nil
            Self.open.removeAll { $0 === self }
            Gtk.idle { self.detach() }
        } else {
            for popover in popovers { popover.close(); popover.detach() }
            gtk_window_destroy(UnsafeMutablePointer(OpaquePointer(window)))
        }
    }

    private func detach() {
        guard isPopover, !detached else { return }
        detached = true
        parent?.popovers.removeAll { $0 === self }
        if gtk_widget_get_parent(window) != nil { gtk_widget_unparent(window) }
        g_object_unref(raw(window))
    }

    /// The size of the monitor the window is on, in logical pixels; nil before the window is shown.
    public var monitorSize: (width: Int, height: Int)? {
        guard isOpen, let display = gdk_display_get_default(), let surface = gtk_native_get_surface(OpaquePointer(window)),
              let monitor = gdk_display_get_monitor_at_surface(display, surface) else { return nil }
        var geometry = GdkRectangle()
        gdk_monitor_get_geometry(monitor, &geometry)
        return (Int(geometry.width), Int(geometry.height))
    }

    /// Accepts files and text dragged onto the window, reporting them to `onDrop`. The dragged value is loaded as
    /// soon as the drag enters, so `files` and `text` fill in on a later `moved` when the source is slow.
    public func acceptDrops() {
        guard dropTarget == nil, isOpen, let target = gtk_drop_target_new(0, GDK_ACTION_COPY) else { return }
        dropTarget = target
        var types: [GType] = [gdk_file_list_get_type(), GType(16 << 2)]
        gtk_drop_target_set_gtypes(target, &types, gsize(types.count))
        gtk_drop_target_set_preload(target, 1)
        let me = Unmanaged.passUnretained(self).toOpaque()
        connect(raw(target), "enter", unsafeBitCast(Self.dragEntered, to: GCallback.self), me)
        connect(raw(target), "motion", unsafeBitCast(Self.dragMoved, to: GCallback.self), me)
        connect(raw(target), "leave", unsafeBitCast(Self.dragLeft, to: GCallback.self), me)
        connect(raw(target), "drop", unsafeBitCast(Self.dropped, to: GCallback.self), me)
        gtk_widget_add_controller(area, target)
    }

    fileprivate static func contents(_ value: UnsafePointer<GValue>?) -> (files: [String], text: String) {
        guard let value else { return ([], "") }
        let pointer = UnsafeMutablePointer(mutating: value)
        if g_type_check_value_holds(pointer, gdk_file_list_get_type()) != 0, let list = g_value_get_boxed(value) {
            var files: [String] = []
            var node = gdk_file_list_get_files(OpaquePointer(list))
            let head = node
            while let current = node {
                if let path = g_file_get_path(OpaquePointer(current.pointee.data)) {
                    files.append(String(cString: path))
                    g_free(path)
                }
                node = current.pointee.next
            }
            g_slist_free(head)
            return (files, "")
        }
        if g_type_check_value_holds(pointer, GType(16 << 2)) != 0, let text = g_value_get_string(value) {
            return ([], String(cString: text))
        }
        return ([], "")
    }

    private func dropEvent(_ kind: DropEvent.Kind, _ x: Double, _ y: Double, _ value: UnsafePointer<GValue>?) -> Bool {
        guard let target = dropTarget else { return false }
        var hasText = false, hasImage = false
        if let drop = gtk_drop_target_get_current_drop(target), let formats = gdk_drop_get_formats(drop) {
            hasText = gdk_content_formats_contain_gtype(formats, GType(16 << 2)) != 0 || gdk_content_formats_contain_mime_type(formats, "text/plain") != 0
            hasImage = ["image/png", "image/jpeg", "image/gif", "image/webp"].contains { (mime: String) -> Bool in gdk_content_formats_contain_mime_type(formats, mime) != 0 }
        }
        let loaded = Self.contents(value ?? gtk_drop_target_get_value(target))
        if !loaded.files.isEmpty { hasImage = hasImage || loaded.files.contains { ["png", "jpg", "jpeg", "gif", "webp", "heic"].contains(($0 as NSString).pathExtension.lowercased()) } }
        if !loaded.text.isEmpty { hasText = true }
        return onDrop?(DropEvent(kind: kind, x: x, y: y, files: loaded.files, text: loaded.text, hasText: hasText, hasImage: hasImage)) ?? false
    }

    private static let dragEntered: @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) -> UInt32 = { _, x, y, data in
        of(data).dropEvent(.entered, x, y, nil) ? GDK_ACTION_COPY.rawValue : 0
    }

    private static let dragMoved: @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) -> UInt32 = { _, x, y, data in
        of(data).dropEvent(.moved, x, y, nil) ? GDK_ACTION_COPY.rawValue : 0
    }

    private static let dragLeft: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, data in
        let window = of(data)
        _ = window.onDrop?(DropEvent(kind: .left, x: window.pointer.x, y: window.pointer.y, files: [], text: "", hasText: false, hasImage: false))
    }

    private static let dropped: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<GValue>?, Double, Double, UnsafeMutableRawPointer?) -> Int32 = { _, value, x, y, data in
        of(data).dropEvent(.dropped, x, y, value) ? 1 : 0
    }

    public var isMapped: Bool { isOpen && gtk_widget_get_mapped(window) != 0 }

    /// Where a mapped popup's surface lies in its parent's coordinates, as GTK placed it.
    public var placement: (x: Double, y: Double, width: Int, height: Int)? {
        guard isPopover, isMapped, let parent = gtk_widget_get_parent(window),
              let popup = gtk_native_get_surface(OpaquePointer(window)),
              let outer = gtk_widget_get_native(parent) else { return nil }
        var inParent = graphene_point_t(x: 0, y: 0), inPopup = graphene_point_t(x: 0, y: 0)
        var zero = graphene_point_t(x: 0, y: 0)
        guard gtk_widget_compute_point(parent, UnsafeMutablePointer<GtkWidget>(outer), &zero, &inParent) != 0,
              gtk_widget_compute_point(area, window, &zero, &inPopup) != 0 else { return nil }
        var parentX = 0.0, parentY = 0.0, popupX = 0.0, popupY = 0.0
        gtk_native_get_surface_transform(outer, &parentX, &parentY)
        gtk_native_get_surface_transform(OpaquePointer(window), &popupX, &popupY)
        let x = Double(gdk_popup_get_position_x(popup)) + popupX + Double(inPopup.x) - parentX - Double(inParent.x)
        let y = Double(gdk_popup_get_position_y(popup)) + popupY + Double(inPopup.y) - parentY - Double(inParent.y)
        return (x, y, Int(gtk_widget_get_width(area)), Int(gtk_widget_get_height(area)))
    }

    /// Places a popup: `x`, `y` are its top-left corner in the parent's coordinates.
    public func place(x: Double, y: Double, width: Int, height: Int) {
        guard isPopover, isOpen else { return }
        self.width = width
        self.height = height
        gtk_widget_set_size_request(area, Int32(width), Int32(height))
        let popover = UnsafeMutablePointer<GtkPopover>(OpaquePointer(window))
        var point = GdkRectangle(x: Int32(x.rounded()), y: Int32(y.rounded()), width: 1, height: 1)
        gtk_popover_set_pointing_to(popover, &point)
        gtk_popover_set_offset(popover, Int32((Double(width) / 2 - 0.5).rounded()), 0)
        if gtk_widget_get_visible(window) != 0 { gtk_popover_present(popover) }
    }

    public func setTitle(_ title: String) {
        guard !isPopover else { return }
        gtk_window_set_title(UnsafeMutablePointer(OpaquePointer(window)), title)
    }

    public func setSize(width: Int, height: Int) {
        guard !isPopover else { return }
        gtk_window_set_default_size(UnsafeMutablePointer(OpaquePointer(window)), Int32(width), Int32(height))
    }

    public func setMinimumSize(width: Int, height: Int) {
        gtk_widget_set_size_request(area, Int32(width), Int32(height))
    }

    public func setCursor(_ name: String) {
        gtk_widget_set_cursor_from_name(area, name)
    }

    public func setTooltip(_ text: String?) {
        gtk_widget_set_tooltip_text(area, text)
    }

    public func present(_ canvas: Canvas) {
        frame = canvas
        Surface.scenes[UnsafeMutableRawPointer(area)] = nil
        gtk_widget_queue_draw(area)
    }

    /// Shows `scene` from the next frame on: GTK draws it with its GPU renderer.
    public func present(_ scene: Node) {
        frame = nil
        Surface.scenes[UnsafeMutableRawPointer(area)] = scene
        gtk_widget_queue_draw(area)
    }

    /// `area` of `node` drawn into a texture by the renderer that draws this window, so it stays on its GPU.
    public func texture(of node: Node, in area: Rect, scale: Double) -> Texture? {
        let renderer = gtk_widget_get_realized(window) != 0 ? gtk_native_get_renderer(OpaquePointer(window)) : nil
        return node.texture(of: area, scale: scale, renderer: renderer)
    }

    /// The kind of renderer GTK draws this window with, such as GskGLRenderer, once it is shown.
    public var renderer: String? {
        guard let renderer = gtk_native_get_renderer(OpaquePointer(window)) else { return nil }
        return String(cString: g_type_name_from_instance(UnsafeMutablePointer<GTypeInstance>(renderer)))
    }

    public var ticking: Bool {
        get { tick != 0 }
        set {
            guard newValue != ticking, isOpen else { return }
            if newValue {
                tick = gtk_widget_add_tick_callback(area, Self.ticked, Unmanaged.passUnretained(self).toOpaque(), nil)
            } else {
                gtk_widget_remove_tick_callback(area, tick)
                tick = 0
            }
        }
    }

    public var textInput: Bool {
        get { imActive }
        set {
            guard newValue != imActive else { return }
            imActive = newValue
            gtk_event_controller_key_set_im_context(keys, newValue ? im : nil)
            if newValue {
                gtk_im_context_focus_in(im)
            } else {
                gtk_im_context_reset(im)
                gtk_im_context_focus_out(im)
            }
        }
    }

    public func resetComposition() {
        gtk_im_context_reset(im)
    }

    public func setCaret(x: Double, y: Double, width: Double, height: Double) {
        var rect = GdkRectangle(x: Int32(x.rounded(.down)), y: Int32(y.rounded(.down)), width: Int32(max(1, width.rounded(.up))), height: Int32(max(1, height.rounded(.up))))
        gtk_im_context_set_cursor_location(im, &rect)
    }

    private func state(_ controller: UnsafeMutableRawPointer?) -> Modifiers {
        Modifiers(gdk: gtk_event_controller_get_current_event_state(OpaquePointer(controller)).rawValue)
    }

    private static let draw: GtkDrawingAreaDrawFunc = { _, cr, _, _, data in
        let window = of(data)
        guard let frame = window.frame, let cr else { return }
        cairo_surface_flush(frame.surface)
        cairo_save(cr)
        let scale = Double(max(1, window.scale))
        cairo_scale(cr, 1 / scale, 1 / scale)
        cairo_set_source_surface(cr, frame.surface, 0, 0)
        cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE)
        cairo_paint(cr)
        cairo_restore(cr)
    }

    private static let resized: @convention(c) (UnsafeMutableRawPointer?, Int32, Int32, UnsafeMutableRawPointer?) -> Void = { _, width, height, data in
        let window = of(data)
        window.scale = Int(gtk_widget_get_scale_factor(window.area))
        window.width = Int(width)
        window.height = Int(height)
        window.onChange?(.resized)
    }

    private static let scaled: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, _, data in
        let window = of(data)
        window.scale = Int(gtk_widget_get_scale_factor(window.area))
        window.onChange?(.scaled)
    }

    private static let closeRequested: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Int32 = { _, data in
        of(data).onCloseRequest?() == false ? 1 : 0
    }

    private static let destroyed: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, data in
        let window = of(data)
        window.isOpen = false
        window.tick = 0
        window.frame = nil
        Surface.scenes[UnsafeMutableRawPointer(window.area)] = nil
        open.removeAll { $0 === window }
    }

    private func pointerEvent(_ controller: UnsafeMutableRawPointer?, _ kind: PointerEvent.Kind, _ x: Double, _ y: Double, clicks: Int = 0) {
        pointer = (x, y)
        var button = 0
        if kind == .pressed || kind == .released {
            button = Int(gtk_gesture_single_get_current_button(OpaquePointer(controller)))
        }
        onPointer?(PointerEvent(kind: kind, x: x, y: y, button: button, clicks: clicks, modifiers: state(controller)))
    }

    private static let pressed: @convention(c) (UnsafeMutableRawPointer?, Int32, Double, Double, UnsafeMutableRawPointer?) -> Void = { gesture, count, x, y, data in
        let window = of(data)
        gtk_widget_grab_focus(window.area)
        window.pointerEvent(gesture, .pressed, x, y, clicks: Int(count))
    }

    private static let released: @convention(c) (UnsafeMutableRawPointer?, Int32, Double, Double, UnsafeMutableRawPointer?) -> Void = { gesture, count, x, y, data in
        of(data).pointerEvent(gesture, .released, x, y, clicks: Int(count))
    }

    private static let moved: @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) -> Void = { controller, x, y, data in
        of(data).pointerEvent(controller, .moved, x, y)
    }

    private static let entered: @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) -> Void = { controller, x, y, data in
        of(data).pointerEvent(controller, .entered, x, y)
    }

    private static let left: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { controller, data in
        let window = of(data)
        window.pointerEvent(controller, .left, window.pointer.x, window.pointer.y)
    }

    private func scrollEvent(_ controller: UnsafeMutableRawPointer?, _ kind: ScrollEvent.Kind, _ dx: Double, _ dy: Double) {
        let precise = gtk_event_controller_scroll_get_unit(OpaquePointer(controller)) == GDK_SCROLL_UNIT_SURFACE
        if debug { FileHandle.standardError.write(Data("scroll \(kind) \(dx) \(dy) precise=\(precise)\n".utf8)) }
        onScroll?(ScrollEvent(kind: kind, dx: dx, dy: dy, precise: precise, modifiers: state(controller)))
    }

    private static let scrolled: @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) -> Int32 = { controller, dx, dy, data in
        of(data).scrollEvent(controller, .scrolled, dx, dy)
        return 1
    }

    private static let scrollBegan: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { controller, data in
        of(data).scrollEvent(controller, .began, 0, 0)
    }

    private static let scrollEnded: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { controller, data in
        of(data).scrollEvent(controller, .ended, 0, 0)
    }

    private static let decelerated: @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) -> Void = { controller, vx, vy, data in
        of(data).scrollEvent(controller, .decelerate, vx, vy)
    }

    private func keyEvent(_ down: Bool, _ keyval: UInt32, _ keycode: UInt32, _ state: UInt32) -> Bool {
        if debug { FileHandle.standardError.write(Data("key \(down) \(String(keyval, radix: 16)) \(keycode) \(state) im=\(imActive)\n".utf8)) }
        func text(_ value: UInt32) -> String {
            let scalar = gdk_keyval_to_unicode(value)
            guard scalar != 0, let character = Unicode.Scalar(scalar) else { return "" }
            return String(Character(character))
        }
        let event = KeyEvent(down: down, keyval: keyval, keycode: keycode, text: text(keyval), plain: text(gdk_keyval_to_lower(keyval)), modifiers: Modifiers(gdk: state))
        return onKey?(event) ?? false
    }

    private static let keyPressed: @convention(c) (UnsafeMutableRawPointer?, UInt32, UInt32, UInt32, UnsafeMutableRawPointer?) -> Int32 = { _, keyval, keycode, state, data in
        of(data).keyEvent(true, keyval, keycode, state) ? 1 : 0
    }

    private static let keyReleased: @convention(c) (UnsafeMutableRawPointer?, UInt32, UInt32, UInt32, UnsafeMutableRawPointer?) -> Void = { _, keyval, keycode, state, data in
        _ = of(data).keyEvent(false, keyval, keycode, state)
    }

    private static let focusIn: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, data in
        let window = of(data)
        if window.imActive { gtk_im_context_focus_in(window.im) }
        window.onChange?(.focused(true))
    }

    private static let focusOut: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, data in
        let window = of(data)
        if window.imActive { gtk_im_context_focus_out(window.im) }
        window.onChange?(.focused(false))
    }

    private static let committed: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void = { _, text, data in
        guard let text else { return }
        if debug { FileHandle.standardError.write(Data("commit \(String(cString: text))\n".utf8)) }
        of(data).onCommit?(String(cString: text))
    }

    private static let preeditChanged: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, data in
        let window = of(data)
        var text: UnsafeMutablePointer<CChar>?
        var cursor: Int32 = 0
        gtk_im_context_get_preedit_string(window.im, &text, nil, &cursor)
        defer { g_free(text) }
        let string = text.map { String(cString: $0) } ?? ""
        let units = string.unicodeScalars.prefix(Int(cursor)).reduce(0) { $0 + ($1.value > 0xFFFF ? 2 : 1) }
        window.onPreedit?(string, units)
    }

    private static let ticked: GtkTickCallback = { _, clock, data in
        let window = of(data)
        let seconds = Double(gdk_frame_clock_get_frame_time(clock)) / 1_000_000
        guard window.onTick?(seconds) == true else {
            window.tick = 0
            return 0
        }
        return 1
    }
}
