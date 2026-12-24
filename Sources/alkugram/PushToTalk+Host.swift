import AlkuCalls
import AlkuDesktop
import AlkuLoom
import CGtk
import Foundation
import LoomUICore

/// The key that opens the microphone in video chats (the Mac's PushToTalk): in every window of the app through GTK, and
/// outside them through the desktop's GlobalShortcuts portal. Space works in the video chat's window at any time.
final class PushToTalk {
    enum Mode: String { case none, always, pushToTalk }

    struct Key: Codable, Equatable {
        /// The key on the keyboard, whatever the layout.
        var code: UInt32
        var modifiers: UInt32
        /// "Ctrl+Shift+M"
        var title: String
        /// "CTRL+SHIFT+m", for the portal.
        var trigger: String
        /// Alone it writes a letter: it counts only where nothing is written.
        var types: Bool
    }

    private let controller: GroupCallController, settings: LocalSettings, strings: Strings
    /// The video chat's window title, and whether something is being written there.
    private let callTitle: String
    var isWriting: () -> Bool = { false }
    var onChange: (() -> Void)?
    private var recorded: (() -> Void)?
    /// The key held in a window.
    private var held: UInt32?
    private var lastToggle = 0.0
    private let global = GlobalShortcut(id: "push-to-talk", app: "org.alkugram.AlkuGram")
    private var inCall = false

    init(controller: GroupCallController, settings: LocalSettings, strings: Strings, callTitle: String) {
        self.controller = controller
        self.settings = settings
        self.strings = strings
        self.callTitle = callTitle
        global.onPress = { [weak self] down in self?.press(down); LoomTransaction.flush() }
        global.onState = { [weak self] state in print("alkugram: push to talk outside the windows: \(state)"); self?.onChange?(); LoomTransaction.flush() }
    }

    var mode: Mode {
        get { settings.string("calls.pushToTalk.mode").flatMap(Mode.init) ?? .none }
        set { settings.set("calls.pushToTalk.mode", newValue.rawValue); controller.holdToTalk(false); listen(); onChange?() }
    }

    private(set) var key: Key? {
        get { settings.string("calls.pushToTalk.key").flatMap { try? JSONDecoder().decode(Key.self, from: Data($0.utf8)) } }
        set { settings.set("calls.pushToTalk.key", newValue.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }); listen(); onChange?() }
    }

    /// What the settings say about the key outside the app's windows.
    var globalText: String? {
        guard mode != .none, key != nil else { return nil }
        switch global.state {
        case .off, .asking: return nil
        case .missing: return strings("AlkuGram.PushToTalk.Missing", fallback: "This desktop has no shortcuts for apps in the background: the key works in AlkuGram's windows only.")
        case .refused: return strings("AlkuGram.PushToTalk.Refused", fallback: "The desktop did not allow the key outside AlkuGram's windows.")
        case let .on(title): return strings.filled("AlkuGram.PushToTalk.Global", [title.isEmpty ? key?.title ?? "" : title], fallback: "In other apps: %@. It can be changed in the desktop's settings.")
        }
    }

    // MARK: The call

    /// The call began or ended: the desktop is asked for the key only while there is one.
    func update() {
        let now = controller.state.map { $0.end == nil && $0.phase == .connected && !$0.info.isStream } ?? false
        if now { watchWindows() }
        guard now != inCall else { return }
        inCall = now
        if !now { held = nil }
        listen()
    }

    private func listen() {
        guard inCall, mode != .none, let key else { global.stop(); return }
        global.start(description: strings("VoiceChat.Settings.PushToTalk.Enabled", fallback: "Push to Talk"), trigger: key.trigger)
    }

    private func press(_ down: Bool) {
        guard inCall else { return }
        switch mode {
        case .none: break
        case .pushToTalk: controller.holdToTalk(down)
        case .always:
            // The desktop and a window may both tell of one press.
            guard down, ProcessInfo.processInfo.systemUptime - lastToggle > 0.15 else { return }
            lastToggle = ProcessInfo.processInfo.systemUptime
            // Without the right to speak a key raises no hand.
            if controller.state?.canUnmute == true { controller.toggleMute() }
        }
    }

    // MARK: Recording

    func record(_ done: @escaping () -> Void) { recorded = done; watchWindows() }
    func stopRecording() { recorded = nil }

    // MARK: Keys in the windows

    private static let space: UInt32 = 32
    private static let modifiers = GDK_SHIFT_MASK.rawValue | GDK_CONTROL_MASK.rawValue | GDK_ALT_MASK.rawValue | GDK_SUPER_MASK.rawValue

    private static func isModifier(_ value: UInt32) -> Bool { (0xFFE1...0xFFEE).contains(value) || value == 0xFE03 }

    static func key(_ value: UInt32, _ code: UInt32, _ state: UInt32) -> Key {
        let mods = state & modifiers, lower = gdk_keyval_to_lower(value)
        let title = gtk_accelerator_get_label(lower, GdkModifierType(rawValue: mods)).map { text in defer { g_free(text) }; return String(cString: text) } ?? ""
        var trigger = [(GDK_CONTROL_MASK, "CTRL"), (GDK_ALT_MASK, "ALT"), (GDK_SHIFT_MASK, "SHIFT"), (GDK_SUPER_MASK, "LOGO")].filter { mods & $0.0.rawValue != 0 }.map(\.1)
        trigger.append(gdk_keyval_name(lower).map { String(cString: $0) } ?? "")
        let writes = mods & ~GDK_SHIFT_MASK.rawValue == 0 && gdk_keyval_to_unicode(value) >= 32 && gdk_keyval_to_unicode(value) != 127
        return Key(code: code, modifiers: mods, title: title, trigger: trigger.joined(separator: "+"), types: writes)
    }

    /// True when the key was used and goes no further.
    func pressed(_ value: UInt32, _ code: UInt32, _ state: UInt32, window: String) -> Bool {
        if let recorded {
            if Self.isModifier(value) { return false }
            self.recorded = nil
            // Escape gives up and keeps the old key.
            if value != 0xFF1B { key = Self.key(value, code, state) }
            recorded()
            return true
        }
        guard inCall else { return false }
        if held == code { return true } // repeats
        let isCall = window == callTitle, free = isCall && !isWriting()
        if mode != .none, let key, key.code == code, key.modifiers == state & Self.modifiers, !key.types || free {
            held = code
            press(true)
            return true
        }
        guard value == Self.space, state & Self.modifiers == 0, free else { return false }
        held = code
        controller.holdToTalk(true)
        return true
    }

    func released(_ code: UInt32) {
        guard held == code else { return }
        letGo()
    }

    /// The key's end is not told to a window that lost the keyboard.
    func letGo() {
        guard held != nil else { return }
        held = nil
        if mode == .pushToTalk || controller.holdsToTalk { controller.holdToTalk(false) }
    }

    nonisolated(unsafe) private static weak var current: PushToTalk?
    private static let down: @convention(c) (UnsafeMutableRawPointer?, guint, guint, UInt32, UnsafeMutableRawPointer?) -> gboolean = { controller, value, code, state, _ in
        let window = controller.flatMap { gtk_event_controller_get_widget(OpaquePointer($0)) }
        let title = window.flatMap { gtk_window_get_title(UnsafeMutableRawPointer($0).assumingMemoryBound(to: GtkWindow.self)) }.map { String(cString: $0) } ?? ""
        let used = PushToTalk.current?.pressed(value, code, state, window: title) == true
        if used { LoomTransaction.flush() }
        return used ? 1 : 0
    }
    private static let up: @convention(c) (UnsafeMutableRawPointer?, guint, guint, UInt32, UnsafeMutableRawPointer?) -> Void = { _, _, code, _, _ in
        PushToTalk.current?.released(code)
        LoomTransaction.flush()
    }
    private static let active: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { window, _, _ in
        guard let window, gtk_window_is_active(window.assumingMemoryBound(to: GtkWindow.self)) == 0 else { return }
        PushToTalk.current?.letGo()
        LoomTransaction.flush()
    }

    /// Listens on every window that is not listened to yet.
    private func watchWindows() {
        Self.current = self
        guard let list = gtk_window_get_toplevels() else { return }
        for index in 0..<g_list_model_get_n_items(list) {
            guard let item = g_list_model_get_item(list, index) else { continue }
            defer { g_object_unref(item) }
            let object = item.assumingMemoryBound(to: GObject.self)
            guard gtk_window_get_transient_for(item.assumingMemoryBound(to: GtkWindow.self)) == nil, g_object_get_data(object, "alkugram-talk") == nil, let keys = gtk_event_controller_key_new() else { continue }
            g_object_set_data(object, "alkugram-talk", item)
            gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
            g_signal_connect_data(UnsafeMutableRawPointer(keys), "key-pressed", unsafeBitCast(Self.down, to: GCallback.self), nil, nil, GConnectFlags(rawValue: 0))
            g_signal_connect_data(UnsafeMutableRawPointer(keys), "key-released", unsafeBitCast(Self.up, to: GCallback.self), nil, nil, GConnectFlags(rawValue: 0))
            g_signal_connect_data(item, "notify::is-active", unsafeBitCast(Self.active, to: GCallback.self), nil, nil, GConnectFlags(rawValue: 0))
            gtk_widget_add_controller(item.assumingMemoryBound(to: GtkWidget.self), keys)
        }
    }
}
