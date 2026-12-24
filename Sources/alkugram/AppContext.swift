import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// What a feature needs of the app, so that it can live in a file of its own instead of main.swift:
///
///     // Sources/alkugram/Polls+Host.swift
///     func installPolls(_ app: AppContext) {
///         app.onAccountChange { type in … }
///         if app.flag("--poll") { app.after(0.5) { … } }
///     }
///
/// and one line in main.swift, under "Features": `installPolls(app)`. See docs/building-blocks.md.
final class AppContext {
    let account: Account
    let strings: Strings
    let avatars: Avatars
    let window: AppWindow
    let shell: ShellView
    /// The open chat's composer, header and send options.
    let pane: ChatPaneLibrary
    let history: ChatHistoryLibrary
    /// How the open chat's rows come, go and move (set by main.swift).
    var historyMotion: HistoryMotion!
    /// A sticker or a GIF is sent from a cell at this point of the shell: it flies to its place (SendFlight).
    var launchMedia: ((CGPoint) -> Void)?
    /// A recording is sent from the round button at this point of the recorder's overlay: it becomes the message's play button.
    var launchVoice: ((LoomView, CGPoint) -> Void)?
    /// The message actions (selection, delete, pin, forward, the message menu).
    let actions: ChatActions
    let settings: SettingsLibrary
    /// The window's menu: `app.showMenu(items, at:pick:)` opens it.
    let menu: MenuOverlay
    /// Alerts, forms, toasts and the Mac's modal documents.
    let modals: ModalHost
    /// Choosing chats, contacts and members.
    let pickers: PeerPicker
    /// The invented data and its stand-in server (`--demo`); nil in a real session.
    let demo: DemoServer?

    /// The palette the window is drawn with now.
    var palette: Palette { currentPalette() }
    private let currentPalette: () -> Palette
    private let makeLoomView: (String, LoomLibraries) throws -> LoomView

    // Navigation, set by main.swift.
    var openChat: (Int64) -> Void = { _ in }
    var openProfile: (Int64) -> Void = { _ in }
    /// Opens a Settings section by its id ("privacy", "filters", …).
    var openSettings: (String) -> Void = { _ in }
    /// Pushes a Loom document as a page over the open Settings page.
    var pushSettingsPage: (_ document: String, _ title: String, _ state: [String: Value]) -> Void = { _, _, _ in }
    /// Shows a tab of the list column: "chats", "contacts", "calls" or "settings" (mac6-search).
    var openTab: (String) -> Void = { _ in }
    /// Scrolls the open chat to a message.
    var revealMessage: (Int64) -> Void = { _ in }
    /// Lets what the window shows at a frame of the shell, with these corners, fall to dust (Dust+Host.swift).
    var dust: (CGRect, CGFloat) -> Void = { _, _ in }

    private var silenceHandlers: [() -> Void] = []
    /// Recording and playback must pause: a call began, or the window was locked with the passcode.
    func onSilence(_ body: @escaping () -> Void) { silenceHandlers.append(body) }
    func silence() { for body in silenceHandlers { body() } }

    private var themeHandlers: [(Palette) -> Void] = []

    init(account: Account, strings: Strings, avatars: Avatars, window: AppWindow, shell: ShellView, pane: ChatPaneLibrary, history: ChatHistoryLibrary,
         actions: ChatActions, settings: SettingsLibrary, menu: MenuOverlay, demo: DemoServer?, palette: @escaping () -> Palette,
         makeView: @escaping (String, LoomLibraries) throws -> LoomView) {
        self.account = account
        self.strings = strings
        self.avatars = avatars
        self.window = window
        self.shell = shell
        self.pane = pane
        self.history = history
        self.actions = actions
        self.settings = settings
        self.menu = menu
        self.demo = demo
        currentPalette = palette
        makeLoomView = makeView
        modals = ModalHost(strings: strings, compile: makeView)
        pickers = PeerPicker(account: account, avatars: avatars, pane: pane, strings: strings, modals: modals)
        addOverlay(modals.view)
        let modals = modals, menu = menu
        // The modals take the keys first (this wraps every handler main.swift has set).
        let key = window.onKey
        window.onKey = { event in
            if menu.isOpen { return key?(event) ?? false }
            // Shift+Return and Option+Return are a new line in a modal's field, not its button.
            if modals.isOpen, [36, 76].contains(event.keyCode), !event.modifierFlags.isDisjoint(with: [.shift, .option]) { return false }
            return modals.key(Int(event.keyCode)) ?? key?(event) ?? false
        }
        modals.onMenu = { [unowned self] items, pick in
            self.showMenu(items, at: self.modalMenuPoint) { if let index = Int($0) { pick(index) } }
        }
        onAccountChange { [pickers] type in
            if ["updateNewChat", "updateChatTitle", "updateChatPhoto", "updateUser", "updateUserStatus", "updateChatPosition"].contains(type) { pickers.setNeedsUpdate() }
        }
        let photos = avatars.onChange
        avatars.onChange = { [pickers] in photos?(); pickers.setNeedsUpdate() }
    }

    // MARK: Hooks

    /// Called with each TDLib update's type after the store has taken it.
    func onAccountChange(_ body: @escaping (String) -> Void) {
        let before = account.onChange
        account.onChange = { type in before?(type); body(type) }
    }

    /// Called when another chat is shown and when the chat's layout changes.
    func onChatLayout(_ body: @escaping () -> Void) {
        let before = pane.onLayout
        pane.onLayout = { before?(); body() }
        let switched = pane.onSwitch
        pane.onSwitch = { switched?($0); body() }
    }

    /// Sees key presses before the window does (not while a modal is open); true takes the key.
    func onKey(_ body: @escaping (LoomInputEvent) -> Bool) {
        let before = window.onKey, modals = modals
        window.onKey = { event in !modals.isOpen && body(event) ? true : before?(event) ?? false }
    }

    /// Called after the theme changed.
    func onTheme(_ body: @escaping (Palette) -> Void) { themeHandlers.append(body) }
    func themeChanged() { for body in themeHandlers { body(palette) } }

    // MARK: Views

    /// A view of a document (Mac/Loom or Linux). Libraries the feature implements itself: `Screens.declarations([...])`
    /// and `implementSource/Action` before this. Modals get theirs from `modals.open`.
    func makeView(_ document: String, libraries: LoomLibraries) throws -> LoomView { try makeLoomView(document, libraries) }

    /// Lays a view over the whole window, under the modals.
    /// `ofChat`: what belongs to the open chat, under everything else laid over the window.
    func addOverlay(_ view: LoomCoreView, ofChat: Bool = false) {
        guard !ofChat else { shell.overlays.insert(view, at: 0); return }
        let modals = shell.overlays.filter { $0 is ModalHostView }
        shell.overlays = shell.overlays.filter { !($0 is ModalHostView) } + [view] + modals
    }

    /// Where the open modal's menu goes: under its button, else at the pointer.
    var modalMenuPoint: CGPoint { modals.top?.menuPoint ?? shell.convert((modals.top?.view.menuEvent)?.locationInWindow ?? window.pressed ?? PointerScript.last ?? window.mouseLocationOutsideOfEventStream, from: nil) }

    /// Opens a menu at a point of the window (its middle when nil); `pick` gets the item's id.
    func showMenu(_ items: [MenuItem], at point: CGPoint? = nil, submenu: ((MenuItem) -> MenuSubmenu?)? = nil, pick: @escaping (String) -> Void) {
        let size = shell.bounds.size, strings = strings
        menu.open(items, at: point ?? CGPoint(x: size.width / 2, y: size.height / 3), in: size,
                  title: { $0.key.isEmpty ? $0.fallback : strings($0.key, fallback: $0.fallback) }, submenu: submenu, pick: pick)
        LoomTransaction.flush()
    }

    // MARK: Command line (shots and checks)

    func option(_ name: String) -> String? { alkugram.option(name) }
    func flag(_ name: String) -> Bool { alkugram.flag(name) }

    /// Runs something once the window is up: `seconds` after the start.
    func after(_ seconds: Double, _ body: @escaping @MainActor () async -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { Task { @MainActor in await body(); LoomTransaction.flush() } }
    }
}
