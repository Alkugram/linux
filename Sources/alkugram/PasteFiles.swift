import CGtk

/// The clipboard for checks. A paste is read by Loom (LoomTextEditing.onPaste, PreviewHost.takePaste).
enum PasteFiles {
    /// Puts a picture on the clipboard (for checks).
    static func copyPicture(_ path: String) {
        guard let display = gdk_display_get_default(), let clipboard = gdk_display_get_clipboard(display), let texture = gdk_texture_new_from_filename(path, nil) else { return }
        gdk_clipboard_set_texture(clipboard, texture)
        g_object_unref(UnsafeMutableRawPointer(texture))
    }
}
