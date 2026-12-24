import CGtk
import Foundation

/// GTK's file dialog (GtkFileDialog, GTK 4.10+) for the attach menu: picks files to send. `media` limits it to
/// pictures and videos, as the Mac's Photo or Video item limits its open panel to FeatureFilePanelsHooks.mediaExts.
enum FileChooser {
    final class Callback {
        let done: ([String]) -> Void
        init(_ done: @escaping ([String]) -> Void) { self.done = done }

        static let finished: GAsyncReadyCallback = { source, result, data in
            let callback = Unmanaged<Callback>.fromOpaque(data!).takeRetainedValue()
            var paths: [String] = []
            if let list = gtk_file_dialog_open_multiple_finish(OpaquePointer(source), result, nil) {
                let count = g_list_model_get_n_items(list)
                for index in 0..<count {
                    guard let item = g_list_model_get_item(list, index) else { continue }
                    if let path = g_file_get_path(OpaquePointer(item)) {
                        paths.append(String(cString: path))
                        g_free(path)
                    }
                    g_object_unref(item)
                }
                g_object_unref(UnsafeMutableRawPointer(list))
            }
            callback.done(paths)
        }
    }

    final class SaveCallback {
        let done: (String?) -> Void
        init(_ done: @escaping (String?) -> Void) { self.done = done }

        static let finished: GAsyncReadyCallback = { source, result, data in
            let callback = Unmanaged<SaveCallback>.fromOpaque(data!).takeRetainedValue()
            guard let file = gtk_file_dialog_save_finish(OpaquePointer(source), result, nil) else { callback.done(nil); return }
            defer { g_object_unref(UnsafeMutableRawPointer(file)) }
            guard let path = g_file_get_path(file) else { callback.done(nil); return }
            defer { g_free(path) }
            callback.done(String(cString: path))
        }
    }

    /// Asks where to save a file, starting with `name` in `folder`; nil when cancelled. GTK asks before replacing.
    static func save(title: String, name: String, folder: String, _ done: @escaping (String?) -> Void) {
        guard let dialog = gtk_file_dialog_new() else { done(nil); return }
        gtk_file_dialog_set_title(dialog, title)
        gtk_file_dialog_set_modal(dialog, 1)
        gtk_file_dialog_set_initial_name(dialog, name)
        if FileManager.default.fileExists(atPath: folder), let place = g_file_new_for_path(folder) {
            gtk_file_dialog_set_initial_folder(dialog, place)
            g_object_unref(UnsafeMutableRawPointer(place))
        }
        gtk_file_dialog_save(dialog, nil, nil, SaveCallback.finished, Unmanaged.passRetained(SaveCallback(done)).toOpaque())
        g_object_unref(UnsafeMutableRawPointer(dialog))
    }

    static let mediaExtensions = ["jpg", "jpeg", "png", "gif", "webp", "heic", "bmp", "tiff", "mp4", "mov", "m4v", "webm", "mkv", "avi"]

    static func open(title: String, media: Bool, _ done: @escaping ([String]) -> Void) {
        guard let dialog = gtk_file_dialog_new() else { done([]); return }
        gtk_file_dialog_set_title(dialog, title)
        gtk_file_dialog_set_modal(dialog, 1)
        if media, let filter = gtk_file_filter_new() {
            for ext in mediaExtensions { gtk_file_filter_add_suffix(filter, ext) }
            gtk_file_dialog_set_default_filter(dialog, filter)
            g_object_unref(UnsafeMutableRawPointer(filter))
        }
        let box = Unmanaged.passRetained(Callback(done)).toOpaque()
        gtk_file_dialog_open_multiple(dialog, nil, nil, Callback.finished, box)
        g_object_unref(UnsafeMutableRawPointer(dialog))
    }

    /// Asks for a folder; nil when cancelled.
    static func folder(title: String, _ done: @escaping (String?) -> Void) {
        if let folder = option("--save-folder") { done(folder); return } // shots
        guard let dialog = gtk_file_dialog_new() else { done(nil); return }
        gtk_file_dialog_set_title(dialog, title)
        gtk_file_dialog_set_modal(dialog, 1)
        let finished: GAsyncReadyCallback = { source, result, data in
            let callback = Unmanaged<Callback>.fromOpaque(data!).takeRetainedValue()
            var path: String?
            if let file = gtk_file_dialog_select_folder_finish(OpaquePointer(source), result, nil) {
                if let raw = g_file_get_path(file) { path = String(cString: raw); g_free(raw) }
                g_object_unref(UnsafeMutableRawPointer(file))
            }
            callback.done(path.map { [$0] } ?? [])
        }
        gtk_file_dialog_select_folder(dialog, nil, nil, finished, Unmanaged.passRetained(Callback { done($0.first) }).toOpaque())
        g_object_unref(UnsafeMutableRawPointer(dialog))
    }

    /// Asks where to save a file; nil when cancelled.
    static func save(title: String, name: String, _ done: @escaping (String?) -> Void) {
        guard let dialog = gtk_file_dialog_new() else { done(nil); return }
        gtk_file_dialog_set_title(dialog, title)
        gtk_file_dialog_set_modal(dialog, 1)
        gtk_file_dialog_set_initial_name(dialog, name)
        let finished: GAsyncReadyCallback = { source, result, data in
            let callback = Unmanaged<Callback>.fromOpaque(data!).takeRetainedValue()
            var path: String?
            if let file = gtk_file_dialog_save_finish(OpaquePointer(source), result, nil) {
                if let raw = g_file_get_path(file) { path = String(cString: raw); g_free(raw) }
                g_object_unref(UnsafeMutableRawPointer(file))
            }
            callback.done(path.map { [$0] } ?? [])
        }
        let box = Unmanaged.passRetained(Callback { done($0.first) }).toOpaque()
        gtk_file_dialog_save(dialog, nil, nil, finished, box)
        g_object_unref(UnsafeMutableRawPointer(dialog))
    }
}
