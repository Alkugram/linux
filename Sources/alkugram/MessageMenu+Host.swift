import AlkuCore
import AlkuLoom
import CGtk
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// The message menu's further items (MessageMenuExtras), the forward picker's options, and Share and the author in the
/// media viewer.
/// For shots and checks (demo mode): `--click-ids <id>[,…]` clicks elements by their id in whatever view shows them, one
/// after another, from `--click-ids-at` (2.5 s) on; `--save-folder <path>` answers the folder dialog;
/// `--copy-picture <file>` puts a file on the clipboard and prints the formats offered.
func installMessageMenu(_ app: AppContext, viewer: MediaViewer, chatMenu: ChatMenuController, share: LoomView) {
    let extras = MessageMenuExtras(account: app.account, history: app.history, avatars: app.avatars, strings: app.strings)
    extras.onToast = { app.modals.toast($0) }
    extras.onOpenPeer = { app.openProfile($0) }
    extras.onOpenSets = { openStickerSets($0.map { .id($0) }) }
    extras.onCopyImage = { path in
        let done = PictureClipboard.copy(path)
        print("alkugram: \(done ? "picture on the clipboard" : "the picture could not be read")")
        return done
    }
    extras.onPickFolder = { done in FolderChooser.pick(title: app.strings("Chat.Context.SaveAllPhotos", fallback: "Save All Photos…"), done) }
    extras.onReaders = { app.menu.native?.update("readers", ["title": .string($0)]) }
    app.actions.extras = extras
    adminHost?.connect(extras)
    app.demo?.installMenu()
    app.demo?.server.installAutosave()

    app.actions.share.onOptions = {
        let picker = app.actions.share
        let place = share.element(id: "optionsButton").map { share.convert(share.rect(of: $0), to: app.shell) } ?? .zero
        app.showMenu(picker.optionItems(), at: CGPoint(x: place.minX, y: place.minY - CGFloat(picker.hasCaptions ? 130 : 70))) { picker.setOption($0); LoomTransaction.flush() }
    }
    viewer.onShare = { chat, id in app.actions.forward([id], from: chat) }
    chatMenu.onSelect = { _ in app.actions.startSelection() }

    if let picture = app.option("--copy-picture") {
        app.after(1) {
            let done = PictureClipboard.copy(picture), formats = gdk_clipboard_get_formats(gdk_display_get_clipboard(gdk_display_get_default()))
            print("alkugram: --copy-picture: \(done) \(formats.flatMap { gdk_content_formats_to_string($0) }.map { String(cString: $0) } ?? "")")
        }
    }
    if let clicks = app.option("--click-ids") {
        guard app.demo != nil else { print("alkugram: --click-ids is for demo mode only"); return }
        let start = app.option("--click-ids-at").flatMap(Double.init) ?? 2.5
        app.after(start) {
            for id in clicks.split(separator: ",").map(String.init) {
                // The element may come a moment later (a window opening, a list loading).
                var tries = 0
                while !clickElement(id, app), tries < 40 { tries += 1; try? await Task.sleep(nanoseconds: 100_000_000) }
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
        }
    }
}

/// Clicks the middle of an element with the pointer, looking through the window's views from the top.
/// `menu:<id>` picks a row of the open menu, which is a window of its own; `iv:<id>` clicks in the Instant View window.
@discardableResult
func clickElement(_ id: String, _ app: AppContext) -> Bool {
    if id.hasPrefix("iv:") { return instantViewHost?.click(String(id.dropFirst(3))) ?? false }
    if id.hasPrefix("pip:") { return videoPip?.click(String(id.dropFirst(4))) ?? false }
    if id.hasPrefix("menu:") {
        guard app.menu.isOpen else { return false }
        print("alkugram: click: menu \(app.menu.items.map(\.id).joined(separator: " "))")
        app.menu.pick(String(id.dropFirst(5)))
        return true
    }
    func views(_ view: LoomCoreView) -> [LoomView] { ((view as? LoomView).map { [$0] } ?? []) + view.subviews.flatMap(views) }
    for view in views(app.shell).reversed() where !view.isHidden {
        guard let element = view.element(id: id) else { continue }
        let frame = view.absoluteFrame(element)
        guard frame.width > 0, frame.height > 0 else { continue }
        print("alkugram: click \(id) at \(Int(frame.midX)),\(Int(frame.midY))")
        // Through the window, as GTK's events come: what covers the element gets the click.
        let place = view.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
        for type in [LoomInputEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            app.window.sendEvent(LoomInputEvent(type: type, locationInWindow: place, timestamp: ProcessInfo.processInfo.systemUptime, window: app.window))
            LoomTransaction.flush()
        }
        return true
    }
    return false
}

/// A picture on the clipboard, offered in every format GTK can write (PNG among them).
enum PictureClipboard {
    static func copy(_ path: String) -> Bool {
        guard let display = gdk_display_get_default(), let clipboard = gdk_display_get_clipboard(display),
              let texture = gdk_texture_new_from_filename(path, nil) else { return false }
        gdk_clipboard_set_texture(clipboard, texture)
        g_object_unref(UnsafeMutableRawPointer(texture))
        return true
    }
}

/// GTK's dialog for choosing a folder.
enum FolderChooser {
    private final class Callback {
        let done: (String?) -> Void
        init(_ done: @escaping (String?) -> Void) { self.done = done }
        static let finished: GAsyncReadyCallback = { source, result, data in
            let callback = Unmanaged<Callback>.fromOpaque(data!).takeRetainedValue()
            guard let file = gtk_file_dialog_select_folder_finish(OpaquePointer(source), result, nil) else { callback.done(nil); return }
            defer { g_object_unref(UnsafeMutableRawPointer(file)) }
            guard let path = g_file_get_path(file) else { callback.done(nil); return }
            defer { g_free(path) }
            callback.done(String(cString: path))
        }
    }

    /// nil when cancelled.
    static func pick(title: String, _ done: @escaping (String?) -> Void) {
        if let folder = option("--save-folder") { done(folder); return }
        guard let dialog = gtk_file_dialog_new() else { done(nil); return }
        gtk_file_dialog_set_title(dialog, title)
        gtk_file_dialog_set_modal(dialog, 1)
        if let place = g_file_new_for_path(MediaViewer.downloadsFolder) {
            gtk_file_dialog_set_initial_folder(dialog, place)
            g_object_unref(UnsafeMutableRawPointer(place))
        }
        gtk_file_dialog_select_folder(dialog, nil, nil, Callback.finished, Unmanaged.passRetained(Callback(done)).toOpaque())
        g_object_unref(UnsafeMutableRawPointer(dialog))
    }
}
