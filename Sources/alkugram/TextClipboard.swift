import AlkuCore
import CGtk
import Foundation
import LoomLinuxGtk

/// Copies with their formatting, and the primary selection (what is selected in any program and the middle button
/// pastes). The clipboards carry plain text: a paste of the same text inside the app gets its formatting back.
enum TextClipboard {
    nonisolated(unsafe) static var copied = FormattedText()
    nonisolated(unsafe) static var primary = FormattedText()
    /// A press of the middle button at a point of the window; true: something was pasted.
    nonisolated(unsafe) static var onMiddleClick: ((CGPoint) -> Bool)?

    static func copy(_ text: FormattedText) {
        copied = text.formatted
        copy(text.text)
    }

    static func copy(_ text: String) {
        Gtk.setClipboardText(text)
        if let content { g_object_unref(content) }
        content = provider.map { g_object_ref($0) }
        written = text
    }

    nonisolated(unsafe) private static var written = ""
    nonisolated(unsafe) private static var content: gpointer?
    private static var provider: gpointer? {
        gdk_display_get_default().flatMap { gdk_display_get_clipboard($0) }.flatMap { gdk_clipboard_get_content($0) }.map { UnsafeMutableRawPointer($0) }
    }

    /// The text this app put on the clipboard while it is still there. Loom's fields paste what they read when the
    /// window got the keyboard and do not hear of texts the app itself copies, so the composer pastes these on its own.
    static var own: FormattedText? {
        guard let content, provider == content else { return nil }
        return copied.text == written ? copied : FormattedText(written)
    }

    private static var clipboard: OpaquePointer? { gdk_display_get_default().flatMap { gdk_display_get_primary_clipboard($0) } }

    static func setPrimary(_ text: FormattedText) {
        guard !text.isEmpty, let clipboard else { return }
        primary = text.formatted
        gdk_clipboard_set_text(clipboard, text.text)
    }

    private final class Reader {
        let done: (String?) -> Void
        init(_ done: @escaping (String?) -> Void) { self.done = done }
        static let finished: GAsyncReadyCallback = { source, result, data in
            let reader = Unmanaged<Reader>.fromOpaque(data!).takeRetainedValue()
            guard let text = gdk_clipboard_read_text_finish(OpaquePointer(source), result, nil) else { reader.done(nil); return }
            reader.done(String(cString: text))
            g_free(text)
        }
    }

    /// The text copied last, in this app or another.
    static func read(_ done: @escaping (String?) -> Void) {
        guard let clipboard = gdk_display_get_default().flatMap({ gdk_display_get_clipboard($0) }) else { done(nil); return }
        gdk_clipboard_read_text_async(clipboard, nil, Reader.finished, Unmanaged.passRetained(Reader(done)).toOpaque())
    }

    static func readPrimary(_ done: @escaping (String?) -> Void) {
        guard let clipboard else { done(nil); return }
        gdk_clipboard_read_text_async(clipboard, nil, Reader.finished, Unmanaged.passRetained(Reader(done)).toOpaque())
    }

    private static let pressed: @convention(c) (UnsafeMutableRawPointer?, Int32, Double, Double, UnsafeMutableRawPointer?) -> Void = { _, _, _, _, _ in
        // Loom's window passes on the left and the right button only; where the pointer is it knows.
        _ = middleClicked?()
    }
    nonisolated(unsafe) private static var middleClicked: (() -> Bool)?

    /// Listens for the middle button on the main window.
    static func watchMiddleButton(_ body: @escaping () -> Bool) {
        middleClicked = body
        guard let list = gtk_window_get_toplevels() else { return }
        for index in 0..<g_list_model_get_n_items(list) {
            guard let item = g_list_model_get_item(list, index) else { continue }
            defer { g_object_unref(item) }
            guard gtk_window_get_transient_for(item.assumingMemoryBound(to: GtkWindow.self)) == nil, let click = gtk_gesture_click_new() else { continue }
            gtk_gesture_single_set_button(click, 2)
            gtk_event_controller_set_propagation_phase(click, GTK_PHASE_CAPTURE)
            g_signal_connect_data(UnsafeMutableRawPointer(click), "pressed", unsafeBitCast(pressed, to: GCallback.self), nil, nil, GConnectFlags(rawValue: 0))
            gtk_widget_add_controller(item.assumingMemoryBound(to: GtkWidget.self), click)
            return
        }
    }
}
