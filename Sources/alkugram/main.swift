import AlkuCalls
import AlkuCore
import AlkuDesktop
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUILinux
import LoomLinux
import LoomLinuxGtk
@_spi(LoomTools) import LoomUI
import TDClient

// AlkuGram for Linux. For now: signs in (on the test DC with --test-dc, from the command line) and shows the chat
// list drawn by the macOS client's chatlist.list.loom.
//
//   alkugram [--test-dc] [--dir DIR] [--phone P --code C] [--theme day|nightAccent|monochrome|…]
//            [--width 380 --height 640] [--shot out.png [--after seconds]]

FreeMemory.configure()
runWebWindowIfAsked() // WebWindow+Host.swift: a mini app's window is a process of its own
runMcpServerIfAsked() // MCP+Host.swift: `alkugram --mcp` is no window but a server for an AI tool
var arguments = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
    return value
}
func flag(_ name: String) -> Bool {
    guard let index = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: index)
    return true
}
ButtonSweep.prepare() // --sweep: looks for dead buttons (ButtonSweep.swift)
func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data("alkugram: \(text)\n".utf8))
    _exit(1) // TDLib's static destructors would abort while its receive thread runs
}

let testDCFlag = flag("--test-dc")
let demo = flag("--demo")
// MARK: - Accounts folder (branch mac4-login): without --dir, the active account of the accounts directory
// (~/.local/share/AlkuGram/accounts/<n>; the single folder of earlier versions becomes accounts/main).
let explicitDirectory = option("--dir")
// Demo mode keeps nothing: its invented chats go to a fresh temporary directory, never an account's.
let directory = explicitDirectory ?? (demo
    ? NSTemporaryDirectory() + "alkugram-demo-\(ProcessInfo.processInfo.processIdentifier)"
    : testDCFlag ? NSHomeDirectory() + "/.local/share/AlkuGram/test" : {
        let accounts = AccountsDirectory(root: AccountsDirectory.defaultRoot())
        accounts.adoptLegacy(URL(fileURLWithPath: NSHomeDirectory() + "/.local/share/AlkuGram/main"))
        return accounts.defaultFolder().path
    }())
if demo, explicitDirectory == nil { try? FileManager.default.removeItem(atPath: directory) }
// An account signed in on the test servers remembers it (alkugram/account.json).
let testDC = testDCFlag || (!demo && AccountsDirectory.info(at: URL(fileURLWithPath: directory))?.testDC == true)
// MARK: - End of accounts folder
let phone = option("--phone")
let code = option("--code")
let themeName = option("--theme") ?? AppearanceSettings.firstLight
let shot = option("--shot")
becomeTheOneCopy() // OneCopy+Host.swift: before anything is opened
// A window opens as large as it was left, the first one with the Mac's 700 × 550; a shot is 380 × 640.
let keepsWindowSize = shot == nil && !demo && !CommandLine.arguments.contains("--width")
let width = option("--width").flatMap(Double.init) ?? (keepsWindowSize ? LocalSettings.shared.number("window.width") ?? 700 : 380)
let height = option("--height").flatMap(Double.init) ?? (keepsWindowSize ? LocalSettings.shared.number("window.height") ?? 550 : 640)
let after = option("--after").flatMap(Double.init) ?? 4
let scale = option("--scale").flatMap(Double.init) ?? 2

if let name = option("--compile") {
    // Compiles one of the Mac documents and reports, for checking that it loads on Linux.
    do {
        _ = try Screens.compile(name, libraries: Screens.declarations(["chatList", "chatListChrome", "motion", "ui", "chatHistoryDrawn", "chatPane", "chatKeyboard", "alkuAuth", "foldersSidebar", "mainTabBar"]))
        print("\(name): ok")
        fflush(stdout); _exit(0)
    } catch {
        print("\(name): \(error)")
        fflush(stdout); _exit(1)
    }
}

TDClient.execute(TDObject("setLogVerbosityLevel", ["new_verbosity_level": 1]))

// The picked font (Settings ▸ Appearance ▸ Font), before the first text is drawn.
if !demo { AppearanceSettings(.shared).applyFamilyAtStart() } // a skin's font comes after it: the picked one stays
wearSkin() // Skin+Host.swift: before the first palette, text and document
guard let palette = Palette.builtIn(themeName) else { fail("unknown theme \(themeName)") }
// `--built-in-keys` says whether this package brings its keys, and ends: for scripts/linux/packaging/test.sh.
if flag("--built-in-keys") { print("alkugram: built-in keys: \(BuiltInKeys.shared == nil ? "none" : "there")"); fflush(stdout); _exit(0) }
let ownCredentials = testDC || demo ? .tdlibSampleForTestDC : ApiCredentials.user()
if ownCredentials == nil, shot != nil { fail("no API credentials: set ALKUGRAM_API_ID and ALKUGRAM_API_HASH or ~/.config/AlkuGram/api.json, or use --test-dc") }

// MARK: - App identity (branch mac4-desktop): org.alkugram.AlkuGram as the program name (WM_CLASS, Wayland app_id)
// before GTK starts, the window icon from the icon theme after.
AppIdentity.prepare()
guard LoomLinuxDisplay.shared.start() else { fail("no display; set GDK_BACKEND=broadway or run under a desktop") }
Gtk.every(milliseconds: MainTurns.interval) { MainTurns.look(); return true } // the main queue's turn while frames are drawn
AppIdentity.apply(iconSearchPath: AppIcons.searchPath)
if let buttons = Skin.current?.windowButtons { FullScreen.setButtons(buttons) }
// `--x11-identity` prints the X11 windows' WM_NAME, WM_CLASS and icon sizes once the window is up (no xprop needed).
if flag("--x11-identity") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { for info in X11Windows.list() { print("alkugram: x11 window: \(info)") } }
}
// MARK: - End of app identity
recoverFromCrash(palette: palette, scale: scale) // CrashRecovery+Host.swift: before anything of an account is opened
// Started from the menu there is no terminal to say it in: a window explains what is missing (MissingKey+Host).
let credentials = ownCredentials ?? askForCredentials(palette: palette, scale: scale)

// Demo mode talks to a stand-in for TDLib that prints the requests and shows what is sent (DemoServer). The scripted
// sign-in (--fake-auth) reads its countries from the real TDLib.
let demoServer = demo && !CommandLine.arguments.contains("--fake-auth") ? DemoServer() : nil
let account = Account(config: AccountConfig(directory: URL(fileURLWithPath: directory), testDC: testDC, credentials: credentials,
                                              deviceName: LocalSettings.shared.string(AccountConfig.deviceNameKey)),
                      client: demoServer.map { TDClient(fake: $0.server) } ?? TDClient())
demoServer?.attach(account)
account.onError = { error in FileHandle.standardError.write(Data("alkugram: \(error)\n".utf8)) }

let appTheme = AppTheme(palette: palette, scale: scale)
let avatars = Avatars(account: account, palette: palette, scale: scale)
appTheme.avatars = { avatars.image($0) }
let strings = Strings.shared
MessagePreview.localize = { key, english in strings(key, fallback: english) }
ServiceText.context.plural = { key, english, count in
    let text = strings.pluralTemplate(key, count)
    return text == key ? english : text
}
ServiceText.context.store = account.store
ServiceText.context.message = { chat, id in account.history.messages(chat).first { $0.id == id } }
let chatList = ChatListLibrary(account: account, avatars: avatars, strings: strings)
let history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: strings)
let pane = ChatPaneLibrary(account: account, avatars: avatars, strings: strings)
let topics = TopicNavigator(account: account, history: history, pane: pane, strings: strings) // mac7-topics
// AlkuGram's switches on the settings page drive the chat's time and views gain.
DisplaySettings.provider = {
    DisplaySettings(showSeconds: LocalSettings.shared.bool("alkugram.showSecondsInTime"),
                    showViewsGain: LocalSettings.shared.bool("alkugram.showViewsGain"))
}
account.setRunMode(shot: shot != nil, demo: demo)
OutsideGate.decide(shot: shot != nil, demo: demo, test: testDC || CommandLine.arguments.contains("--fake-auth"))
pane.marksChatsOpen = account.client.tellsOthers
let folderTexts = HostTexts()
// mac5-design: custom emoji in texts and beside names; the empty chat's widget.
let customEmoji = CustomEmoji(account: account, palette: palette)
history.customEmoji = customEmoji
let emptyTips = EmptyTips(account: account, avatars: avatars)
emptyTips.loadsFromServer = !demo
emptyTips.monochrome = palette.isMonochrome
appTheme.generated["peer"] = { emptyTips.image($0) }
appTheme.generated[TopicBlockImage.key] = { TopicBlockImage.image($0, scale: Double(appTheme.scale)) }
appTheme.generated["chatlist-timer"] = { avatars.timerBadge($0) }
let folders = ChatFoldersLibrary(account: account, palette: palette, strings: strings, texts: folderTexts)
let tabBar = TabBarLibrary(palette: palette, strings: strings, scale: Double(appTheme.scale))
appTheme.generated["popoverShadow"] = { PopoverShadow.image($0, scale: Double(appTheme.scale)) }
let sidebar = FolderSidebarLibrary(account: account, palette: palette, strings: strings, icons: appTheme.icons, scale: Double(appTheme.scale))
appTheme.generated["sidebar"] = { sidebar.image($0) }
history.scale = Int(appTheme.scale)
appTheme.generated["secretChatKey"] = { SecretKeyImage.image($0, scale: scale) }
appTheme.generated["bubble"] = { history.image($0) }
appTheme.generated["photo"] = { history.image($0) }
appTheme.generated["media"] = { history.image($0) }
appTheme.generated["calendarPreview"] = { searchHost?.chatCalendar.image($0) } // mac8-rest
// The wallpaper, drawn for the window's size ("wallpaper:<w>x<h>:<version>", Backdrop+Host.swift).
let wallpaper = Wallpaper(palette: palette, scale: scale)
appTheme.generated["wallpaper"] = { name in
    let parts = name.split(separator: ":"), size = parts.count > 1 ? parts[1].split(separator: "x").compactMap { Double($0) } : []
    return wallpaper.image(size: size.count == 2 ? CGSize(width: size[0], height: size[1]) : shell.bounds.size)
}
appTheme.generated["wallpaperColumn"] = { columnWallpaper($0) }
// MARK: - Composer panel's pictures (branch mac2-panel): the emoji panel's section and tab icons ("emojies:…").
let entertainment = Entertainment(account: account, strings: strings, palette: palette, directory: URL(fileURLWithPath: directory), customEmoji: customEmoji)
appTheme.generated["markup"] = { [unowned appTheme] in appTheme.markupIcon($0) }
appTheme.generated["emojies"] = { [icons = appTheme.icons, unowned appTheme] name in
    guard let icon = Entertainment.iconName(name) else { return nil }
    // On the panel's glass a light theme has them in the text's colour, the recents a little lighter (pickerChromeColor).
    guard name.hasSuffix(":black"), !appTheme.palette.isDark else { return icons.image(icon) }
    return icons.image(icon + "@" + appTheme.palette["text"].withAlpha(name.contains(":recent:normal") ? 0.8 : 1).hex)
}
appTheme.generated["story-strip-badge"] = { _ in StoryStrip.badge(appTheme.palette, scale: scale * 44 / 52) } // the plus on "My Story"
let theme = appTheme.loomTheme
let environment = AppEnvironment(strings: strings)

let libraries = Screens.declarations(["chatList", "chatListChrome", "motion", "ui", "chatHistoryDrawn", "chatPane", "chatKeyboard", "alkuAuth", "foldersSidebar", "mainTabBar", "widgetRecentPeers", "navigate"], own: [EmptyTips.declaration])
emptyTips.install(into: libraries)
chatList.install(into: libraries)
declareBotActions(libraries) // mac7-bots
history.install(into: libraries)
pane.install(into: libraries)
folders.install(into: libraries)
sidebar.install(into: libraries)
tabBar.install(into: libraries)

func load(_ name: String) -> Document {
    do { return try Screens.compile(name, libraries: libraries) } catch { fail("\(name).loom: \(error)") }
}
var context = LoomUIContext(theme: theme, localize: { strings($0) })
context.libraries = libraries
SettingsControls(theme: { appTheme.loomTheme }, localize: { strings($0) }).install(into: &context) // mac7-settings
appTheme.generated["colorPicker"] = { SettingsControls.image($0) }
// mac5-design: the Mac's Liquid Glass.
MacGlass.isDark = palette.isDark
// The tab capsule's selection pill, its clicks and drags (main.tabbar.loom's `meta tabGroup`).
Screens.installPlugins()
Motion.install()
context.makeGlass = { MacGlass($0) }
func makeView(_ name: String, registry: LoomHostText? = nil) -> LoomView {
    let document = load(name)
    let view = LoomView(document: document, theme: theme, environment: environment, frame: .zero, native: context, images: customEmoji.images, trust: .app, hostTextRegistry: registry)
    view.hostedLayers = { customEmoji.hostedLayer($0) }
    view.install(libraries: libraries)
    // A document's `meta background` names what the view paints under it ("clear": nothing, as the Mac hosts do).
    if let background = document.meta["background"]?.asString { view.backgroundToken = background }
    return view
}

// MARK: - Selecting text (branch mac8-select): before the other clicks on the history; TextSelection+Host.swift.
let textSelection = HistorySelection(history)
let textSelector = TextSelector(textSelection)
LoomPlugins.register { _, document in document.functions.contains("chatHistoryDrawn.presentation") ? textSelector : nil }
/// The rows' states from the message selection, the selected text and the focus flash together.
let rowStates = RowStates()
// MARK: - Message selection (branch mac3-actions): clicks on the history while selecting, before HistoryClicks.
let selectionClicks = SelectionClicks()
LoomPlugins.register { _, document in document.functions.contains("chatHistoryDrawn.presentation") ? selectionClicks : nil }
// MARK: - End of message selection (registration)
// MARK: - Message interactions (branch mac2-interact): the history's clicks, registered before its view is made.
let historyClicks = HistoryClicks()
LoomPlugins.register { _, document in document.functions.contains("chatHistoryDrawn.presentation") ? historyClicks : nil }
// MARK: - End of message interactions (registration)
registerFolderDrag() // mac8-rest
let listView = makeView("chatlist.list")
// ChatListLoomBody.swift:1089: rows that change places slide as they are, from out of view they fade.
listView.lazyMargin = 0.25
listView.coalescesListScrollUpdates = true
listView.fadesOffscreenListMoves = true
listView.listMoveBackdrop = "card"
listView.rigidListRows = true
let headerView = makeView("alkugram.chat.header")
let historyView = makeView("chat.history.list.drawn", registry: history.texts.registry)
let inputView = makeView("alkugram.chat.input")
FullScreen.setDark(palette.isDark)
let window = AppWindow(title: "AlkuGram", size: CGSize(width: width, height: height))
var backdrops: [LoomView] = []
var wallpaperVersion = 0
/// Without bubbles the chat stands on its plain colour.
var chatIsPlain = false
let shell = ShellView(list: listView, header: headerView, history: historyView, input: inputView, backdrop: { color in
    let view = makeView("alkugram.backdrop")
    view.runtime.set("color", .string(color))
    backdrops.append(view)
    return view
}, border: palette["border"].hex, listColor: palette["background"].hex, chatColor: palette["chatBackground"].hex)
let emptyView = makeView("alkugram.chat.empty")
shell.empty = emptyView
let foldersView = makeView("chatlist.folders", registry: folderTexts.registry)
shell.folders = foldersView
folders.onTabs = { args in
    shell.showsFolders = folders.hasFolders
    _ = foldersView.handle("folders", args)
}
folders.onSelect = { kind in Motion.settle(listView, for: 2); chatList.list = kind; sidebar.select(kind) }
// Folders on the left, as Telegram for macOS shows them with its sidebar on (`--folders tabs` for the tab strip).
// A var: Settings ▸ Chat Folders moves them between the left and the top.
var usesSidebar = option("--folders") != "tabs"
let sidebarView = makeView("sidebar.folders", registry: sidebar.texts.registry)
do {
    let fillView = makeView("alkugram.backdrop")
    shell.sidebar = (sidebarView, makeView("alkugram.sidebar.edit"), fillView)
}
sidebar.onUpdate = { record in
    shell.showsSidebar = usesSidebar && folders.hasFolders
    listTop.runtime.set("inline", .bool(!shell.showsSidebar)) // PeersListController.usesInlineBackButton
    _ = sidebarView.handle("update", [record])
}
sidebar.onSelect = { kind in Motion.settle(listView, for: 2); chatList.list = kind; folders.select(kind) }
// `--list-width <points>`, `--compact-list` (demo mode keeps no choice of its own).
shell.preferredListWidth = (option("--list-width").flatMap(Double.init) ?? (demo ? nil : LocalSettings.shared.number("list.width"))).map { CGFloat($0) } ?? SplitLayout.defaultListWidth
shell.isCompact = flag("--compact-list") || !demo && LocalSettings.shared.bool("list.compact")
history.width = shell.chatFrame.width
inputView.runtime.set("w", .double(Double(shell.chatFrame.width)))
do {
    let c = palette["background"]
    let tint = Value.list([.double(c.r), .double(c.g), .double(c.b), .double(0.4)])
    inputView.runtime.set("tint", tint)
    headerView.runtime.set("tint", tint)
    headerView.runtime.set("w", .double(Double(shell.chatFrame.width)))
}
shell.onHistoryWidth = { width in
    history.width = width
    inputView.runtime.set("w", .double(Double(width)))
    headerView.runtime.set("w", .double(Double(width)))
    pane.setHeaderWidth(Double(width))
}
let historyMotion = HistoryMotion(history, view: historyView)
history.onRows = { rows in historyMotion.publish(rows) }
history.loadsFromServer = !demo
history.showsWaitingFiles = flag("--media-states")
if demo, history.showsWaitingFiles { MainActor.assumeIsolated { Demo.mediaStates(account) } }
chatList.loadsFromServer = !demo
window.contentView = shell
shell.frame = CGRect(origin: .zero, size: window.contentSize)
// A smaller --width or --height (screenshots of one pane) keeps its own size.
FullScreen.setMinimumSize(width: min(width, Double(shell.minimumSize.width)), height: min(height, Double(shell.minimumSize.height)))
let startsHidden = flag("--hidden") && shot == nil // Tray+Host.swift
if !startsHidden { window.show() }
if let slow = option("--slow").flatMap(Double.init), let layer = shell.layer { Motion.slow(layer, by: slow) } // for films (Script+Host.swift)

/// `clicked`: its row in the chat list was (Lockdown Mode asks about that sooner). `over`: it opens over what is shown, and
/// Back leads back there; else everything else closes.
func openChat(_ id: Int64, clicked: Bool = false, over: Bool = navigator.opensOver) {
    if chatLock?.asks(chat: id, then: { openChat(id, clicked: clicked, over: over) }) == true { return } // AlkuGram's locked chats
    func show() { if over { navigator.pushChat(id) } else { navigator.openChat(id) } }
    if history.chatId == id { show() } else { Lockdown.openChat(id, clicked: clicked, account.store, open: show) }
}
/// The chat left the lists: it closes, as on the Mac, and so does its profile.
func closeChat(_ id: Int64) { navigator.remove(id) }
account.onChange = { type in
    if type == "updateChatFolders" { loadFolders() }
    chatList.setNeedsUpdate()
    // The folder strip and column show folders and unread counts only.
    if type == "updateChatFolders" || type == "updateUnreadChatCount" || type == "updateOption" {
        folders.update()
        sidebar.update()
    }
}
account.history.onChange = { chat in if chat == history.chatId { history.setNeedsUpdate() } }
avatars.onChange = { chatList.setNeedsUpdate(); history.setNeedsUpdate(); pane.update() }
chatList.onOpen = { id in openChat(id, clicked: true) }
// MARK: - Chat actions (branch ui-actions) -------------------------------------------------------------------------
// The message and chat menus (drawn in the window: the Linux host has no menu windows), the composer's reply bar,
// the in-chat search, the chat info panel, the scroll-to-bottom button and older history on scrolling up.
//   --menu <message id|last> [--menu-hover <item>] [--menu-pick <item>]  open a message's menu (and pick an item)
//   --chat-menu  --reply-to <message id|last>  --draft <text>  --chat-search <text>  --info  --scrolled-up
let menu = MenuOverlay()
let actions = ChatActions(account: account, strings: strings, pane: pane, history: history, menu: menu)
actions.loadsFromServer = !demo
pane.loadsFromServer = !demo
actions.copy = { text in
    TextClipboard.copy(text)
    print("alkugram: copied \(text.count) characters")
}
let appMenuView = makeView("alkugram.app.menu")
let infoView = makeView("alkugram.chat.info")
let downView = makeView("alkugram.chat.down")
downView.passesThroughUnpainted = true
headerView.passesThroughUnpainted = true
appMenuView.isHidden = true
shell.info = infoView
shell.overlays = [downView, appMenuView]
do {
    let c = palette["background"]
    downView.runtime.set("tint", .list([.double(c.r), .double(c.g), .double(c.b), .double(0.4)]))
    // AppMenu.Presentation.backdropColor is the background at 0.35 over macOS's blurring glass, which comes out as a
    // grey a sixth of the way from the background to the text (the menu) and a tenth (the reaction strip) on the Mac;
    // the Linux glass blurs less, so the same greys are laid on nearly opaque.
    let t = palette["text"]
    func mix(_ f: Double) -> Value { .list([.double(c.r + (t.r - c.r) * f), .double(c.g + (t.g - c.g) * f), .double(c.b + (t.b - c.b) * f), .double(0.92)]) }
    // Light themes keep the background's white, as the Mac's light glass does.
    let dark = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b < 0.5
    appMenuView.runtime.set("tint", mix(dark ? 0.17 : 0.02))
    appMenuView.runtime.set("tintBar", mix(dark ? 0.1 : 0.02))
}
menu.onChange = { record in
    appMenuView.runtime.set("m", record)
    appMenuView.isHidden = !menu.isOpen
    // A menu drawn in the window lies over the modal it was opened from (alku4-textai).
    if menu.isOpen, inWindowMenus, appMenuView.superview === shell, shell.subviews.last !== appMenuView { appMenuView.removeFromSuperview(); shell.addSubview(appMenuView) }
}
appMenuView.onEmit = { name, args in if name == "menu" { menu.handle(args) } }
// MARK: - Native menus (branch mac4-desktop) ------------------------------------------------------------------------
// MenuOverlay's menus (the message menu with its reaction strip, the chat's ⋯ menu with its submenus, the attach and
// compose menus) open as popups over the window: Loom's LoomMenuPresenter, a GtkPopover per level that may reach
// past the window, with hover submenus, arrow keys and Ctrl+letter shortcuts. Shots composite the popups onto the
// window's picture. `--in-window-menus` keeps the menu drawn inside the window (also used when popups fail), and
// so does a live window without a compositor (i3, Xfce with it off), where a popup would stand in a black box.
let inWindowMenus = flag("--in-window-menus") || (shot == nil && !FullScreen.isComposited)
let nativeMenuDocument = load("alkugram.native.menu")
let nativeMenus = NativeMenus(window: window, view: shell, style: {
    // The in-window menu's glass tint: the background a sixth of the way to the text (dark) or nearly white (light).
    let c = appTheme.palette["background"], t = appTheme.palette["text"]
    let dark = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b < 0.5
    let f = dark ? 0.17 : 0.02
    func byte(_ v: Double) -> UInt32 { UInt32((max(0, min(1, v)) * 255).rounded()) }
    let hex = byte(c.r + (t.r - c.r) * f) << 16 | byte(c.g + (t.g - c.g) * f) << 8 | byte(c.b + (t.b - c.b) * f)
    return LoomMenuPresenter.Style(backdrop: .blur, dark: dark, fill: LoomTheme.rgb(hex, 0.92))
}) {
    let view = LoomView(document: nativeMenuDocument, theme: appTheme.loomTheme, environment: environment, frame: .zero, native: context, trust: .app)
    view.install(libraries: libraries)
    view.backgroundToken = "clear"
    return view
}
// The message menu's reaction strip, the presenter's top panel: the in-window strip's glass tint (`tintBar`).
let nativeReactionsDocument = load("alkugram.native.reactions")
nativeMenus.makeStrip = {
    let view = LoomView(document: nativeReactionsDocument, theme: appTheme.loomTheme, environment: environment, frame: .zero, native: context, trust: .app)
    view.install(libraries: libraries)
    view.backgroundToken = "clear"
    let c = appTheme.palette["background"], t = appTheme.palette["text"]
    let f = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b < 0.5 ? 0.1 : 0.02
    view.runtime.set("tint", .list([.double(c.r + (t.r - c.r) * f), .double(c.g + (t.g - c.g) * f), .double(c.b + (t.b - c.b) * f), .double(0.92)]))
    return view
}
nativeMenus.enabled = !inWindowMenus
nativeMenus.betterInside = !flag("--menus-past-window")
menu.native = nativeMenus
/// mac5-polish: other native menus' popups (the video viewer's options).
var extraMenuWindows: () -> [LoomWindow] = { [] }
/// The window's picture (PNG) with the open native menus laid over it where they are on screen.
func snapshotWithMenus() -> (png: [UInt8], width: Int, height: Int)? { canvasWithMenus().map { ($0.png(), $0.width, $0.height) } }
func canvasWithMenus(quiet: Bool = false) -> Canvas? {
    guard let canvas = window.snapshot() else { return nil }
    let scale = Double(canvas.width) / Double(max(1, window.contentSize.width))
    for case let popup as LoomLinuxWindow in nativeMenus.windows + extraMenuWindows() {
        guard let picture = popup.snapshot() else { continue }
        canvas.paint(picture.snapshot(), at: Double(popup.frame.minX - window.frame.minX) * scale, Double(popup.frame.minY - window.frame.minY) * scale)
        if !quiet { print("alkugram: native menu popup \(Int(popup.frame.width))x\(Int(popup.frame.height)) at \(Int(popup.frame.minX - window.frame.minX)),\(Int(popup.frame.minY - window.frame.minY))") }
    }
    return canvas
}
// MARK: - End of native menus
var historyScrolledUp = false
/// The info column's width at the chat's right (the profile, branch mac3-profile, makes it 380).
var infoColumnWidth: CGFloat = 320
/// The height of what stands in the composer's place (the chat theme picker).
var chatFooterHeight: CGFloat?
/// Called after every layout with the window's size (the profile column sizes its view).
var onChatActionsLayout: ((CGSize) -> Void)?
func layoutChatActions() {
    // The info column narrows the chat: its rows, header and composer take the new width in the same frame.
    if shell.infoWidth != (pane.infoShown ? infoColumnWidth : 0) { ResizePass.run(in: shell, placeChatActions) } else { placeChatActions() }
}
private func placeChatActions() {
    shell.infoWidth = pane.infoShown ? infoColumnWidth : 0
    shell.headerHeight = pane.headerViewHeight
    // The history starts under the bar and the header's panels (the Mac's listTopInset).
    let topInset = 62 + pane.panelsHeight + shell.playerHeight
    if history.topInset != topInset { history.topInset = topInset; history.setNeedsUpdate() }
    shell.inputHeight = pane.inputHeight
    // The last message stays above the composer when the reply bar makes it taller.
    history.bottomInset = chatFooterHeight ?? pane.inputHeight
    let size = shell.bounds.size
    for view in [appMenuView, downView] {
        view.runtime.set("w", .double(Double(size.width)))
        view.runtime.set("h", .double(Double(size.height)))
    }
    infoView.runtime.set("w", .double(Double(infoColumnWidth)))
    infoView.runtime.set("h", .double(Double(size.height)))
    onChatActionsLayout?(size)
    let chat = shell.chatFrame
    // chat.screen.layout.loom's "nav.scroller": a 64-point box at the right edge, 6 above the composer.
    let unread = history.thread?.isApart == true ? 0 : history.thread != nil ? topics.unread : pane.chatId.flatMap { account.store.chats[$0]?.unreadCount } ?? 0
    downView.runtime.set("b", .record([
        "show": .bool(historyScrolledUp && pane.chatId != nil && !shell.chatIsCovered), "x": .double(Double(chat.maxX - 64)),
        "y": .double(Double(chat.maxY - shell.inputHeight - 6 - 64)),
        "count": .string(unread <= 0 ? "" : Numbers.short(unread)),
    ]))
}
pane.onLayout = { layoutChatActions() }
// The composer's state bar follows the chat's mute setting and the user's membership.
let accountChangeBefore = account.onChange
account.onChange = { type in
    accountChangeBefore?(type)
    if type == "updateChatNotificationSettings" || type == "updateSupergroup" || type == "updateChatPermissions" { pane.update(); layoutChatActions() }
}
let chatSizeBefore = shell.onChatSize
shell.onChatSize = { size in
    chatSizeBefore?(size)
    layoutChatActions()
}
/// A point in the window for a history row: where the pointer was, or the row's middle.
func menuPoint(row: Int) -> CGPoint? {
    if let event = historyView.menuEvent { return shell.convert(event.locationInWindow, from: nil) }
    guard let element = historyView.element(id: "m\(row)") else { return nil }
    let rect = historyView.convert(historyView.rect(of: element), to: shell)
    return CGPoint(x: rect.midX, y: rect.midY)
}
let historyEmitBefore = historyView.onEmit
historyView.onEmit = { name, args in
    historyEmitBefore?(name, args)
    guard name == "drawnRow", args.count >= 2, args[1].asString == "menu", let row = args[0].asDouble, let point = menuPoint(row: Int(row)) else { return }
    openRowMenu(Int(row), at: point, place: historyView.menuEvent.map { historyView.convert($0.locationInWindow, from: nil) })
}
/// The menu of a history row; `place`: where in the history the click was.
func openRowMenu(_ row: Int, at point: CGPoint, place: CGPoint?) {
    if let ad = history.adRows[row] { history.adClicked("menu:\(history.chatId ?? 0):\(ad)"); return } // mac7-extras
    var local: CGPoint?
    if let place, let element = historyView.element(id: "m\(row)") {
        let rect = historyView.rect(of: element)
        local = CGPoint(x: place.x - rect.minX, y: place.y - rect.minY)
    }
    if let local, openBotButtonMenu(history.target(row: row, at: local), at: point) { return } // alku1-alku
    if let local, let peer = history.sender(photoAt: local, row: row) { MainActor.assumeIsolated { openSenderMenu(peer, at: point) }; return } // Numbers+Host.swift
    if let place { textMenu(at: place) } // mac8-select
    actions.openMessageMenu(row: row, at: point, local: local, in: shell.bounds.size)
}
// The ⋯ menu (ChatMenuController, as the Mac's buildChatActionsMenu); its server items only in a real session, and
// Mute alone (locally) in demo mode.
let chatMenu = ChatMenuController(account: account, strings: strings, pane: pane, menu: menu)
chatMenu.loadsFromServer = !demo
chatMenu.onSearch = { _ in pane.openSearch() }
chatMenu.onMenu = { items in print("alkugram: chat menu: \(items.map(\.id).joined(separator: " "))") }
// mac4-desktop: `--chat-menu-hover <item>` highlights an item of the ⋯ menu (a submenu's item opens the submenu).
if let hover = option("--chat-menu-hover") {
    let onMenu = chatMenu.onMenu
    chatMenu.onMenu = { items in onMenu?(items); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { menu.hover(hover) } }
}
pane.onMore = {
    let chat = shell.chatFrame
    chatMenu.open(at: CGPoint(x: chat.maxX - 12, y: 56 + shell.playerHeight), in: shell.bounds.size)
}
/// Scrolls the history so that a row sits `offset` points from the top, then lets it scroll freely again.
var historyScrolls = 0
/// `animated`: glides there as the Mac's list does (ChatHistoryPosition's navigation curve, 0.35 seconds: LoomView.scrollTimingFunction).
func scrollHistory(toRow key: Int, offset: CGFloat, animated: Bool = false) {
    if animated, Motion.allowed, historyView.window != nil {
        historyView.setScrollPosition(nil)
        historyScrolls += 1
        historyView.scrollList(to: .num(Double(key)), offset: offset, animated: true)
        return
    }
    historyView.setScrollPosition(LoomView.LoomScrollPosition(key: .num(Double(key)), offset: offset))
    historyView.scrollList(to: .num(Double(key)), offset: offset) // the hold alone moves only with the next layout
    // Only the last of several quick jumps lets go (stepping through search results).
    historyScrolls += 1
    let scroll = historyScrolls
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if scroll == historyScrolls { historyView.setScrollPosition(nil) } }
}
pane.onReveal = { id in revealMessage(id) }
downView.onEmit = { name, _ in
    guard name == "down", let key = history.bottomRowKey else { return }
    scrollHistory(toRow: key, offset: shell.chatFrame.height - history.bottomInset, animated: true)
}
// Older messages when scrolled near the top (Telegram for macOS loads the next page as the top comes into view),
// and the scroll-to-bottom button once the history is scrolled up by more than a screen's third. Reads only.
var loadingOlder = false
var olderDone: Set<Int64> = []
let historyScrollBefore = historyView.onScroll
historyView.onScroll = { element in
    historyScrollBefore?(element)
    let up = element.maxScrollOffset - element.scrollOffset.y > max(200, element.frame.height / 3)
    if up != historyScrolledUp { historyScrolledUp = up; layoutChatActions() }
    if history.thread?.log == true { if element.scrollOffset.y < 400, let log = history.log { Task { @MainActor in await log.loadOlder() } }; return }
    if topics.pager != nil { if element.scrollOffset.y < 400 { loadOlderInTopic() }; return } // mac7-topics
    guard history.loadsFromServer, !loadingOlder, element.scrollOffset.y < 400, let chatId = history.chatId, !olderDone.contains(chatId),
          !account.history.messages(chatId).isEmpty else { return }
    loadingOlder = true
    Task { @MainActor in
        let count = await history.pager.loadOlder(chatId) // mac6-reading: from the shown part's start
        if count == 0 { olderDone.insert(chatId) }
        loadingOlder = false
    }
}
// A message id, or "last" for the open chat's newest message.
func messageOption(_ name: String) -> (() -> Int64?)? {
    guard let value = option(name) else { return nil }
    // "lastout": the newest message the user sent (for the edit and delete flows).
    if value == "lastout" { return { history.chatId.flatMap { account.history.messages($0).last(where: { !$0.isService && $0.isOutgoing && $0.deletedAt == nil })?.id } } }
    return { value == "last" ? history.chatId.flatMap { account.history.messages($0).last(where: { !$0.isService })?.id } : Int64(value) }
}
let menuAtStart = messageOption("--menu")
let menuHover = option("--menu-hover")
let menuPick = option("--menu-pick")
/// `--menu-react <n|more>` clicks the native message menu's reaction strip (the n-th reaction, or its expand button).
let menuReact = option("--menu-react")
let chatMenuAtStart = flag("--chat-menu")
let replyAtStart = messageOption("--reply-to")
let draftAtStart = option("--draft")
let searchAtStart = option("--chat-search")
let infoAtStart = flag("--info")
let scrolledUpAtStart = flag("--scrolled-up")
/// Prints the open message menu's items and hovers or picks one, as the command line asks (the menu may open later, once
/// TDLib has answered).
func applyMenuOptions(_ items: [MenuItem]) {
    print("alkugram: message menu \(menu.isOpen ? "open" : "not open"): \(items.map(\.id).joined(separator: " ")) reactions: \(menu.reactions.joined())")
    if let menuHover { appMenuView.runtime.set("hover", .string(menuHover)); menu.hover(menuHover) } // mac4-desktop: native too
    if let menuReact {
        // A moment after the strip's popup appeared, a tap on the cell as the pointer would make.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            let id = menuReact == "more" ? "react.more" : "react." + menuReact
            guard let strip = nativeMenus.strip, let element = strip.element(id: id) else { print("alkugram: --menu-react: no \(id) in the strip"); return }
            strip.tap(element)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { print("alkugram: --menu-react \(menuReact): menu \(menu.isOpen ? "still open" : "closed")") }
        }
    }
    if let menuPick {
        menu.pick(menuPick)
        // The flows ask TDLib first (Delete reads the messages' properties): look a moment later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { applyMessageActionsAtStart() }
    }
}
/// Puts the open chat in the state the command line asks for (headless shots cannot click).
func applyActionsAtStart() {
    if let id = replyAtStart?() { pane.setReply(id) }
    if let draftAtStart { inputView.runtime.set("draft", .string(draftAtStart)) }
    if infoAtStart { pane.showInfo(true) }
    if let searchAtStart {
        pane.openSearch()
        _ = headerView.handle("setQuery", [.string(searchAtStart)])
    }
    if scrolledUpAtStart { historyScrolledUp = true; layoutChatActions() }
    if chatMenuAtStart { pane.button("more") }
    if let menuAtStart = menuAtStart?() {
        actions.onMessageMenu = { items in actions.onMessageMenu = nil; applyMenuOptions(items) }
        let key = history.rowKey(forMessage: menuAtStart)
        // The row's element (`m<key>`) exists only once the history has laid out the published rows, which can be a
        // moment after the chat opens: wait for it (up to 3 seconds), then right-click it as a pointer would.
        func open(_ tries: Int) {
            if let key, let element = historyView.element(id: "m\(key)") {
                // Where a right click on the bubble would be: the bubble's middle, in the window.
                let row = historyView.rect(of: element)
                let local = history.bubbleCenter(row: key) ?? CGPoint(x: row.width / 2, y: row.height / 2)
                let point = historyView.convert(CGPoint(x: row.minX + local.x, y: row.minY + local.y), to: shell)
                actions.openMessageMenu(message: menuAtStart, at: point, in: shell.bounds.size)
                return
            }
            if key != nil, tries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { open(tries - 1) }
                return
            }
            // Not in the history: near the bottom right of the chat, as a right click there would.
            print("alkugram: --menu: message \(menuAtStart) has no row; the menu opens at the chat's corner")
            let chat = shell.chatFrame
            actions.openMessageMenu(message: menuAtStart, at: CGPoint(x: chat.maxX - 360, y: chat.maxY - shell.inputHeight - 220), in: shell.bounds.size)
        }
        open(30)
    }
}
if menuAtStart != nil || chatMenuAtStart || replyAtStart != nil || draftAtStart != nil || searchAtStart != nil || infoAtStart || scrolledUpAtStart {
    DispatchQueue.main.asyncAfter(deadline: .now() + (option("--act-at").flatMap(Double.init) ?? (demo ? 1 : max(1, after - 2)))) { applyActionsAtStart() } // --act-at <s>: mac5-polish
}
layoutChatActions()
// Message actions (branch mac3-actions): Edit, Pin/Unpin, Forward, Select, Report and Delete as the Mac runs them.
//   --menu-pick edit|pin|unpin|forward|select|report|delete opens the flow; then for shots and checks:
//   --select <id,id,…|last>  select messages   --share-query <text>  --share-pick <chat id>  --edit-text <text>
//   --confirm  confirm the open dialog / send the forward / save the edit (demo mode only: refused otherwise)
//   --report-pick <option id>
let modalView = makeView("alkugram.chat.modal")
let shareView = makeView("alkugram.chat.share")
let selectionView = makeView("alkugram.chat.selection")
modalView.isHidden = true
shareView.isHidden = true
selectionView.passesThroughUnpainted = true
shell.overlays = shell.overlays + [selectionView, shareView, modalView]
var modalRevision = -1.0
actions.modal.onChange = { record in
    if case let .record(r) = record, let revision = r["revision"]?.asDouble, revision != modalRevision {
        modalRevision = revision
        modalView.runtime.set("comment", .string(""))
    }
    let wasOpen = !modalView.isHidden
    if wasOpen, !actions.modal.isOpen { Motion.closeCard([modalView], in: shell) }
    modalView.runtime.set("md", record)
    modalView.isHidden = !actions.modal.isOpen
    if !wasOpen, actions.modal.isOpen { Motion.openCard(modalView, card: "report.card", dims: ["modal.backdrop"]) }
}
modalView.onEmit = { name, args in if name == "modal" { actions.modal.handle(args) } }
var shareRevision = (-1.0, -1.0)
actions.share.onChange = { record in
    if case let .record(r) = record {
        let revision = (r["revision"]?.asDouble ?? 0, r["clear"]?.asDouble ?? 0)
        if revision.0 != shareRevision.0 { shareView.runtime.set("comment", .string("")) }
        if revision != shareRevision { shareView.runtime.set("tokenText", .string("")) }
        shareRevision = revision
    }
    let wasOpen = !shareView.isHidden
    if wasOpen, !actions.share.isOpen { Motion.closeCard([shareView], in: shell) }
    shareView.runtime.set("sm", record)
    shareView.isHidden = !actions.share.isOpen
    if !wasOpen, actions.share.isOpen { Motion.openCard(shareView, card: "share.card", dims: ["share.backdrop"]) }
}
shareView.onEmit = { name, args in if name == "share" { actions.share.handle(args) } }
if demo { pane.editor = { chatId, id, edit in actions.demoEdit(chatId, id, edit) } }
var historyRowHeights: [Int: CGFloat] = [:]
let historyRowsBefore = history.onRows
history.onRows = { rows in
    historyRowsBefore?(rows)
    var heights: [Int: CGFloat] = [:]
    // A row is {k, h, …} or, packed, k + h × 2³² (chat.history.list.drawn.loom reads both).
    for row in rows.asList ?? [] {
        if case let .record(r) = row, let k = r["k"]?.asDouble { heights[Int(k)] = CGFloat(r["h"]?.asDouble ?? 0) }
        else if let v = row.asDouble { heights[Int(v.truncatingRemainder(dividingBy: 4_294_967_296))] = CGFloat(floor(v / 4_294_967_296)) }
    }
    historyRowHeights = heights
    if actions.selected != nil { DispatchQueue.main.async { publishSelection() } }
}
selectionClicks.active = { actions.selected != nil }
selectionClicks.messageRows = { history.messageRows }
selectionClicks.onToggle = { id, range in actions.toggleSelection(id, range: range) }
selectionClicks.isBeside = { history.isBeside(row: $0, at: $1) }
selectionClicks.onDrag = { actions.dragSelection(from: $0, to: $1, begins: $2) }
/// The checks on the rows and the selection bar in place of the composer.
func publishSelection() {
    let on = actions.selected != nil && pane.chatId != nil && !shell.chatIsCovered
    rowStates.set("messages", on ? RowStates.fields(actions.selectionInteractions(heights: historyRowHeights)) : [:])
    inputView.isHidden = on
    let bar = actions.selectionBar()
    let chat = shell.chatFrame
    if pane.panels.isSelecting != (actions.selected != nil) { pane.panels.isSelecting = actions.selected != nil; pane.update() }
    selectionView.runtime.set("s", .record([
        "on": .bool(on), "x": .num(Double(chat.minX)), "y": .num(Double(chat.maxY - 64)), "w": .num(Double(chat.width)),
        "text": .string(bar.text), "tw": .num(Double(ChatActions.barTextWidth(bar.text))),
        "dim": .bool(bar.dim), "canDelete": .bool(bar.canDelete), "canForward": .bool(bar.canForward),
    ]))
}
actions.onSelection = { publishSelection() }
pane.panels.onDone = { actions.endSelection() }
selectionView.onEmit = { name, args in
    guard name == "selection" else { return }
    switch args.first?.asString {
    case "delete": actions.deleteSelected()
    case "forward": actions.forwardSelected()
    default: break
    }
}
func layoutMessageActions() {
    let size = shell.bounds.size
    for view in [modalView, shareView, selectionView] {
        view.runtime.set("w", .double(Double(size.width)))
        view.runtime.set("h", .double(Double(size.height)))
    }
    do {
        let c = appTheme.palette["background"]
        selectionView.runtime.set("tint", .list([.double(c.r), .double(c.g), .double(c.b), .double(0.4)]))
    }
    if actions.selected != nil { publishSelection() }
}
let chatSizeBeforeActions = shell.onChatSize
shell.onChatSize = { size in
    chatSizeBeforeActions?(size)
    layoutMessageActions()
}
// Escape closes the dialog or the forward picker, ends an edit or the selection; Ctrl+C copies the selection.
do {
    let key = window.onKey
    window.onKey = { event in
        if event.keyCode == 53 {
            if actions.modal.isOpen { actions.modal.close(); return true }
            if actions.share.isOpen { actions.share.close(); return true }
            // Under another page both wait for the chat to come back.
            if actions.selected != nil, !shell.chatIsCovered { actions.endSelection(); return true }
            if pane.editing != nil, !shell.chatIsCovered { pane.setEdit(nil); return true }
        }
        let mods = event.modifierFlags.intersection([.control, .command, .option])
        if mods == .control, event.charactersIgnoringModifiers?.lowercased() == "c", actions.selected != nil, !shell.chatIsCovered, actions.copySelected() { return true }
        return key?(event) ?? false
    }
}
// A chat switch ends the selection and closes the pickers.
let paneLayoutBeforeActions = pane.onLayout
pane.onLayout = {
    paneLayoutBeforeActions?()
    if let selected = actions.selected, let chatId = history.chatId, selected.contains(where: { id in !account.history.messages(chatId).contains { $0.id == id } }) {
        actions.endSelection()
    }
}
let selectAtStart = option("--select")
let shareQueryAtStart = option("--share-query")
let sharePickAtStart = option("--share-pick")
let editTextAtStart = option("--edit-text")
let reportPickAtStart = option("--report-pick")
let confirmAtStart = flag("--confirm")
/// After --menu-pick opened a flow (or --select), puts it in the state the command line asks for.
func applyMessageActionsAtStart() {
    if let selectAtStart, let chatId = pane.chatId {
        let ids = selectAtStart == "last"
            ? account.history.messages(chatId).filter { !$0.isService }.suffix(2).map(\.id)
            : selectAtStart.split(separator: ",").compactMap { Int64($0) }
        if actions.selected == nil { actions.startSelection() }
        for id in ids where !(actions.selected ?? []).contains(id) { actions.toggleSelection(id) }
    }
    if let shareQueryAtStart, actions.share.isOpen { actions.share.setQuery(shareQueryAtStart) }
    if let sharePickAtStart, actions.share.isOpen {
        for id in sharePickAtStart.split(separator: ",").compactMap({ Int64($0) }) { actions.share.toggle(id) }
    }
    if let editTextAtStart, pane.editing != nil { inputView.runtime.set("draft", .string(editTextAtStart)) }
    if actions.share.isOpen { print("alkugram: forward picker rows: \(actions.share.rowTitles.prefix(8).joined(separator: " | ")) picked \(actions.share.picked)") }
    if actions.modal.isOpen { print("alkugram: dialog \(actions.modal.kind): \(actions.modal.title) options \(actions.modal.options.map { "\($0.text)=\($0.on)" })") }
    if let reportPickAtStart, actions.modal.kind == "report" { actions.modal.pick(reportPickAtStart) }
    if let selected = actions.selected {
        let checks = actions.selectionInteractions(heights: historyRowHeights).values.filter { if case let .record(r) = $0 { return r["ck"] != nil }; return false }.count
        print("alkugram: selected \(selected): \(actions.selectionBar().text), \(checks) checks")
    }
    if let editing = pane.editing { print("alkugram: editing message \(editing)") }
    guard confirmAtStart else { return }
    // Confirming changes the server: only demo mode does it from the command line.
    guard demo else { print("alkugram: --confirm is for demo mode only; nothing was confirmed"); return }
    if actions.modal.isOpen, actions.modal.kind == "alert" { actions.modal.confirm() }
    else if actions.modal.kind == "report" { actions.modal.handle([.string("send"), .string("demo comment")]) }
    else if actions.share.isOpen { actions.share.send("demo comment") }
    else if let editing = pane.editing, let chatId = pane.writeChatId {
        actions.demoEdit(chatId, editing, MessageEdit(FormattedText(editTextAtStart ?? "edited in demo")))
        pane.setEdit(nil, keepDraft: false)
    }
}
if selectAtStart != nil, menuAtStart == nil {
    DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 1.5 : max(1.5, after - 1.5))) { applyMessageActionsAtStart() }
}
layoutMessageActions()
// MARK: - End of chat actions ----------------------------------------------------------------------------------------
// MARK: - Composer buttons (branch mac2-panel) ----------------------------------------------------------------------
// The emoji button opens the Mac's emoji, sticker and GIF panel in a column at the chat's right (its own documents,
// Entertainment.swift); the paperclip the attach menu (Attach+Host.swift); files dragged over the chat
// the drop boxes ("without compression" / "in a quick way").
//   --panel emoji|stickers|gifs  --attach  --drop  --insert-emoji <emoji,emoji…> (as if clicked in the panel)
// Demo mode's stand-in server has invented sticker sets (DemoStickers).
if let demoServer {
    DemoStickers.slow = option("--slow-stickers").flatMap(Double.init)
    DemoStickers.install(on: demoServer.server, account: account, premium: !CommandLine.arguments.contains("--no-premium"))
    entertainment.sets.isReady = { true }
}
let entertainmentLibraries = Screens.declarations(Entertainment.libraryNames)
entertainment.install(into: entertainmentLibraries)
entertainment.isWanted = false // until the panel is shown (PanelHost, EmojiPopover)
/// The panel's `ui.` library (Stickers+Host.swift connects it): its actions hold it weakly.
let entertainmentUI = SettingsUILibrary()
entertainmentUI.install(into: entertainmentLibraries)
var entertainmentContext = LoomUIContext(theme: theme, localize: { strings($0) })
entertainmentContext.makeGlass = { MacGlass($0) } // mac5-design
entertainmentContext.libraries = entertainmentLibraries
func makeEntertainmentView(_ name: String) -> LoomView {
    let document: Document
    do { document = try Screens.compile(name, libraries: entertainmentLibraries) } catch { fail("\(name).loom: \(error)") }
    let view = LoomView(document: document, theme: theme, environment: environment, frame: .zero, native: entertainmentContext, trust: .app)
    view.install(libraries: entertainmentLibraries)
    if let background = document.meta["background"]?.asString { view.backgroundToken = background }
    return view
}
let entertainmentPages = ["emoji": makeEntertainmentView("entertainment.emojies"),
                          "stickers": makeEntertainmentView("entertainment.stickers"),
                          "gifs": makeEntertainmentView("entertainment.gifs")]
let entertainmentPanel = makeEntertainmentView("entertainment.panel")
let entertainmentSidebar = makeEntertainmentView("entertainment.sidebar")
var embeddedViews: [String: EmbeddedView] = [:]
func embedded(_ name: String, _ view: LoomView) -> EmbeddedView {
    if let control = embeddedViews[name] { return control }
    let control = EmbeddedView(view)
    embeddedViews[name] = control
    return control
}
/// The panel's place in the column and the emoji page's in the panel: a popover borrows them (Panel+Host.swift).
let panelSlot = PanelSlot(frame: .zero), emojiPageSlot = PanelSlot(frame: .zero)
panelSlot.content = entertainmentPanel
emojiPageSlot.content = entertainmentPages["emoji"]
let panelControl = EmbeddedView(panelSlot), emojiPageControl = EmbeddedView(emojiPageSlot)
entertainmentSidebar.media = { element, _ in
    element.style.image == "entertainment:picker" ? panelControl : nil
}
entertainmentPanel.media = { element, _ in
    let name = element.style.image
    guard name.hasPrefix("entertainment.page:"), let page = entertainmentPages[String(name.dropFirst("entertainment.page:".count))] else { return nil }
    return name == "entertainment.page:emoji" ? emojiPageControl : embedded(name, page)
}
for page in entertainmentPages.values {
    page.hostedLayers = { entertainment.hostedLayer($0) }
    // `meta scrollState = "offset"`: the pages follow their list's offset (the section tabs, the search bar).
    page.onScroll = { [weak page] element in page?.runtime.set("offset", .double(Double(element.scrollOffset.y))) }
}
entertainment.topEmojiRow = { entertainmentPages["emoji"]?.topRow() }
entertainment.onScroll = { tab, key, offset in
    guard let page = entertainmentPages[tab] else { return }
    page.scrollList(to: key, offset: offset, animated: page.window != nil && !PowerSaving.isOn(.shared)) { [weak page] in
        // The tabs follow the offset; on the way the rows had guessed heights, so they are asked once more.
        if let page, let list = page.listScroll() { page.runtime.set("offset", .double(Double(list.scrollOffset.y) + 0.01)) }
    }
}
entertainment.onSelect = { index in _ = entertainmentPanel.handle("pick", [.int(index)]) }
let panelFill = makeSideFill()
shell.trailing = (panelFill, entertainmentSidebar)
func layoutPanel() { panelHost?.layout() }
// An emoji goes into the composer at its caret, as if typed.
entertainment.onEmoji = { emoji in
    pane.field.insert(emoji)
    LoomTransaction.flush()
}
/// Sends media, a sticker or a GIF to the open chat, as a reply when the composer shows one.
func sendContent(_ content: [String: Any]) {
    pane.send([[content]])
}

inputView.onEmit = { name, args in
    guard name == "composer" else { return }
    switch args.first?.asString {
    case "emoji":
        panelHost?.click()
    case "changed":
        layoutPanel()
    default: break
    }
}


// Files dragged over the chat: the Mac's boxes, "as files" first, then "in a quick way" when any is a picture or video.
let dropView = makeView("alkugram.chat.drop")
dropView.passesThroughUnpainted = true
shell.overlays = shell.overlays + [dropView]
shell.dropCatcher = dropView
func dropItems(_ files: [String]) -> Value {
    let title = strings("Chat.DropTitle", fallback: "Drop files here to send them")
    var items: [Value] = [.record(["id": .string("files"), "title": .string(title),
                                   "desc": .string(strings("Chat.DropAsFilesDesc", fallback: "without compression"))])]
    if files.isEmpty || files.contains(where: { Account.mediaExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) {
        items.append(.record(["id": .string("media"), "title": .string(title),
                              "desc": .string(strings("Chat.DropQuickDesc", fallback: "in a quick way"))]))
    }
    return .list(items)
}
func layoutDrop() {
    let chat = shell.chatFrame
    dropView.runtime.set("x", .double(Double(chat.minX)))
    dropView.runtime.set("w", .double(Double(chat.width)))
    dropView.runtime.set("h", .double(Double(chat.height)))
}
dropView.onEmit = { name, args in
    let files = (args.last?.asList ?? []).compactMap(\.asString)
    switch name {
    case "dropZone":
        let hovering = args.first?.isTruthy == true && pane.chatId != nil
        layoutDrop()
        dropView.runtime.set("items", hovering ? dropItems(files) : .list([]))
    case "drop":
        dropView.runtime.set("items", .list([]))
        let asMedia = args.first?.asString == "media"
        preview.open(files, asMedia: asMedia)
    default: break
    }
}
let chatSizeBeforePanel = shell.onChatSize
shell.onChatSize = { size in
    chatSizeBeforePanel?(size)
    layoutDrop()
}

let panelAtStart = option("--panel")
let attachAtStart = flag("--attach"), dropAtStart = flag("--drop")
let emojiAtStart = option("--insert-emoji"), customAtStart = option("--insert-custom")
if panelAtStart != nil || customAtStart != nil || attachAtStart || dropAtStart || emojiAtStart != nil {
    DispatchQueue.main.asyncAfter(deadline: .now() + (option("--panel-at").flatMap(Double.init) ?? (demo ? 1 : max(1, after - 3)))) {
        if let panelAtStart {
            entertainment.select(panelAtStart == "gif" ? "gifs" : panelAtStart)
            panelHost?.show()
        }
        // --insert-custom <id,id…>: custom emoji as if clicked in the panel; --panel-scroll <row id>: the emoji page scrolled to a row
        if let ids = customAtStart {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                for id in ids.split(separator: ",").compactMap({ Int64($0) }) {
                    let alt = entertainment.customEmoji.sticker(id)?.string("emoji") ?? "⭐"
                    entertainment.onCustomEmoji?(id, alt)
                    entertainment.used(custom: id, alt: alt)
                }
            }
        }
        if let row = option("--panel-scroll") { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { entertainment.onScroll?("emoji", .string(row), 0); LoomTransaction.flush() } }
        if let emojiAtStart { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { for e in emojiAtStart.split(separator: ",") { entertainment.onEmoji?(String(e)) } } }
        if attachAtStart { attach.openMenu() }
        if dropAtStart {
            layoutDrop()
            dropView.runtime.set("items", dropItems(["photo.jpg"]))
            dropView.runtime.set("hover", .string("media"))
        }
        LoomTransaction.flush()
    }
}
// MARK: - End of composer buttons -----------------------------------------------------------------------------------
let openAtStart = option("--open")
func openRequested() {
    guard let openAtStart else { return }
    let list = account.store.mainList
    if let index = Int(openAtStart), index >= 0, index < list.count { openChat(list[index]) }
    else if let id = Int64(openAtStart) {
        if account.store.chats[id] != nil { openChat(id); return }
        // Not among the chats loaded so far.
        Task { @MainActor in
            if await account.loadChat(id) != nil { openChat(id) } else { print("alkugram: no chat \(id)") }
        }
    }
}
// MARK: - Sign-in and accounts (branch mac4-login) -----------------------------------------------------------------
// Until TDLib is ready the window shows the Mac's sign-in (auth.root.loom and each step's document, AuthFlow,
// AuthScreen) instead of the chats. Every account has a folder in the accounts directory, the parent of --dir;
// switching to another starts the app again on its folder.
//   --fake-auth            the scripted sign-in (ScriptedAuthServer: code 12345, password "secret") in place of
//                          Telegram's, for screenshots of every step; the countries still come from TDLib
//   --auth-script "…"      drives the steps (AuthScreen.run: phone:+15551234562,confirm,code:12345,…)
let accountsDirectory = AccountsDirectory(root: URL(fileURLWithPath: directory).deletingLastPathComponent())
let currentFolder = URL(fileURLWithPath: directory).standardizedFileURL
let fakeAuth = flag("--fake-auth") ? ScriptedAuthServer() : nil
let authScript = option("--auth-script")
let authLibraries = Screens.declarations(AuthFlow.libraryNames)
let authFlow = AuthFlow(send: { request, completion in
    if let fakeAuth { fakeAuth.send(request, completion: completion) } else { account.client.send(request, completion: completion) }
}, strings: strings)
fakeAuth?.forward = { request, completion in account.client.send(request, completion: completion) }
authFlow.install(into: authLibraries)
appTheme.generated["authQr"] = { name in AuthScreen.qrImage(String(name.dropFirst("authQr:".count)), scale: scale) }
appTheme.generated["authPhoto"] = { name in AuthScreen.photoImage(String(name.dropFirst("authPhoto:".count))) }
let authTheme = appTheme.loomTheme
var authContext = LoomUIContext(theme: authTheme, localize: { strings($0) })
authContext.libraries = authLibraries
func makeAuthView(_ name: String) -> LoomView {
    let document: Document
    do { document = try Screens.compile(name, libraries: authLibraries) } catch { fail("\(name).loom: \(error)") }
    let view = LoomView(document: document, theme: authTheme, environment: environment, frame: .zero, native: authContext, trust: .app)
    view.install(libraries: authLibraries)
    if let background = document.meta["background"]?.asString { view.backgroundToken = background }
    return view
}
let authScreen = AuthScreen(flow: authFlow, makeView: makeAuthView)
let authView: LoomCoreView = authScreen
// Which of the two is the window's content. (A content view has no superview here, so that cannot tell.)
var authShown = false
func showAuth(_ shown: Bool) {
    guard shown != authShown else { return }
    authShown = shown
    showContent(shown ? authScreen : shell)
}
account.onError = { error in FileHandle.standardError.write(Data("alkugram: \(error)\n".utf8)) }
// TDLib counts a folder's unread chats (updateUnreadChatCount) only once that list is loaded, so load a little of
// every folder for the sidebar's badges, when signed in and whenever the folders change. A read: nothing is opened
// or marked seen.
var foldersLoaded: Set<Int64> = []
func loadFolders() {
    guard !demo, account.authState == .ready else { return }
    let ids = account.store.folders.map(\.id).filter { !foldersLoaded.contains($0) }
    foldersLoaded.formUnion(ids)
    Task { @MainActor in
        for id in ids { await account.loadChats(.folder(id), count: 20) }
    }
}
/// The other signed-in accounts: Settings lists them, and the sign-in's close button returns to one.
let demoAccounts = flag("--demo-accounts")
func otherAccounts() -> [AccountFolder] {
    if demo, demoAccounts { return DemoMarks.accounts }
    return accountsDirectory.folders().filter { $0.url.standardizedFileURL.path != currentFolder.path }
}
authFlow.otherAccounts = otherAccounts()
/// Told when the accounts changed (Settings redraws its list).
var onAccountsChanged: (() -> Void)?
var pendingRelaunch: (() -> Void)?
var loggingOut = false
/// Starts AlkuGram again on another account's folder, keeping the window's options: TDLib is closed first so its
/// database is saved, then the process image is replaced.
func relaunch(into folder: URL, testDC folderTestDC: Bool? = nil, open chat: Int64? = nil) {
    var args: [String] = []
    var skip = false
    let withValue: Set<String> = ["--dir", "--phone", "--code", "--auth-script", "--account-script", "--open"]
    let flags: Set<String> = ["--test-dc", "--fake-auth", "--demo", "--hidden"]
    for arg in CommandLine.arguments.dropFirst() {
        if skip { skip = false; continue }
        if withValue.contains(arg) { skip = true; continue }
        if !flags.contains(arg), !OneCopy.isLink(arg) { args.append(arg) }
    }
    let info = AccountsDirectory.info(at: folder)
    if folderTestDC ?? info?.testDC ?? false { args.append("--test-dc") }
    args += ["--dir", folder.path]
    if let chat { args += ["--open", String(chat)] }
    if info != nil { accountsDirectory.active = folder.lastPathComponent }
    windowLock?.passOn()
    print("alkugram: opening the account in \(folder.path)")
    fflush(stdout)
    let start = {
        oneCopy?.leave()
        var cArgs: [UnsafeMutablePointer<CChar>?] = ([CommandLine.arguments[0]] + args).map { strdup($0) } + [nil]
        execv("/proc/self/exe", &cArgs)
        fail("could not start again: \(String(cString: strerror(errno)))")
    }
    if demo || account.authState == .closed { start(); return }
    // The other accounts' databases close too: the next program may open one of them.
    var open = 2
    let closed = { open -= 1; if open == 0 { start() } }
    pendingRelaunch = closed
    if let otherListeners { otherListeners.stopAll(done: closed) } else { closed() }
    account.close()
    // TDLib did not close in time: start anyway (its binlog is written as it goes).
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { start() }
}
/// Remembers the account that just signed in (account.json: name, phone, servers, avatar) and makes it the active one.
func signedIn() {
    guard !demo, fakeAuth == nil else { return }
    Task { @MainActor in
        guard let me = try? await account.client.request(TDObject("getMe")), let id = me.int("id") else { return }
        let small = me.object("profile_photo")?.object("small")?.object("local")
        let photo = small?.bool("is_downloading_completed") == true ? small?.string("path") : nil
        AccountsDirectory.save(AccountInfo(userId: id, firstName: me.string("first_name") ?? "", lastName: me.string("last_name") ?? "",
                                           phone: me.string("phone_number") ?? "", testDC: testDC, photoPath: photo,
                                           accentColorId: me.int("accent_color_id"), isPremium: me.bool("is_premium"), marks: PeerMarks.remembered(me)), at: currentFolder)
        accountsDirectory.active = currentFolder.lastPathComponent
        authFlow.otherAccounts = otherAccounts()
        if let path = authFlow.signupPhoto {
            account.client.send(TDObject("setProfilePhoto", ["photo": ["@type": "inputChatPhotoStatic", "photo": ["@type": "inputFileLocal", "path": path]],
                                                              "is_public": false]))
        }
        onAccountsChanged?()
    }
}
/// After this account logged out: its folder goes, and the app opens another account (or a new sign-in).
func finishLogOut() {
    let others = otherAccounts()
    encryption?.forgetKey(currentFolder) { // its key leaves the keyring
        accountsDirectory.remove(currentFolder)
        if others.isEmpty { windowLock?.store.remove() } // nothing left to lock
        if let next = others.first { relaunch(into: next.url) } else { relaunch(into: currentFolder, testDC: testDC) }
    }
}
/// Leaves for another account; a folder that never signed in goes, with its key.
func leave(for folder: AccountFolder) {
    guard AccountsDirectory.info(at: currentFolder) == nil, let encryption else { relaunch(into: folder.url); return }
    encryption.eraseAccount(currentFolder) { relaunch(into: folder.url) }
}
authFlow.host.cancelAdding = {
    // Adding an account was given up: its folder goes, unless it signed in once.
    guard let back = otherAccounts().first else { return }
    leave(for: back)
}
authFlow.host.switchTo = { name in
    guard let folder = otherAccounts().first(where: { $0.name == name }) else { return }
    leave(for: folder)
}
authFlow.host.pickPhoto = { done in
    FileChooser.open(title: strings("Login.New.Register.Select"), media: true) { paths in done(paths.first) }
}
authFlow.host.openURL = { url in
    guard url.hasPrefix("https://") || url.hasPrefix("http://") else { return }
    openExternal(url)
}
account.onAuthorizationState = { state in if fakeAuth == nil { authFlow.apply(state) } }
fakeAuth?.onState = { state in
    authFlow.apply(state)
    showAuth(state.type != "authorizationStateReady")
    if state.type == "authorizationStateReady" { print("alkugram: the scripted sign-in finished") }
}
var authScriptStarted = false
func startAuthScript() {
    guard let authScript, !authScriptStarted else { return }
    authScriptStarted = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { authScreen.run(script: authScript) }
}
account.onAuthState = { state in
    switch state {
    case .waitPhoneNumber:
        if let fakeAuth {
            if fakeAuth.state.type == "authorizationStateWaitTdlibParameters" { fakeAuth.start() }
            showAuth(true)
            startAuthScript()
        } else if let phone {
            account.submitPhone(phone)
        } else {
            showAuth(true)
            startAuthScript()
        }
    case .waitCode:
        if let code, fakeAuth == nil { account.submitCode(code) } else { showAuth(true) }
    case .waitRegistration, .waitPassword, .waitOtherDevice:
        showAuth(true)
    case .ready:
        guard fakeAuth == nil else { break }
        signedIn()
        showAuth(false)
        Task { @MainActor in
            await account.loadMainChats(count: 40)
            openRequested()
            loadFolders()
        }
    case .closed:
        if let pendingRelaunch { pendingRelaunch() } else if loggingOut { finishLogOut() }
    default:
        break
    }
}
// MARK: - End of sign-in and accounts --------------------------------------------------------------------------

// MARK: - Left column (ui-chatlist): the list's top bar with its search, the tab capsule and the tabs' pages, the
// archive, the compose menu. Everything here is wired by wrapping the handlers set above.
/// The main window; `onKey` sees each key press first and returns true to take it (Ctrl+K, Escape).
final class AppWindow: LoomLinuxWindow {
    var onKey: ((LoomInputEvent) -> Bool)?
    /// Sees a key press nothing took, before the focused view gets it (Composer+Host.swift).
    var onFreeKey: ((LoomInputEvent) -> Void)?
    /// Sees each pointer event first and returns true to take it (the divider between the list and the chat).
    var onDivider: ((LoomInputEvent) -> Bool)?
    /// mac5-polish: sees each pointer event first (the video viewer's panel hides at rest).
    var onPointer: ((LoomInputEvent) -> Void)?
    /// Where the last press was, in the window: a menu opens there.
    private(set) var pressed: CGPoint?
    /// Where the pointer last was (Recording+Host.swift).
    var pointer = CGPoint.zero
    /// The title bar's close button; true keeps the window (Tray+Host.swift).
    var onClose: (() -> Bool)?
    override func closeRequested() { if onClose?() != true { super.closeRequested() } }
    override func sendEvent(_ event: LoomInputEvent) {
        // Hit tests made now are the pointer's, not drag-and-drop's (ShellView.dropCatcher).
        ShellView.pointerEvents += 1
        defer { ShellView.pointerEvents -= 1 }
        // The passcode (Passcode+Host): this event may lock the window; locked, only the lock screen gets it.
        if let windowLock, windowLock.takes(event) { LoomTransaction.flush(); return }
        if let windowLock, windowLock.isLocked { super.sendEvent(event); return }
        if let onDivider, onDivider(event) { LoomTransaction.flush(); return }
        if event.type == .keyDown, let onKey, onKey(event) { LoomTransaction.flush(); return }
        if [.leftMouseDown, .rightMouseDown].contains(event.type) { pressed = event.locationInWindow }
        if event.type == .keyDown { onFreeKey?(event) } else { onPointer?(event) }
        super.sendEvent(event)
    }
}
let listTop = makeView("alkugram.chatlist.top")
// Computed: the language can change while the app runs (Settings ▸ Language).
var chatsTitle: String { strings("PeerList.Title.Chats", fallback: "Chats") }
var archiveTitle: String { strings("PeerList.Title.Archive", fallback: "Archived Chats") }
listTop.runtime.set("title", .string(chatsTitle))
listTop.runtime.set("placeholder", .string(searchPlaceholder))
shell.listTop = listTop
let tabBarView = makeView("main.tabbar")
let tabBarLayers = tabBarView.hostedLayers
tabBarView.hostedLayers = { tabBar.hostedLayer($0) ?? tabBarLayers?($0) }
shell.tabBar = tabBarView
_ = tabBarView.handle("tabs", tabBar.tabsEvent())
// Search: chatlist.search.loom over the list while the search is open.
let chatSearch = ChatSearch(account: account, avatars: avatars, strings: strings)
let searchView = makeView("chatlist.search")
shell.searchResults = searchView // wired in Search+Host.swift (mac6-search)
func closeSearch() {
    listTop.runtime.set("query", .string(""))
    chatSearch.close()
}
func setSearch(_ text: String) {
    listTop.runtime.set("query", .string(text))
    chatSearch.search(text)
}
listTop.onEmit = { name, args in
    switch name {
    case "query": chatSearch.search(args.first?.text ?? "")
    default: break
    }
}
shell.onListSize = { size in
    listTop.runtime.set("w", .num(Double(size.width)))
    searchView.runtime.set("viewportWidth", .num(Double(size.width)))
    searchView.runtime.set("viewportHeight", .num(Double(size.height) - 120))
    chatSearch.width = Double(size.width)
    _ = tabBarView.handle("layout", [.num(Double(size.width)), .num(Double(size.height)), .bool(false), .int(5)])
}
window.onKey = { event in
    // Escape ends the list's search, once nothing that lies over the window wanted it.
    if event.keyCode == 53, chatSearch.isActive {
        if listTop.focusedFieldId == "search" { window.makeFirstResponder(nil) }
        closeSearch()
        return true
    }
    return false
}
do {
    let changed = account.onChange
    account.onChange = { type in
        changed?(type)
        chatSearch.refresh()
    }
    let avatarsChanged = avatars.onChange
    avatars.onChange = {
        avatarsChanged?()
        chatSearch.refresh()
    }
}
// The other tabs' pages: the Mac's contacts, recent calls and settings documents. They
// compile against their own libraries and a theme that also draws the Settings section icons.
appTheme.generated["settingsRoot"] = { name in
    let key = String(name.split(separator: ":").last ?? "")
    switch key {
    case "headerNext": return appTheme.icons.image("next")
    case "alkugram": return appTheme.icons.image("icon.alkuGramSettings")
    case "notificationsDenied": return appTheme.icons.image("icon.settings.notificationsDenied")
    default:
        return appTheme.icons.image("icon.settings." + key) ?? settingsPaidIcon?(key)
            ?? (key.hasSuffix("Active") ? appTheme.icons.image("icon.settings." + key.dropLast(6)) : nil)
    }
}
let pageTheme = appTheme.loomTheme
let tabPages = TabPagesLibrary(account: account, avatars: avatars, strings: strings)
tabPages.loadsFromServer = !demo
let pageLibraries = Screens.declarations(["chatList", "contactsList", "navigate", "recentCalls", "settingsRoot", "settingsSearch", "tonFunding", "ui"])
chatList.install(into: pageLibraries)
tabPages.install(into: pageLibraries)
let settingsSearch = SettingsSearch(account: account, strings: strings, local: .shared)
settingsSearch.install(into: pageLibraries)
let pagesUI = SettingsUILibrary() // mac9-tail: a call's menu
pagesUI.install(into: pageLibraries)
var pageContext = context
pageContext.libraries = pageLibraries
func makePageView(_ name: String) -> LoomView {
    let document: Document
    do { document = try Screens.compile(name, libraries: pageLibraries) } catch { fail("\(name).loom: \(error)") }
    let view = LoomView(document: document, theme: pageTheme, environment: environment, frame: .zero, native: pageContext, trust: .app)
    view.hostedLayers = { customEmoji.hostedLayer($0) } // mac8-rest: the marks beside names
    view.install(libraries: pageLibraries)
    if let background = document.meta["background"]?.asString { view.backgroundToken = background }
    return view
}
let contactsView = makePageView("contacts.list")
tabPages.contactsHandler = { name, args in _ = contactsView.handle(name, args) }
tabPages.onOpen = { id in
    tabPages.chatOpened(id)
    openChat(id)
}
tabPages.onUnbuilt = { NotHere.tell($0) }
let callsView = makePageView("calls.recent")
let settingsView = makePageView("settings.root")
settingsView.hostedLayers = { customEmoji.hostedLayer($0) } // mac5-design: the header's emoji status
shell.pages = ["contacts": (contactsView, false), "calls": (callsView, true), "settings": (settingsView, true)] // "news": News+Host.swift
var contactsTitle: String { strings("Contacts.ContacsSeparator", fallback: "Contacts") }
tabBar.onTabs = { args in _ = tabBarView.handle("tabs", args) }
tabBar.onSelect = { key in
    if chatSearch.isActive { closeSearch() }
    shell.page = key
    contactsView.runtime.set("visible", .bool(key == "contacts"))
    listTop.runtime.set("title", .string(key == "contacts" ? contactsTitle : chatsTitle))
    listTop.runtime.set("compose", .bool(key == "chats" || key == "contacts"))
    updateListButton()
}
do {
    let changed = account.onChange
    account.onChange = { type in
        changed?(type)
        if ["updateUser", "updateUserStatus", "updateOption", "updateNewChat", "updateChatTitle", "updateChatPhoto"].contains(type) { tabPages.setNeedsUpdate() }
    }
    let avatarsChanged = avatars.onChange
    avatars.onChange = {
        avatarsChanged?()
        tabPages.setNeedsUpdate()
    }
}
// `--tab contacts|calls|chats|news|settings` starts on that tab (for screenshots).
if let tab = option("--tab") { tabBar.select(tab) }
// Invented data goes straight into the store, past onChange: draw the pages again once it is in.
if demo { DispatchQueue.main.async { tabPages.setNeedsUpdate() } }
// The archive: an Archived Chats row heads the main list while there are archived chats; it opens chatListArchive
// in the list with a back button in the top bar (Escape goes back too).
var listBeforeArchive: ChatListKind = .main
func showArchive(_ shown: Bool) {
    if shown {
        guard chatList.list != .archive else { return }
        listBeforeArchive = chatList.list
        chatList.list = .archive
    } else {
        guard chatList.list == .archive else { return }
        chatList.list = listBeforeArchive
    }
    listTop.runtime.set("title", .string(shown ? archiveTitle : chatsTitle))
    listTop.runtime.set("back", .string(shown ? strings("ChatList.Archive.Back", fallback: "Chats") : ""))
    updateListButton()
}
chatList.onArchive = { showArchive(true) }
do {
    let selectFolder = folders.onSelect
    folders.onSelect = { kind in showArchive(false); selectFolder?(kind) }
    let selectSidebar = sidebar.onSelect
    sidebar.onSelect = { kind in showArchive(false); selectSidebar?(kind) }
    let authChanged = account.onAuthState
    account.onAuthState = { state in
        authChanged?(state)
        // A little of the archive, for its row (a read).
        if state == .ready { Task { @MainActor in await account.loadChats(.archive, count: 20) } }
    }
}
// The compose menu (PeersListController's: New Story, New Group, New Secret Chat, New Channel); the items only log
// for now.
let menuView = makeView("alkugram.menu")
func showCompose() {
    // mac4-desktop: a native menu (MenuOverlay), with the Mac's icons; `alkugram.menu` stays for windows without popups.
    let items = (hiddenSpace?.isOpen == true ? [MenuItem("hideChats", "HiddenChats.Widget.AddChats", "Add Chats", icon: "menu_hide"), .separator] : []) + [
        MenuItem("story", "PeersList.Controller.NewStory", "New Story", icon: "menu_stories"),
        MenuItem("group", "Compose.Popover.NewGroup", "New Group", icon: "menu_create_group"),
        MenuItem("secret", "Compose.Popover.NewSecretChat", "New Secret Chat", icon: "menu_lock"),
        MenuItem("channel", "Compose.Popover.NewChannel", "New Channel", icon: "menu_channel"),
    ]
    // Under the compose button, its right edge on the button's (14 from the list's right edge).
    let point = CGPoint(x: Double(shell.listX + shell.listWidth) - 14, y: 44)
    if nativeMenus.enabled {
        menu.open(items, at: point, alignRight: true, in: shell.bounds.size, title: { strings($0.key, fallback: $0.fallback) }) { picked in
            if picked == "hideChats" { hiddenSpace?.addChats() } else { composeHost?.start(picked) }
        }
        if menu.isNative { return }
        menu.close()
    }
    let width = 200.0
    menuView.runtime.set("items", .list(items.map { .record(["id": .string($0.id), "title": .string(strings($0.key))]) }))
    menuView.runtime.set("width", .num(width))
    menuView.runtime.set("x", .num(Double(point.x) - width))
    menuView.runtime.set("y", .num(Double(point.y)))
    menuView.runtime.set("hovered", .string(""))
    shell.overlay = menuView
}
menuView.onEmit = { name, args in
    if name == "pick", args.first?.text == "hideChats" { hiddenSpace?.addChats() } else if name == "pick" { composeHost?.start(args.first?.text ?? "") }
    shell.overlay = nil
}
do {
    let topEmit = listTop.onEmit
    listTop.onEmit = { name, args in
        switch name {
        case "compose":
            if chatList.list == .archive, shell.page == "chats" { showArchiveOptions() } else if shell.page == "contacts" { contactsHost?.listMenu(at: CGPoint(x: Double(shell.listX + shell.listWidth) - 44, y: 44)) } else { showCompose() }
        case "back": showArchive(false)
        default: topEmit?(name, args)
        }
    }
    let key = window.onKey
    window.onKey = { event in
        if event.keyCode == 53, shell.overlay != nil { shell.overlay = nil; return true }
        if key?(event) == true { return true }
        // What is open beside the list goes first (MajorNavigationController is asked before the list's navigation).
        if event.keyCode == 53, navigator.state.top == nil, chatList.list == .archive, listTop.focusedFieldId != "search" { showArchive(false); return true }
        return false
    }
}
// `--archive` starts in the archive; `--compose` with the compose menu open (for screenshots). With --demo,
// `--demo-archive` moves two invented chats to the archive so the row shows.
let startsInArchive = flag("--archive")
let startsWithCompose = flag("--compose")
let demoArchive = flag("--demo-archive")
DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 0.1 : 6)) {
    if demo && demoArchive {
        for id in account.store.mainList.suffix(2) {
            account.store.apply(TDObject(["@type": "updateChatPosition", "chat_id": id,
                                          "position": ["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": "0", "is_pinned": false]]))
            account.store.apply(TDObject(["@type": "updateChatPosition", "chat_id": id,
                                          "position": ["@type": "chatPosition", "list": ["@type": "chatListArchive"], "order": "\(id)", "is_pinned": false]]))
        }
        chatList.setNeedsUpdate()
    }
    if startsInArchive { showArchive(true) }
    if startsWithCompose { showCompose() }
}
// MARK: - End of left column (ui-chatlist)

// MARK: - Settings pages (branch mac2-settings): a Settings row opens the Mac's page for it in the right column, with
// a navigation bar and back button; Appearance and Language switch the theme and the language live and save them in
// ~/.config/AlkuGram/settings.json (demo mode keeps its own file in its temporary directory).
//   --settings <row id>          opens that Settings page (appearance, privacy, notifications, data, sessions, …)
//   --settings-page <category>   then one of AlkuGram's categories (with --settings alkugram)
if demo { LocalSettings.shared = LocalSettings(url: URL(fileURLWithPath: directory).appendingPathComponent("settings.json")) }
let localSettings = LocalSettings.shared
// A switch in AlkuGram's settings section redraws the chat and the list at once.
localSettings.onChange = { key in
    guard key.hasPrefix("alkugram.") else { return }
    history.setNeedsUpdate(); chatList.setNeedsUpdate()
}
var currentPalette = palette
/// The open chat's own theme (ChatThemes+Host.swift).
var chatLook: ChatThemes.Look?
// Before a saved theme is applied: updateWallpaper reads them.
var wallpaperPaths: [Int64: String] = [:]
var wallpaperRequested: Set<Int64> = []
var wallpaperOverride: ChatBackground?
let settingsImages = SettingsImages(palette: palette, scale: scale)
appTheme.generated["theme"] = { settingsImages.image($0) }
appTheme.generated["settings"] = { settingsImages.image($0) }
let settingsLibrary = SettingsLibrary(account: account, avatars: avatars, strings: strings, settings: localSettings)
settingsLibrary.loadsFromServer = !demo
settingsLibrary.themeName = palette.name
// Where the folders sit is this device's choice (Settings ▸ Chat Folders ▸ Tabs); --folders tabs overrides it.
if !CommandLine.arguments.contains("--folders"), localSettings.string("folders.position") == "top" { usesSidebar = false }
settingsLibrary.foldersOnLeft = usesSidebar
settingsLibrary.onFoldersOnLeft = { left in
    usesSidebar = left
    localSettings.set("folders.position", left ? "left" : "top")
    let shown = shell.showsSidebar
    shell.showsSidebar = usesSidebar && folders.hasFolders
    // The window grows by the folders' column and gives it back, so that the chat keeps its width.
    if shown != shell.showsSidebar, !FullScreen.fillsScreen {
        let size = window.contentSize
        window.setContentSize(CGSize(width: max(shell.minimumSize.width, size.width + (shown ? -1 : 1) * shell.sidebarWidth), height: size.height))
    }
    folders.update()
    sidebar.update()
}
settingsLibrary.onUnbuilt = { what in
    if what.hasPrefix("navigate.premium") || what.hasPrefix("premium ") { openPremiumPage(); return }
    NotHere.tell(what)
}
let settingsLibraries = Screens.declarations(SettingsPages.libraries)
settingsLibrary.install(into: settingsLibraries)
var settingsContext = context
settingsContext.libraries = settingsLibraries
let settingsBar = makeView("alkugram.settings.bar")
settingsBar.runtime.set("back", .string(strings("Navigation.back", fallback: "Back")))
let settingsDetail = SettingsDetailView(bar: settingsBar)
settingsDetail.localize = { strings($0) }
/// Gives a page's view what it draws of the host's (animations, chat previews).
var prepareSettingsPage: ((LoomView) -> Void)?
func pushSettingsPage(_ name: String, title: String? = nil, state: [String: Value] = [:]) {
    let document: Document
    do { document = try Screens.compile(name, libraries: settingsLibraries) } catch {
        FileHandle.standardError.write(Data("alkugram: \(name).loom: \(error)\n".utf8))
        return
    }
    let view = LoomView(document: document, theme: appTheme.loomTheme, environment: environment, frame: .zero, native: settingsContext, images: customEmoji.images, trust: .app)
    view.hostedLayers = { customEmoji.hostedLayer($0) }
    for (key, value) in state { view.runtime.set(key, value) }
    view.install(libraries: settingsLibraries)
    if let background = document.meta["background"]?.asString { view.backgroundToken = background }
    prepareSettingsPage?(view)
    let key = title.flatMap { $0.isEmpty ? nil : $0 } ?? document.title ?? ""
    settingsDetail.push(view, title: strings(key), key: key, name: name, managed: SettingsPages.isManaged(name))
}
func closeSettings() { navigator.leaveSettings() }
/// Closes the top page; the bar's back button and Escape ask the page first (`settingsDetail.handlesBack`).
func settingsBack() {
    // A page of someone else's (New Channel, the news reader) in the chat's place.
    if let detail = shell.detail, detail !== settingsDetail, detail !== profileColumn, detail !== navigator.over { shell.detail = nil } else { navigator.back() }
}
@discardableResult
func openSettings(_ id: String, state: [String: Value] = [:]) -> Bool {
    if settingsLibrary.openRow(id) { return true } // a row that opens a window
    if id == "stories", let ownProfile { MainActor.assumeIsolated { ownProfile.open() }; return true }
    guard let page = SettingsPages.page(id) else { return false }
    settingsDetail.clear()
    pushSettingsPage(page.document, title: page.title, state: state)
    navigator.openSettings(page.screen)
    return true
}
tabPages.onSettingsOpen = { id in openSettings(id) }
settingsLibrary.onPush = { document, title, state in pushSettingsPage(document, title: title, state: state) }
settingsLibrary.onReplaceFlow = { settingsDetail.removeBelowTop(named: $0) }
settingsDetail.onClear = { settingsLibrary.forgetPasswords() }
settingsBar.onEmit = { name, args in
    if settingsDetail.handleBar(name, args) { return }
    if name == "back", !settingsDetail.handlesBack() { settingsBack() }
}
do {
    // Another tab, or a chat opened from Contacts, puts the chat back in the right column.
    let select = tabBar.onSelect
    tabBar.onSelect = { key in
        if key != "settings" { closeSettings() }
        select?(key)
    }
    let opened = tabPages.onOpen
    tabPages.onOpen = { id in closeSettings(); opened?(id) }
    let key = window.onKey
    window.onKey = { event in
        if key?(event) == true { return true }
        if event.keyCode == 53, shell.detail != nil, shell.overlay == nil {
            if shell.detail !== settingsDetail || !settingsDetail.handlesBack() { settingsBack() }
            return true
        }
        return false
    }
    let changed = account.onChange
    account.onChange = { type in
        changed?(type)
        if ["updateUser", "updateOption", "updateChatFolders", "updateScopeNotificationSettings"].contains(type) { settingsLibrary.setNeedsUpdate() }
    }
}
/// The windows' views that are not in the window's tree now (the sign-in screen, the compose menu).
/// Views that are in the window only while something shows them.
var looseLoomViews: () -> [LoomView] = { [] }
func allLoomViews() -> [LoomView] {
    var views = looseLoomViews()
    for root in [shell as LoomCoreView, authView, menuView, settingsDetail] { views += LiveRestyle.loomViews(in: root) }
    // The panel's pages are in the window only while their tab shows.
    views += [entertainmentSidebar, entertainmentPanel] + Array(entertainmentPages.values)
    var seen = Set<ObjectIdentifier>()
    return views.filter { seen.insert(ObjectIdentifier($0)).inserted }
}
/// Set once `app` is made: a saved theme is applied before that, and what is made later starts with it.
var appStands = false
/// Re-colours the whole window with another palette, as the Mac does when the theme changes.
func applyTheme(_ name: String) {
    // With the accent picked for it, and without bubbles when they are off (AppearanceSettings).
    guard let next = settingsLibrary.appearance.palette(name) else { return }
    currentPalette = next
    appTheme.setPalette(next)
    MacGlass.isDark = next.isDark
    FullScreen.setDark(next.isDark)
    avatars.setPalette(next)
    tabBar.setPalette(next)
    sidebar.setPalette(next)
    folders.setPalette(next)
    wallpaper.setPalette(next)
    history.setPalette(next)
    settingsImages.setPalette(next)
    settingsLibrary.themeName = name // the wallpaper is the theme's
    updateWallpaper(); paintWallpaper(); showWallpaper()
    // What main.swift worked out from the palette at start: the shell's fills, the glass tints, the search field.
    inputView.runtime.set("fs", .double(ChatFont.size))
    let colors = [next["border"].hex, next["background"].hex, next["chatBackground"].hex]
    for (view, color) in zip(backdrops, colors) { view.runtime.set("color", .string(color)) }
    let b = next["background"], t = next["text"]
    let tint = Value.list([.double(b.r), .double(b.g), .double(b.b), .double(0.4)])
    // Two are made further down, after a saved theme is applied: they take their tint from it there.
    for view in [inputView, headerView, downView, emptyView, selectionView] + (appStands ? [listUpView, navigateView] : []) { view.runtime.set("tint", tint) }
    func mix(_ f: Double) -> Value { .list([.double(b.r + (t.r - b.r) * f), .double(b.g + (t.g - b.g) * f), .double(b.b + (t.b - b.b) * f), .double(0.92)]) }
    let dark = 0.2126 * b.r + 0.7152 * b.g + 0.0722 * b.b < 0.5
    appMenuView.runtime.set("tint", mix(dark ? 0.17 : 0.02))
    appMenuView.runtime.set("tintBar", mix(dark ? 0.1 : 0.02))
    customEmoji.setPalette(next)
    entertainment.setPalette(next)
    emptyTips.monochrome = next.isMonochrome
    emptyTips.update()
    let theme = appTheme.loomTheme
    for view in allLoomViews() { LiveRestyle.apply(theme, to: view) }
    showWallpaper()
    _ = tabBarView.handle("tabs", tabBar.tabsEvent())
    chatList.setNeedsUpdate()
    folders.update()
    sidebar.update()
    pane.update()
    tabPages.setNeedsUpdate()
    settingsLibrary.setNeedsUpdate()
    if appStands { listActions.palette = next; app.themeChanged() }
}
/// Switches the language live: the host's own texts are set again and every document is drawn again.
func applyLanguage(_ code: String) {
    strings.setLanguage(code)
    listTop.runtime.set("title", .string(chatList.list == .archive ? archiveTitle : tabBar.selectedKey == "contacts" ? contactsTitle : chatsTitle))
    listTop.runtime.set("placeholder", .string(searchPlaceholder))
    settingsBar.runtime.set("back", .string(strings("Navigation.back", fallback: "Back")))
    settingsDetail.retitle { strings($0) }
    _ = tabBarView.handle("tabs", tabBar.tabsEvent())
    sidebar.setPalette(currentPalette)
    for view in allLoomViews() { LiveRestyle.relocalize(view) }
    chatList.setNeedsUpdate()
    history.setNeedsUpdate()
    folders.update()
    sidebar.update()
    pane.update()
    tabPages.setNeedsUpdate()
    if appStands { connecting.publish() } // mac6-reading; made further down, in the language that is set by then
    settingsLibrary.setNeedsUpdate()
}
settingsLibrary.onTheme = { name in
    fadeTheme { applyTheme(name) } // ThemeFade+Host.swift
}
settingsLibrary.onLanguage = { code in
    applyLanguage(code)
    localSettings.set("language", code)
}
// The saved theme and language, unless the command line (--theme) or ALKUGRAM_LANG names one.
settingsLibrary.appearance.apply()
do {
    let saved = CommandLine.arguments.contains("--theme") ? palette.name : localSettings.string("theme") ?? palette.name
    if let wanted = settingsLibrary.appearance.palette(saved), saved != palette.name || wanted.accent != palette.accent || !wanted.bubbled
        || wanted.outgoingBubble != palette.outgoingBubble { applyTheme(saved) }
}
if ProcessInfo.processInfo.environment["ALKUGRAM_LANG"] == nil, let saved = localSettings.string("language"), saved != strings.packId {
    if let pack = LanguagePack.load(saved, in: localSettings.url.deletingLastPathComponent()) {
        strings.use(pack)
        applyLanguage(saved)
    } else if Strings.available.contains(saved) { applyLanguage(saved) }
}
//   --settings-event <name>:<arg>  then sends the page that event, as a click would (open:nightAccent picks a theme)
//   --settings-language <code>     then switches the language as Settings ▸ Language does
//   --settings-close               then closes the page (the chat shows again)
if let id = option("--settings") {
    let category = option("--settings-page")
    let event = option("--settings-event")?.split(separator: ":", maxSplits: 1).map(String.init)
    let language = option("--settings-language")
    let closesSettings = flag("--settings-close")
    DispatchQueue.main.asyncAfter(deadline: .now() + (option("--settings-at").flatMap(Double.init) ?? (demo ? 0.3 : max(1, after - 4)))) {
        tabBar.select("settings")
        openSettings(id)
        if let category { _ = settingsDetail.top?.handle("open", [.string(category)]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if let event, event.count == 2 { _ = settingsDetail.top?.handle(event[0], [.string(event[1])]) }
            if let language { settingsLibrary.changeLanguage(language) }
            if closesSettings { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { closeSettings() } }
        }
    }
}
// MARK: - End of settings pages
// MARK: - Accounts in Settings (branch mac4-login): the other accounts' rows and Add Account (settings.root.loom), a
// row's menu (Open In Window, Remove Account), Log Out (Edit Profile), and the Settings tab's account switcher (its
// right-click menu), as Telegram for macOS has them. Dialogs are alkugram.auth.dialog.loom over the window.
//   --account-script "settings,menu:<folder>,tabmenu,logout,pick:<id>,add,switch:<folder>"   drives them (shots)
let accountsDialog = makeView("alkugram.auth.dialog")
var accountsDialogPick: ((String?) -> Void)?
func showAccountsDialog(_ fields: [String: Value], pick: @escaping (String?) -> Void) {
    if fields["kind"]?.asString == "alert" {
        let buttons = (fields["buttons"]?.asList ?? []).enumerated().compactMap { index, value -> ModalHost.Button? in
            guard case let .record(b) = value else { return nil }
            return .init(b["id"]?.asString ?? "", b["title"]?.asString ?? "", b["red"]?.isTruthy == true ? .red : index == 0 ? .accent : .plain)
        }
        app.modals.openAlert(title: fields["title"]?.asString ?? "", text: fields["text"]?.asString ?? "", buttons: buttons) { id, _ in pick(id) }
        return
    }
    var record: [String: Value] = ["open": .bool(true), "kind": .string(""), "title": .string(""), "text": .string(""), "buttons": .list([]), "items": .list([])]
    for (key, value) in fields { record[key] = value }
    accountsDialogPick = pick
    accountsDialog.runtime.set("w", .double(Double(window.contentSize.width)))
    accountsDialog.runtime.set("h", .double(Double(window.contentSize.height)))
    accountsDialog.runtime.set("hovered", .string(""))
    accountsDialog.runtime.set("d", .record(record))
    shell.overlay = accountsDialog
}
func pickAccountsDialog(_ id: String?) {
    if accountsDialogPick == nil, let alert = app.modals.top { // an alert (the command line's pick)
        if let id { alert.view.handle("pick", [.string(id)]) } else { alert.finish(nil) }
        return
    }
    let pick = accountsDialogPick
    accountsDialogPick = nil
    shell.overlay = nil
    pick?(id)
}
accountsDialog.onEmit = { name, args in pickAccountsDialog(name == "pick" ? args.first?.text : nil) }
func alertButtons(_ buttons: [(String, String, Bool)]) -> Value {
    .list(buttons.map { .record(["id": .string($0.0), "title": .string($0.1), "red": .bool($0.2)]) })
}
/// A row of settings.root.loom's accounts (SettingsRootLoomLibrary.accountRecord) for another account's folder.
func accountRecord(_ folder: AccountFolder) -> Value {
    let info = folder.info
    let avatar: String
    if let path = info?.photoPath, FileManager.default.fileExists(atPath: path) {
        avatar = "avatar:photo:28:\(path)"
    } else {
        let initials = [info?.firstName, info?.lastName].compactMap { $0?.first.map { String($0).uppercased() } }.joined()
        avatar = "avatar:letters:28:\(info?.accentColorId ?? ((info?.userId ?? 0) % 7)):\(initials.isEmpty ? "?" : initials)"
    }
    var user: [String: Value] = ["phone": .string(info?.phone ?? "")]
    if let first = info?.firstName, !first.isEmpty { user["firstName"] = .string(first) }
    if let last = info?.lastName, !last.isEmpty { user["lastName"] = .string(last) }
    let marks = PeerMarks.other(info, info?.testDC == testDC ? account.store : nil)
    return .record(["id": .string(folder.name), "avatar": .string(avatar), "testing": .bool(info?.testDC ?? false),
                    "scam": .bool(marks.isScam), "fake": .bool(marks.isFake), "verified": .bool(marks.isVerified), "verificationIcon": .bool(false),
                    "mark": .string(marks.mark), "markWidth": .int(marks.width), "unread": .int(0), "user": .record(user), "title": .string(info?.title ?? folder.name)])
}
/// InAppSettings.normalAccountsLimit: three accounts, one more when one of them has Premium.
func accountLimit() -> Int {
    let premium = (account.store.myId.flatMap { account.store.users[$0]?.isPremium } ?? false) || otherAccounts().contains { $0.info?.isPremium == true }
    return premium ? 4 : 3
}
tabPages.accountFields = {
    let others = otherAccounts()
    return ["accounts": .list(others.map(accountRecord)), "currentAccount": .null,
            "addAccountCount": others.count + 1 < 4 ? .int(others.count + 1) : .null]
}
onAccountsChanged = { tabPages.setNeedsUpdate() }
/// Settings ▸ Add Account: a new folder, and the app starts again there on the sign-in (on the same servers).
func addAccount() {
    let count = otherAccounts().count + 1
    guard count < accountLimit() else {
        showAccountsDialog(["kind": .string("alert"), "title": .string(strings("AccountSettings.Premium")),
                            "text": .string(strings("Premium.Limit.Accounts.Info").replacingOccurrences(of: "%@", with: "\(count)")),
                            "buttons": alertButtons([("ok", strings("Alert.LearnMore"), false), ("cancel", strings("Modal.Cancel"), false)])]) { if $0 == "ok" { openPremiumPage() } }
        return
    }
    relaunch(into: accountsDirectory.newFolder(), testDC: testDC)
}
func switchAccount(_ name: String) {
    guard let folder = otherAccounts().first(where: { $0.name == name }) else { return }
    relaunch(into: folder.url)
}
/// Open In Window: another AlkuGram process on that account's folder.
func openAccountWindow(_ folder: AccountFolder) {
    if let otherListeners, otherListeners.listeners[folder.name] != nil {
        otherListeners.stop(folder.name, forGood: true) { openAccountWindow(folder) }
        return
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/proc/self/exe")
    process.arguments = ["--dir", folder.url.path] + (folder.info?.testDC == true ? ["--test-dc"] : []) + ["--theme", themeName]
    try? process.run()
}
/// Remove Account (an account row's menu): signs that account out on its own TDLib client, then removes its folder.
var removingAccounts: [Account] = []
/// `erases`: when its key cannot be had, it goes from this computer without asking again.
func logOutOtherAccount(_ folder: AccountFolder, erases: Bool = false) {
    guard let info = folder.info, folder.url.standardizedFileURL.path != currentFolder.path else { return }
    if let otherListeners, otherListeners.listeners[folder.name] != nil {
        otherListeners.stop(folder.name, forGood: true) { logOutOtherAccount(folder, erases: erases) }
        return
    }
    let other = Account(config: AccountConfig(directory: folder.url, testDC: info.testDC,
                                              credentials: info.testDC ? .tdlibSampleForTestDC : (ApiCredentials.user() ?? credentials)))
    followWebProxies(other)
    removingAccounts.append(other)
    other.onAuthState = { [weak other] state in
        guard let other else { return }
        switch state {
        case .ready: other.logOut()
        case .waitPhoneNumber, .waitCode, .waitPassword, .waitRegistration, .waitOtherDevice: other.close() // signed out already
        case .closed: encryption?.eraseAccount(folder.url) { gone() }
        default: break
        }
    }
    func gone() {
        removingAccounts.removeAll { $0 === other }
        authFlow.otherAccounts = otherAccounts()
        onAccountsChanged?()
    }
    /// Its data cannot be opened, so Telegram cannot be told.
    func locked() {
        if erases { encryption?.eraseAccount(folder.url) { gone() }; return }
        removingAccounts.removeAll { $0 === other }
        showAccountsDialog(["kind": .string("alert"), "title": .string(strings("AlkuGram.Key.ResetTitle")), "text": .string(strings("AlkuGram.Key.ResetText")),
                            "buttons": alertButtons([("ok", strings("AlkuGram.Key.ResetOK"), true), ("cancel", strings("Modal.Cancel"), false)])]) { pick in
            if pick == "ok" { encryption?.eraseAccount(folder.url) { gone() } }
        }
    }
    other.onDatabase = { key in if key == nil { locked() } }
    Task { @MainActor in
        do { if let keys = encryption?.keys { other.databaseKeys = try await keys.candidates(folder.url, prompt: true) } } catch { locked(); return }
        other.start()
    }
}
func showAccountMenu(_ name: String) {
    guard let folder = otherAccounts().first(where: { $0.name == name }) else { return }
    let items: [Value] = [("open", strings("Account.OpenInWindow")), ("remove", strings("AccountSettings.DeleteAccount"))]
        .map { .record(["id": .string($0.0), "title": .string($0.1)]) }
    showAccountsDialog(["kind": .string("menu"), "items": .list(items)]) { id in
        if id == "open" { openAccountWindow(folder) }
        if id == "remove" {
            showAccountsDialog(["kind": .string("alert"), "title": .string(folder.info?.title ?? name),
                                "text": .string(strings("Account.Confirm.LogoutText")),
                                "buttons": alertButtons([("ok", strings("AccountSettings.Logout"), true), ("cancel", strings("Modal.Cancel"), false)])]) { pick in
                if pick == "ok" { logOutOtherAccount(folder) }
            }
        }
    }
}
/// Log Out of this account (Edit Profile ▸ Log Out), after the Mac's confirmation.
func confirmLogOut() {
    showAccountsDialog(["kind": .string("alert"), "title": .string(strings("Account.Confirm.Logout")),
                        "text": .string(strings("Account.Confirm.LogoutText")),
                        "buttons": alertButtons([("ok", strings("AccountSettings.Logout"), true), ("cancel", strings("Modal.Cancel"), false)])]) { pick in
        guard pick == "ok", !demo else { return }
        loggingOut = true
        account.logOut()
    }
}
/// The Settings tab's right-click menu: the other accounts, then Add Account.
func showAccountSwitcher() {
    var items: [Value] = otherAccounts().map { .record(["id": .string("account:" + $0.name), "title": .string($0.info?.title ?? $0.name)]) }
    if otherAccounts().count + 1 < 4 { items.append(.record(["id": .string("add"), "title": .string(strings("AccountSettings.AddAccount"))])) }
    if let windowLock, windowLock.store.isSet { items.append(.record(["id": .string("lock"), "title": .string(strings("AlkuGram.Passcode.Lock"))])) }
    showAccountsDialog(["kind": .string("menu"), "items": .list(items)]) { id in
        guard let id else { return }
        if id == "lock" { windowLock?.lock() } else if id == "add" { addAccount() } else if id.hasPrefix("account:") { switchAccount(String(id.dropFirst("account:".count))) }
    }
}
do {
    let settingsOpen = tabPages.onSettingsOpen
    tabPages.onSettingsOpen = { id in
        if id == "addAccount" { addAccount(); return true }
        if id.hasPrefix("account:") { switchAccount(String(id.dropFirst("account:".count))); return true }
        return settingsOpen?(id) ?? false
    }
    tabPages.onSettingsMenu = { id in
        guard id.hasPrefix("account:") else { return false }
        showAccountMenu(String(id.dropFirst("account:".count)))
        return true
    }
    settingsLibrary.onPremium = { openPremiumPage() }
    settingsLibrary.canAddAccount = { otherAccounts().count + 1 < accountLimit() }
    settingsLibrary.onAddAccount = { addAccount() }
    settingsLibrary.onLogOut = { confirmLogOut() }
    let tabBarEmit = tabBarView.onEmit
    tabBarView.onEmit = { name, args in
        if name == "longHoverTab", args.first?.text == "settings" { showAccountSwitcher(); return }
        tabBarEmit?(name, args)
    }
}
if let script = option("--account-script") {
    func step(_ commands: [String]) {
        guard let command = commands.first else { return }
        let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""
        print("alkugram: account step \(command)")
        switch parts[0] {
        case "settings": tabBar.select("settings")
        case "menu": showAccountMenu(argument)
        case "tabmenu": showAccountSwitcher()
        case "logout": confirmLogOut()
        case "pick": pickAccountsDialog(argument)
        case "add": addAccount()
        case "switch": switchAccount(argument)
        default: break
        }
        LoomTransaction.flush()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { step(Array(commands.dropFirst())) }
    }
    let commands = script.split(separator: ",").map(String.init)
    DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 1 : 5)) { step(commands) }
}
// MARK: - End of accounts in Settings -----------------------------------------------------------------------------

// MARK: - Chat header (branch mac-header): the online count, the pinned message and the video chat follow TDLib.
do {
    let changed = account.onChange
    account.onChange = { type in
        changed?(type)
        switch type {
        case "updateChatOnlineMemberCount", "updateSupergroup", "updateBasicGroup", "updateUserStatus", "updateSupergroupFullInfo":
            pane.update()
        case "updateChatVideoChat": pane.loadCall(); pane.update(); layoutChatActions()
        default: break
        }
    }
}
if demo { DemoHeader.install(store: account.store, pane: pane) }

// MARK: - Message interactions (branch mac2-interact): links, mentions, hashtags, spoilers, the reply block and the
// comments row in the history (HistoryClicks finds what is under the pointer; ChatHistoryInteract.swift).
//   --click <message id|last|any>[:<kind>]  click a message's link/reply/comments/spoiler/mention/hashtag (for shots)
//   --thread <post id|last>  open a channel post's comments
historyView.pointerCursor = { point in historyClicks.cursor(in: historyView, at: point) ?? textSelector.cursor(in: historyView, at: point) }
historyClicks.target = { key, point in history.target(row: key, at: point) }
historyClicks.rows = { history.rowsWithHits }
var focusNonce = 0
/// The Mac's focus flash on a message's rows.
func flashMessage(_ id: Int64, quote: HistoryMessage.ReplyQuote? = nil) {
    let lit = quote.map { history.quoteStates(id, $0.text.text, near: $0.position) } ?? [:]
    showQuote(lit)
    focusNonce += 1
    let nonce = focusNonce
    var ix: [String: Value] = [:]
    for key in history.rows(forMessage: id) { ix["\(key)"] = history.focusRecord(nonce: nonce) }
    var states = RowStates.fields(ix)
    if !lit.isEmpty { for key in states.keys { states[key]?["fb"] = .bool(true) } } // under the quote's own light
    rowStates.set("focus", states)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
        if focusNonce == nonce { rowStates.set("focus", [:]) }
    }
}
/// Scrolls to a message and flashes it, loading the history around it first when it is not loaded (a read:
/// getChatHistory from the message).
func revealMessage(_ id: Int64, quote: HistoryMessage.ReplyQuote? = nil) {
    navigator.uncoverChat() // a profile over the chat
    guard let chatId = history.chatId else { return }
    stopOpeningAtUnread() // mac6-reading
    func show() {
        guard let key = history.rows(forMessage: id).first ?? history.rowKey(forMessage: id) else {
            print("alkugram: message \(id) is not in the history"); return
        }
        // Its middle in the middle of what the panels leave of the list (TableScrollState.center); taller ones by their top.
        let room = shell.chatFrame.height - history.topInset - history.bottomInset
        scrollHistory(toRow: key, offset: history.topInset + max(0, (room - historyMotion.height(of: key)) / 2), animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + (Motion.allowed ? 0.35 : 0.15)) { flashMessage(id, quote: quote) }
        print("alkugram: revealed message \(id)")
    }
    if topics.pager != nil { revealInTopic(id, show: show); return } // mac7-topics
    if history.pager.shows(chatId, id), account.history.messages(chatId).contains(where: { $0.id == id }) {
        show()
        return
    }
    Task { @MainActor in
        // mac6-reading: the messages around it, without a hole to the newest ones
        await history.pager.jump(chatId, to: id)
        history.setNeedsUpdate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { if history.chatId == chatId { show() } }
    }
}
/// Opens a web address with the desktop's handler (printed instead in headless shots).
func openExternal(_ url: String) {
    // Telegram's own links never go out: the desktop could hand them back to this app (mac6-search).
    guard let url = LinkAction.external(url) else { print("alkugram: not opened outside"); return }
    if shot != nil || demo { print("alkugram: open \(url)"); return }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["xdg-open", url]
    // No browser, or none that takes it: said, or the link looks dead.
    process.terminationHandler = { process in
        guard process.terminationStatus != 0 else { return }
        DispatchQueue.main.async { app.modals.toast(app.strings("AlkuGram.Link.NotOpened", fallback: "No program could open this link.")) }
    }
    do { try process.run() } catch { FileHandle.standardError.write(Data("alkugram: xdg-open: \(error)\n".utf8)) }
}
/// Mentions and links go through LinkOpener (branch mac6-search, Links+Host.swift).
func openUsername(_ name: String, message: Int64? = nil) { linkOpener?.openUsername(name, message: message) }
func openLink(_ url: String) { linkOpener?.open(url) }
/// A channel post's comments, or a message's replies: TopicNavigator (branch mac7-topics, Topics+Host.swift).
func openComments(_ postId: Int64) {
    if let chat = history.chatId { topics.openThread(chat: chat, message: postId) }
}
/// A click on a sender's photo or name ("peer:<id>"): opens the profile (set by the profiles block, branch mac3-profile).
var historyPeerClick: ((Int64) -> Void)?
/// Copies and says so, as the Mac does wherever a press only copies.
func copyTelling(_ text: String) {
    actions.copy(text)
    app.modals.toast(app.strings("Share.Link.Copied", fallback: "Copied to Clipboard"))
}
/// What a click on a history target does (HistoryHit's targets).
func performHistoryTarget(_ target: String) {
    print("alkugram: click \(target)")
    let parts = target.split(separator: ":", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { return }
    let value = parts[1]
    switch parts[0] {
    case "url": openLink(value)
    case "calendar": if let day = Double(value) { searchHost?.openCalendar(Date(timeIntervalSince1970: day)) } // mac8-rest
    case "instant": // mac7-extras
        let ids = value.split(separator: ":").compactMap { Int64($0) }
        if ids.count == 2, let preview = account.history.messages(ids[0]).first(where: { $0.id == ids[1] })?.content?.object("link_preview") { history.onInstantView?(preview) }
    case "video": // alku4-media2
        let ids = value.split(separator: ":").compactMap { Int64($0) }
        if ids.count == 2, let preview = account.history.messages(ids[0]).first(where: { $0.id == ids[1] })?.content?.object("link_preview") { externalVideos?.open(preview) }
    case "ad": history.adClicked(value) // mac7-extras
    case "factcheck": _ = history.handleFactCheck(target) { say in app.modals.toast(say) } // mac7-extras
    case "mention": openUsername(value)
    case "user":
        if let user = Int64(value) { openProfile(user) } // inAppLink.peerInfo
    case "hashtag":
        searchHost?.openTag(value, chat: history.chatId)
    case "command":
        // Put in the composer, never sent by a click here.
        pane.field.set(value + " ")
    case "code": copyTelling(value)
    case "hidden": app.modals.toast(app.strings("Chat.Tooltip.HiddenForwardName", fallback: "The account was hidden by the user"))
    case "tag": MainActor.assumeIsolated { openTagInfo(value, in: app) } // Numbers+Host.swift
    case "phone", "card": MainActor.assumeIsolated { openNumberMenu(value, isCard: parts[0] == "card", in: app) } // Numbers+Host.swift
    case "spoiler":
        let ids = value.split(separator: ":").compactMap { Int64($0) }
        if ids.count == 2 { history.revealSpoilers(chat: ids[0], message: ids[1]) }
    case "reveal": // hidden by Lockdown Mode
        let ids = value.split(separator: ":").compactMap { Int64($0) }
        if ids.count == 2 { history.revealMedia(chat: ids[0], message: ids[1]) }
    case "quote": history.toggleQuote(value)
    case "summary": // alku4-textai
        let ids = value.split(separator: ":").compactMap { Int64($0) }
        if ids.count == 2 { messageSummaries?.clear(chat: ids[0], message: ids[1]) }
    case "cocoon": openCocoon(app)
    case "reply": if let id = Int64(value) { revealMessage(id) }
    case "quoted": if let id = Int64(value) { openReplied(id) } // Replies+Host.swift
    case "share":
        let ids = value.split(separator: ":").compactMap { Int64($0) }
        if ids.count == 2 { actions.forward(history.shareIds(ids[1]), from: ids[0]) }
    case "goto": // the message a forward came from (ShareButton.swift)
        let ids = value.split(separator: ":").compactMap { Int64($0) }
        if ids.count == 2 { searchHost?.openMessage(ids[0], ids[1], over: true) }
    case "date": MainActor.assumeIsolated { openDateMenu(value, in: app) } // Dates+Host.swift
    case "comments": if let id = Int64(value) { openComments(id) }
    case "peer": if let id = Int64(value) { historyPeerClick?(id) }
    default: break
    }
}
historyClicks.onClick = { target, _ in performHistoryTarget(target) }
/// The message an option names: an id, "last" (the newest), or "any" (the newest with a target of `kind`).
func messageNamed(_ name: String, kind: String?) -> Int64? {
    guard let chatId = history.chatId else { return nil }
    let messages = account.history.messages(chatId).filter { !$0.isService }
    if let id = Int64(name) { return id }
    if name == "any", let kind {
        return messages.reversed().first { message in
            history.rows(forMessage: message.id).contains { key in history.hits(row: key).contains { $0.target.hasPrefix(kind) } }
        }?.id
    }
    return messages.last?.id
}
/// Clicks a message's target as the pointer would: the point is found from the row's element and the hit's rect, and
/// goes through HistoryClicks's own hit test.
func clickMessage(_ spec: String) {
    let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
    let kind = parts.count > 1 ? parts[1] : nil
    guard let id = messageNamed(parts[0], kind: kind) else { print("alkugram: --click: no message \(spec)"); return }
    for key in history.rows(forMessage: id) {
        for hit in history.hits(row: key) where kind == nil || hit.target.hasPrefix(kind!) {
            if let element = historyView.element(id: "m\(key)") {
                let row = historyView.rect(of: element)
                let point = CGPoint(x: row.minX + hit.rect.midX, y: row.minY + hit.rect.midY)
                if let found = historyClicks.hit(in: historyView, at: point) {
                    print("alkugram: --click at \(Int(point.x)),\(Int(point.y)) hits \(found.target)")
                    historyClicks.onClick?(found.target, key) // as a real click: media, stickers and the rest too
                    return
                }
                print("alkugram: --click: the hit test missed \(hit.target) at \(Int(point.x)),\(Int(point.y)); clicking it directly")
            }
            historyClicks.onClick?(hit.target, key)
            return
        }
    }
    print("alkugram: --click: message \(id) has no \(kind ?? "target")")
}
let clickAtStart = option("--click")
let threadAtStart = option("--thread")
if clickAtStart != nil || threadAtStart != nil {
    DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 1 : max(1, after - 4))) {
        if let threadAtStart, let id = messageNamed(threadAtStart == "last" ? "any" : threadAtStart, kind: "comments") { openComments(id) }
        if let clickAtStart {
            DispatchQueue.main.asyncAfter(deadline: .now() + (threadAtStart != nil ? (demo ? 0.6 : 2) : 0)) { clickMessage(clickAtStart) }
        }
    }
}
do {
    let changed = account.onChange
    account.onChange = { type in
        changed?(type)
        if type == "updateChatPendingJoinRequests" { pane.update(); layoutChatActions() }
    }
}
// After the demo's own chats are in (they would clear the requests).
if demo { DispatchQueue.main.async { DemoInteract.install(store: account.store); pane.update(); layoutChatActions() } }
// MARK: - End of message interactions
// MARK: - Profiles (branch mac3-profile) ---------------------------------------------------------------------------
// The profile column at the chat's right (ProfileColumnView: the Mac's peer.info.page.loom with the shared media under
// it), opened from the header's title (in place of the old info panel), from a sender's photo or name in the history
// and from a member row; its buttons, and Info in the ⋯ menu. What its rows do: Peers+Host.swift.
//   --profile <chat or user id>  --profile-tab <members|media|files|links|music|voice|gifs|common|similar|gifts>
//   --profile-push <user id>  --profile-action <id>  (demo mode only for mute/unmute: a real session never gets a
//   server change from the command line)
let profile = ProfileLibrary(account: account, avatars: avatars, strings: strings, history: history, palette: { currentPalette })
let profileLibraries = Screens.declarations(ProfileLibrary.libraryNames)
let profileUI = SettingsUILibrary()
profileUI.install(into: profileLibraries)
profile.install(into: profileLibraries)
appTheme.generated["media"] = { name in profile.image(name) }
// "peerRows:<copy|gift|qr>.accent": the rows' buttons.
appTheme.generated["peerRows"] = { [icons = appTheme.icons] in ProfileLook.rowIcon($0, icons) }
appTheme.generated["peerActions"] = { [icons = appTheme.icons, scale = appTheme.scale] in ProfilePills.image($0, icons, scale: scale) }
// The rating's level and its card (PeerRating.swift); before the views below, which keep the theme's list of images.
appTheme.generated["peerLevel"] = { [icons = appTheme.icons, scale = appTheme.scale] in ProfileLibrary.levelImage($0, icons: icons, scale: scale) }
appTheme.generated["peerRating"] = { [icons = appTheme.icons] in icons.image($0.replacingOccurrences(of: ":", with: ".")) }
let profileColumn = ProfileColumnView(library: profile) { name in
    let document: Document
    do { document = try Screens.compile(name, libraries: profileLibraries) } catch { fail("\(name).loom: \(error)") }
    var native = context
    native.libraries = profileLibraries
    let view = LoomView(document: document, theme: appTheme.loomTheme, environment: environment, frame: .zero, native: native, images: customEmoji.images, trust: .app, hostTextRegistry: profile.texts.registry)
    view.hostedLayers = { profileMedia?($0) ?? customEmoji.hostedLayer($0) }
    view.install(libraries: profileLibraries)
    view.backgroundToken = "clear"
    return view
}
func tintProfile(_ palette: Palette) {
    let c = palette["background"]
    profileColumn.tint = .list([.double(c.r), .double(c.g), .double(c.b), .double(0.4)])
}
tintProfile(appTheme.palette)
infoColumnWidth = 380
profile.width = Double(infoColumnWidth)
shell.info = profileColumn
looseLoomViews = { profileColumn.embeddedViews + LiveRestyle.loomViews(in: profileColumn) }
/// Opens a profile over the chat, or over the profile that is open (PeerInfoController.push).
func openProfile(_ peer: Int64) {
    navigator.openProfile(peer)
    print("alkugram: profile \(peer)")
}
navigator.use(profile, profileColumn)
historyPeerClick = { peer in openProfile(peer) }
let profileChangeBefore = account.onChange
account.onChange = { type in
    profileChangeBefore?(type)
    if profile.isOpen { profile.update() }
}
let profileAvatarsBefore = avatars.onChange
avatars.onChange = { profileAvatarsBefore?(); if profile.isOpen { profile.update() } }
chatMenu.onProfile = { id in openProfile(id) }
chatMenu.onChatRemoved = { id in
    print("alkugram: chat \(id) removed")
    closeChat(id)
}
profile.onCopy = { copyTelling($0) }
profile.onOpenLink = { url in openLink(url) }
profile.onOpenMessage = { chat, message in
    if pane.chatId != chat || navigator.state.top != .chat(chat) { openChat(chat); DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { revealMessage(message) } }
    else { revealMessage(message) }
}
/// Where the profile's menus open: under its buttons, at the column's right.
/// Where a button of the profile was pressed.
func profileMenuPoint() -> CGPoint {
    let at = PointerScript.last ?? window.mouseLocationOutsideOfEventStream
    return at != .zero && shell.bounds.contains(at) ? at : CGPoint(x: shell.bounds.width - 20, y: 300)
}
profile.onAction = { id, chatId in
    print("alkugram: profile action \(id) for \(chatId)")
    switch id {
    case "message", "open":
        // Over the profile: Back returns to it (PeerInfoArguments.peerChat).
        navigator.over { if account.store.chats[chatId] != nil { openChat(chatId) } else { peerActions?.openPerson(chatId) } }
    case "mute", "unmute":
        chatMenu.setMuted(chatId, id == "mute")
    case "more":
        if account.store.chats[chatId] != nil { chatMenu.open(chat: chatId, at: profileMenuPoint(), in: shell.bounds.size) }
        else { print("alkugram: profile more: no chat with \(chatId)") }
    case "leave":
        chatMenu.perform("leave", chat: chatId, at: profileMenuPoint(), in: shell.bounds.size)
    default:
        if peersHost?.perform(id, chatId) != true { NotHere.tell("profile \(id)") }
    }
}
if let peer = option("--profile").flatMap(Int64.init) {
    DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 1.2 : max(1.5, after - 6))) {
        openProfile(peer)
        if let push = option("--profile-push").flatMap(Int64.init) { openProfile(push) }
        DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 0.3 : 3)) {
            if let tab = option("--profile-tab") { profile.select(tab: tab) }
            if let action = option("--profile-action") {
                if demo || !["mute", "unmute", "leave", "report", "join"].contains(action) { profile.onAction?(action, profile.current?.peer ?? peer) }
                else { print("alkugram: --profile-action \(action) is demo-only") }
            }
        }
    }
}
// MARK: - End of profiles --------------------------------------------------------------------------------------------

// MARK: - Media (branch mac3-media): animations in the history, the media viewer, voice playback -------------------
// GIFs, videos, video and animated stickers and round videos play in place while on screen (MediaPlayback.swift);
// a click on a photo, video or GIF opens the Mac's media viewer (MediaViewer.swift); a voice row's button plays it.
let mediaPlayback = MediaPlayback()
historyView.hostedLayers = { mediaPlayback.hostedLayer($0) ?? customEmoji.hostedLayer($0) }
// Frames change layer contents outside Loom's updates; each tick pushes them to the screen.
MediaClock.shared.afterTick = { LoomTransaction.flush() }
let viewer = MediaViewer(account: account, avatars: avatars, strings: strings)
viewer.loadsFromServer = !demo
viewer.streamsInDemo = { demoServer?.videos.has($0) == true }
viewer.scale = CGFloat(scale)
ChatHistoryLibrary.viewerImages = { viewer.image($0) }
viewer.historyImage = { history.image($0) }
// mac5-polish: the video panel's speed badge (galleryVideo:rate:1.5x).
appTheme.generated["galleryVideo"] = { [icons = appTheme.icons] name in
    name.hasPrefix("galleryVideo:rate:") ? RateBadge.image(String(name.dropFirst("galleryVideo:rate:".count)), icons: icons, scale: scale) : MediaViewer.clearImage
}
let viewerTheme = appTheme.loomTheme
let viewerLibraries = Screens.declarations(["ui", "motion", "galleryControls", "galleryThumbs", "galleryVideo"])
viewer.install(into: viewerLibraries)
/// The viewer's words ("copied", ads turned off) in its own notice.
let viewerUI = SettingsUILibrary()
viewerUI.install(into: viewerLibraries)
viewerUI.onToast = { text, _ in viewer.toastText(text) }
func makeViewerView(_ name: String, registry: LoomHostText? = nil) -> LoomView {
    let document: Document
    do { document = try Screens.compile(name, libraries: viewerLibraries) } catch { fail("\(name).loom: \(error)") }
    var native = context
    native.libraries = viewerLibraries
    let view = LoomView(document: document, theme: viewerTheme, environment: environment, frame: .zero, native: native, images: customEmoji.images, trust: .app, hostTextRegistry: registry)
    view.install(libraries: viewerLibraries)
    if let background = document.meta["background"]?.asString { view.backgroundToken = background }
    return view
}
let viewerPicture = makeViewerView("alkugram.media.viewer")
let viewerControls = makeViewerView("gallery.controls")
let viewerVideoPanel = makeViewerView("gallery.video")
viewerVideoPanel.passesThroughUnpainted = true
viewerPicture.hostedLayers = { $0.style.image == "viewer:video" ? viewer.videoLayer : nil }
let viewerCaption = makeViewerView("alkugram.media.viewer.caption", registry: viewer.captionTexts.registry)
viewerCaption.hostedLayers = { customEmoji.hostedLayer($0) }
viewerCaption.onEmit = { name, args in if name == "viewer" { viewer.handle(args) } }
let viewerHost = ViewerHost(picture: viewerPicture, controls: viewerControls, video: viewerVideoPanel, caption: viewerCaption)
viewer.onCaption = { viewerCaption.runtime.set("cap", $0); viewerHost.captionFrame = $1 }
viewerHost.onSize = { size in
    viewerPicture.runtime.set("w", .double(Double(size.width)))
    viewerPicture.runtime.set("h", .double(Double(size.height)))
    viewer.size = size
}
viewer.onState = { viewerPicture.runtime.set("v", $0) }
viewer.onVideoFrame = { viewerHost.videoFrame = $0 }
/// The place of a message's picture in the chat, when it is in sight.
let viewerGrows = ViewerZoom(viewerHost, picture: viewerPicture) { message in
    guard let row = history.rows(forMessage: message).lazy.compactMap({ historyMotion.mediaRect(row: $0, message: message) }).first else { return nil }
    let place = shell.convert(row, from: historyView)
    return shell.chatFrame.intersects(place) ? place : nil
}
viewer.onClosing = { viewerGrows.close($0) }
viewer.onOpen = { open in
    if open {
        shell.overlays = shell.overlays.filter { $0 !== viewerHost } + [viewerHost]
        viewerHost.frame = shell.bounds
        DispatchQueue.main.async { if viewer.isOpen, let id = viewer.shownMessage { viewerGrows.open(id); LoomTransaction.flush() } }
    } else {
        shell.overlays = shell.overlays.filter { $0 !== viewerHost }
    }
}
viewer.onShowMessage = { chat, id in if chat == history.chatId { revealMessage(id) } else { searchHost?.openMessage(chat, id) } }
viewer.onOpenInfo = { openProfile($0) }
viewer.onTarget = { performHistoryTarget($0) }
viewerPicture.onEmit = { name, args in if name == "viewer" { viewer.handle(args) } }
do {
    let key = window.onKey
    window.onKey = { event in
        if viewer.isOpen, viewer.key(Int(event.keyCode), characters: event.charactersIgnoringModifiers ?? "") { return true }
        return key?(event) ?? false
    }
}
let voice = VoicePlayback(account: account, history: history, strings: strings)
voice.loadsFromServer = !demo
voice.onLive = { historyView.runtime.set("live", $0) }
mediaPlayback.picture = { history.image($0) }
mediaPlayback.sound = { voice.sound(of: $0) }
do {
    let emit = historyView.onEmit
    historyView.onEmit = { name, args in
        emit?(name, args)
        guard args.count >= 2, let id = args[0].asString else { return }
        // A song's whole row plays it.
        if name == "chatAudio", ["button", "open", "player"].contains(args[1].asString) { voice.toggle(id) }
        if name == "chatAudioScrub", let fraction = args[1].asDouble { voice.scrub(id, fraction: fraction) }
    }
    let click = historyClicks.onClick
    historyClicks.onClick = { target, row in
        let ids = target.split(separator: ":").dropFirst().compactMap { Int64($0) }
        if target.hasPrefix("media:"), ids.count == 2, history.loadHeldPhoto(ids[1]) { return }
        if target.hasPrefix("media:"), ids.count == 2, let message = account.history.messages(ids[0]).first(where: { $0.id == ids[1] }), history.waitsForFile(message) {
            historyFiles?.tap("file:\(ids[0]):\(ids[1]):button")
            return
        }
        if target.hasPrefix("media:"), ids.count == 2 { viewer.open(chatId: ids[0], messageId: ids[1]); return }
        click?(target, row)
    }
}
/// The newest message of the open chat whose content is one of `types`, or the one an id names.
func mediaMessage(_ name: String, _ types: [String]) -> Int64? {
    if let id = Int64(name) { return id }
    guard let chatId = history.chatId else { return nil }
    return account.history.messages(chatId).last { types.contains($0.contentType) }?.id
}
// For shots: `--viewer <id|last>` opens the viewer (then `--viewer-step n`, `--viewer-zoom z`, `--viewer-menu`,
// `--viewer-save`), `--play-voice <id|last>` plays a voice message, `--shot-early <seconds>` takes a first shot
// (<shot>-early.png) at that time, to show animations moving between the two.
let viewerAtStart = option("--viewer")
let viewerStep = option("--viewer-step").flatMap(Int.init) ?? 0
let viewerZoom = option("--viewer-zoom").flatMap(Double.init)
let viewerMenu = flag("--viewer-menu")
let viewerSave = flag("--viewer-save")
let voiceAtStart = option("--play-voice")
// `--show-message <id>` scrolls the history to a message first (the demo's visual media are 20001–20006).
if let shown = option("--show-message").flatMap(Int64.init) {
    DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 0.6 : max(1, after - 6))) { revealMessage(shown) }
}
if viewerAtStart != nil || voiceAtStart != nil {
    DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 1.2 : max(1, after - 5))) {
        if let viewerAtStart, let id = mediaMessage(viewerAtStart, ["messagePhoto", "messageVideo", "messageAnimation"]), let chat = history.chatId {
            viewer.open(chatId: chat, messageId: id)
            DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 0.3 : 2)) {
                if viewerStep != 0 { viewer.step(viewerStep) }
                if let viewerZoom { viewer.setZoom(CGFloat(viewerZoom)) }
                if viewerSave { viewer.fastSave() }
                if viewerMenu { viewer.handle([.string("menuToggle")]) }
            }
        }
        if let voiceAtStart, let id = mediaMessage(voiceAtStart, ["messageVoiceNote"]), let chat = history.chatId {
            voice.toggle(chatId: chat, messageId: id)
        }
    }
}
if let early = option("--shot-early").flatMap(Double.init), let shot {
    DispatchQueue.main.asyncAfter(deadline: .now() + early) {
        guard let canvas = snapshotWithMenus() else { return } // mac4-desktop: with the native menus
        let path = (shot as NSString).deletingPathExtension + "-early.png"
        try? Data(canvas.png).write(to: URL(fileURLWithPath: path))
        print("\(path): \(canvas.width)x\(canvas.height)")
    }
}
// MARK: - End of media ---------------------------------------------------------------------------------------------

// MARK: - Desktop notifications and the launcher badge (branch mac4-desktop) ---------------------------------------
// New messages from others notify through org.freedesktop.Notifications (the chat's title, the sender in groups, the
// preview or the Mac's locked text, the avatar), unless muted or turned off in Settings ▸ Notifications; clicking one
// opens its chat. The unread count goes to the dock / launcher through the Unity LauncherEntry API.
//   --notify-demo <seconds>  (with --demo) an invented incoming message that long after the start
let notifyDemo = option("--notify-demo").flatMap(Double.init)
var desktopNotifier: DesktopNotifier?
var launcherBadge: LauncherBadge?
do {
    let setting = { (key: String) in LocalSettings.shared.bool(key) }
    switch DBusConnection.session() {
    case let .success(bus):
        let policy = NotificationPolicy(store: account.store, setting: setting, localize: { strings($0, fallback: $1) })
        policy.isActive = { window.isKeyWindow }
        policy.localTone = { LocalSettings.shared.string($0) }
        policy.isChatVisible = { chatId in windowLock?.isLocked != true && window.isKeyWindow && history.chatId == chatId }
        let avatarDirectory = URL(fileURLWithPath: directory).appendingPathComponent("alkugram/notification-avatars")
        policy.avatarPath = { id in account.store.chats[id].flatMap { avatars.pngFile(for: $0, in: avatarDirectory) } }
        let notifier = DesktopNotifier(bus: bus, policy: policy)
        notifier.onActivationToken = { FullScreen.activate($0) }
        notifier.onOpen = { id in
            window.show()
            if id != 0 { openChat(id) } // 0: a plugin's
        }
        notifier.onShow = { notification, id in
            settingsLibrary.playTone(notification.tone)
            if !window.isKeyWindow { launcherBadge?.setUrgent(true) }
            print("alkugram: notification \(id) for chat \(notification.chatId)" + (demo ? ": \(notification.title) — \(notification.body)" : "")) // people's words stay out of the log
        }
        NotificationCenter.default.addObserver(forName: LoomWindow.didBecomeKeyNotification, object: window, queue: nil) { _ in launcherBadge?.setUrgent(false) }
        let badge = LauncherBadge(bus: bus, store: account.store, setting: setting)
        badge.onSend = { print("alkugram: launcher badge \($0)") }
        let raw = account.onRawUpdate
        account.onRawUpdate = { update in
            raw?(update)
            notifier.handle(update)
            badge.handle(update)
        }
        let settingChanged = LocalSettings.shared.onChange
        LocalSettings.shared.onChange = { key in
            settingChanged?(key)
            if key.hasPrefix("notifications.") { badge.schedule() }
        }
        desktopNotifier = notifier
        launcherBadge = badge
    case let .failure(error):
        print("alkugram: no desktop notifications (no session bus: \(error))")
    }
}
if demo, let notifyDemo {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        // Demo mode has no TDLib: the badge starts from the invented chats' unread messages.
        let unread = account.store.mainList.compactMap { account.store.chats[$0] }.filter { !$0.muted }.reduce(0) { $0 + $1.unreadCount }
        launcherBadge?.handle(TDObject("updateUnreadMessageCount", ["chat_list": ["@type": "chatListMain"], "unread_count": unread, "unread_unmuted_count": unread]))
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + notifyDemo) {
        // A message from someone in an unmuted chat that is not open.
        guard let chat = account.store.mainList.compactMap({ account.store.chats[$0] })
            .first(where: { !$0.muted && $0.id != history.chatId && $0.id != account.store.myId && $0.raw.object("type")?.type == "chatTypePrivate" }) else { return }
        let message: [String: Any] = [
            "@type": "message", "id": 90_001, "chat_id": chat.id, "date": Int(Date().timeIntervalSince1970), "is_outgoing": false,
            "sender_id": ["@type": "messageSenderUser", "user_id": chat.userId ?? chat.id],
            "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "Are we still on for tonight?"]],
        ]
        let update = TDObject(["@type": "updateNewMessage", "message": message])
        account.history.insert([TDObject(message)])
        print("alkugram: demo message in chat \(chat.id) (\(chat.title))")
        desktopNotifier?.handle(update)
        launcherBadge?.handle(TDObject("updateUnreadMessageCount", ["chat_list": ["@type": "chatListMain"], "unread_count": 0,
                                                                    "unread_unmuted_count": (launcherBadge?.count() ?? 0) + 1]))
    }
}
// MARK: - End of desktop notifications

// MARK: - Chat list actions and folders (branch mac4-list) ---------------------------------------------------------
// The chat rows' context menu and swipes, pinned chats dragged into a new order, the Archived Chats row's Collapse /
// Expand. Server changes go to TDLib only in a real session; demo mode changes its invented chats locally.
//   --list-menu <chat id|archive> [--list-menu-pick <item>] [--list-submenu-pick <item>]
let listActions = ChatListActions(account: account, strings: strings, palette: appTheme.palette, menu: menu, chatMenu: chatMenu)
listActions.loadsFromServer = !demo
listActions.list = { chatList.list }
listActions.archiveCollapsed = localSettings.bool("chatList.archiveCollapsed")
chatList.archiveCollapsed = listActions.archiveCollapsed
listActions.onArchiveCollapsed = { collapsed in
    chatList.archiveCollapsed = collapsed
    localSettings.set("chatList.archiveCollapsed", collapsed)
}
listActions.onMenu = { items in print("alkugram: chat list menu: \(items.map(\.id).joined(separator: " "))") }
chatList.swipes = { id, list in
    listActions.palette = currentPalette
    return listActions.swipes(id, in: list)
}
chatList.archiveSwipes = { listActions.archiveSwipes }
/// Where a list row's menu opens: at the pointer, or (from the command line) in the row's middle.
func listMenuPoint(_ key: String) -> CGPoint {
    if let event = listView.menuEvent { return shell.convert(event.locationInWindow, from: nil) }
    guard let element = listView.element(id: key) else { return CGPoint(x: shell.listX + 40, y: 100) }
    let rect = listView.convert(listView.rect(of: element), to: shell)
    return CGPoint(x: rect.minX + min(rect.width / 2, 120), y: rect.midY)
}
chatList.onRowMenu = { key in listActions.open(row: key, at: listMenuPoint(key), in: shell.bounds.size) }
chatList.onSwipe = { key, action in listActions.swipe(key, action, at: listMenuPoint(key), in: shell.bounds.size) }
chatList.onReorder = { from, to in listActions.reorderPinned(from: from, to: to) }
/// A notice in the window's middle (pin and folder limits): the text and OK, drawn as an in-window menu.
func showListNotice(_ text: String) {
    var items = ChatMenuModel.wrap(text, width: 40).enumerated().map { MenuItem("n\($0.offset)", "", $0.element, kind: .info) }
    items.append(.separator)
    items.append(MenuItem("ok", "Alert.OK", "OK"))
    let size = shell.bounds.size
    menu.open(items, at: CGPoint(x: size.width / 2 - 140, y: size.height / 3), in: size, title: { strings($0.key.isEmpty ? $0.fallback : $0.key, fallback: $0.fallback) }, pick: { _ in })
    print("alkugram: notice: \(text)")
}
listActions.onNotice = { showListNotice($0) }
let listMenuAtStart = option("--list-menu")
let listMenuPick = option("--list-menu-pick")
let listSubmenuPick = option("--list-submenu-pick")
if let listMenuAtStart {
    DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 0.5 : max(1, after - 4))) {
        let key = listMenuAtStart == "archive" ? ChatListLibrary.archiveKey : ChatListLibrary.key(Int64(listMenuAtStart) ?? 0)
        listActions.open(row: key, at: listMenuPoint(key), in: shell.bounds.size)
        if let listMenuPick {
            menu.pick(listMenuPick)
            if let listSubmenuPick { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { menu.pick(listSubmenuPick) } }
        }
        LoomTransaction.flush()
    }
}
// The folders: the sidebar's and the tabs' folder menu (Edit, Add Chats, Read All, Mute All, Delete; All Chats:
// Edit Folders), folders dragged into a new order, the folder editor (the Mac's settings.folders.folder.loom) with
// its chat picker and icon picker, and Archive Settings (settings.archive.loom). Changes go to TDLib only in a real
// session (demo mode changes the invented folders).
//   --folder-menu <all|first|folder id> [--folder-menu-pick <item>]   --folder-edit <folder id|first|new> [--folder-pick include|exclude|icon]
//   --archive-settings
let folderService = listActions.folders
settingsLibrary.folderService = folderService
let folderEditor = FolderEditorLibrary(account: account, strings: strings, service: folderService)
folderEditor.install(into: settingsLibraries)
let settingsUI = SettingsUILibrary()
settingsUI.install(into: settingsLibraries)
if appTheme.generated["peer"] == nil {
    // "peer:<chat id>" (a chat's photo) and "peer:cat.<type>" (a chat type's glyph), as the Mac's peer images.
    appTheme.generated["peer"] = { [icons = appTheme.icons] name in
        let id = String(name.dropFirst(5))
        if id.hasPrefix("cat.") { return icons.image("icon.sidebar." + FolderEditorLibrary.categoryAsset(String(id.dropFirst(4)))) }
        guard let chatId = Int64(id), let chat = account.store.chats[chatId] else {
            return Int64(id).flatMap { account.store.users[$0] }.map { avatars.name(forUser: $0, id: $0.id, size: 30) }.flatMap(avatars.image)
        }
        return avatars.image(avatars.name(for: chat, size: 30))
    }
}
/// Where a menu opened from a Settings page appears: at its right click, else in the page's middle.
func settingsMenuPoint() -> CGPoint {
    if let point = window.pressed { return shell.convert(point, from: nil) }
    return CGPoint(x: shell.bounds.width * 0.6, y: shell.bounds.height / 3)
}
func menuTitle(_ item: MenuItem) -> String { item.key.isEmpty ? item.fallback : strings(item.key, fallback: item.fallback) }
settingsUI.onMenu = { items, pick in
    menu.open(items, at: settingsMenuPoint(), in: shell.bounds.size, title: menuTitle, pick: { id in if let index = Int(id) { pick(index) } })
}
settingsUI.onDone = { _ in settingsBack() }
settingsLibrary.onBack = { settingsBack() }

// The chat picker and the icon picker over the window.
let folderPickerView = makeView("alkugram.folder.picker")
let folderIconsView = makeView("alkugram.folder.icons")
for view in [folderPickerView, folderIconsView] { view.isHidden = true }
shell.overlays = shell.overlays + [folderPickerView, folderIconsView]
var folderPicker: FolderPicker?
var folderPickerDone: ((FolderPicker) -> Void)?
func folderPickerRows() {
    guard let picker = folderPicker else { return }
    let titles = ["contacts": ("ChatList.Filter.Contacts", "Contacts"), "nonContacts": ("ChatList.Filter.NonContacts", "Non-Contacts"),
                  "groups": ("ChatList.Filter.Groups", "Groups"), "channels": ("ChatList.Filter.Channels", "Channels"), "bots": ("ChatList.Filter.Bots", "Bots"),
                  "excludeMuted": ("ChatList.Filter.MutedChats", "Muted"), "excludeRead": ("ChatList.Filter.ReadChats", "Read"),
                  "excludeArchived": ("ChatList.Filter.Archive", "Archived")]
    let rows = picker.rows(store: account.store, strings: strings, avatar: { id in
        if id.hasPrefix("cat.") { return "icon.sidebar." + FolderEditorLibrary.categoryAsset(String(id.dropFirst(4))) }
        guard let chatId = Int64(id), let chat = account.store.chats[chatId] else { return "" }
        return avatars.name(for: chat, size: 32)
    }, categoryTitle: { name in titles[name].map { strings($0.0, fallback: $0.1) } ?? name })
    folderPickerView.runtime.set("p", .record([
        "open": .bool(true),
        "title": .string(strings(picker.include ? "ChatList.Filter.Include.AddChat" : "ChatList.Filter.Exclude.AddChat", fallback: "Add Chats")),
        "done": .string(strings("ChatList.Filter.Add.Done", fallback: "Done")), "cancel": .string(strings("Modal.Cancel", fallback: "Cancel")),
        "placeholder": .string(strings("SearchField.Search", fallback: "Search")), "rows": .list(rows),
    ]))
    LoomTransaction.flush()
}
/// The overlays fill the window (their documents draw the backdrop and place the card from w and h).
func sizeFolderOverlays() {
    let size = shell.bounds.size
    for view in [folderPickerView, folderIconsView] {
        view.runtime.set("w", .double(Double(size.width)))
        view.runtime.set("h", .double(Double(size.height)))
    }
}
func openFolderPicker(include: Bool, rules: ChatFolderRules, done: @escaping (FolderPicker) -> Void) {
    sizeFolderOverlays()
    folderPicker = FolderPicker(include: include, rules: rules, limit: folderService.chatLimit)
    folderPickerDone = done
    folderPickerView.runtime.set("query", .string(""))
    folderPickerView.isHidden = false
    folderPickerRows()
}
func closeFolderPicker() {
    folderPicker = nil
    folderPickerDone = nil
    folderPickerView.runtime.set("p", .record(["open": .bool(false), "rows": .list([])]))
    folderPickerView.isHidden = true
    LoomTransaction.flush()
}
folderPickerView.onEmit = { name, args in
    guard let picker = folderPicker else { return }
    switch name {
    case "toggle":
        if !picker.toggle(args.first?.text ?? "") {
            showListNotice(String(format: strings("ChatList.Filter.Include.LimitReached.New", fallback: "Sorry, you can't add more than %d chats."), picker.limit))
        }
        folderPickerRows()
    case "search":
        picker.query = args.first?.text ?? ""
        folderPickerRows()
    case "done":
        let done = folderPickerDone
        closeFolderPicker()
        done?(picker)
    default: closeFolderPicker()
    }
}
folderEditor.onPick = { include in
    openFolderPicker(include: include, rules: folderEditor.draft) { picker in
        if picker.include {
            folderEditor.setIncluded(chats: picker.chats, categories: picker.categories)
        } else {
            folderEditor.setExcluded(chats: picker.chats, muted: picker.muted, read: picker.read, archived: picker.archived)
        }
    }
}
folderEditor.onPickIcon = { anchor in
    var point = CGPoint(x: shell.bounds.width - 240, y: 140)
    if let top = settingsDetail.top, let element = top.element(id: anchor) {
        let rect = top.convert(top.rect(of: element), to: shell)
        point = CGPoint(x: max(10, rect.maxX - 220), y: rect.maxY + 6)
    }
    let icons = FolderEditorLibrary.icons.map { Value.record(["id": .string($0), "image": .string("icon.sidebar." + FolderSidebarLibrary.asset($0))]) }
    sizeFolderOverlays()
    folderIconsView.runtime.set("x", .double(Double(point.x)))
    folderIconsView.runtime.set("y", .double(Double(point.y)))
    folderIconsView.runtime.set("icons", .list(icons))
    folderIconsView.isHidden = false
    LoomTransaction.flush()
}
folderIconsView.onEmit = { name, args in
    if name == "pick", let icon = args.first?.text { folderEditor.setIcon(icon) }
    folderIconsView.isHidden = true
}
folderEditor.onOpenPeer = { id in print("alkugram: folder editor: open \(id)") }
/// The folder editor page in Settings (nil: a new folder); Settings ▸ Chat Folders opens under it.
var folderEditorView: LoomView?
func openFolderEditor(_ id: Int64?) {
    folderEditor.begin(id)
    if shell.detail == nil || settingsDetail.stack.isEmpty { openSettings("filters") }
    pushSettingsPage("settings.folders.folder")
    folderEditorView = settingsDetail.top
    settingsDetail.setDone(strings(id == nil ? "ChatList.Filter.Done" : "Navigation.Done", fallback: "Done"))
    LoomTransaction.flush()
}
settingsLibrary.onFolderEdit = { openFolderEditor($0) }
do {
    // The editor's Back and Done (the bar's) and Escape go through the page (it asks before discarding changes).
    let barEmit = settingsBar.onEmit
    settingsBar.onEmit = { name, args in
        if let top = settingsDetail.top, top === folderEditorView, name == "back" || name == "done", top.handle(name) { return }
        barEmit?(name, args)
    }
    let key = window.onKey
    window.onKey = { event in
        if event.keyCode == 53, !folderPickerView.isHidden { closeFolderPicker(); return true }
        if event.keyCode == 53, !folderIconsView.isHidden { folderIconsView.isHidden = true; return true }
        if event.keyCode == 53, shell.overlay == nil, shell.detail === settingsDetail, let top = settingsDetail.top, top === folderEditorView, top.handle("back") { return true }
        return key?(event) ?? false
    }
}

/// Add Chats from a folder's menu: the picker, then editChatFolder.
func addChatsToFolder(_ id: Int64) {
    Task { @MainActor in
        guard let rules = await folderService.folder(id) else { return }
        openFolderPicker(include: true, rules: rules) { picker in
            var updated = rules
            updated.included = picker.chats.filter { !rules.pinned.contains($0) }
            updated.pinned = rules.pinned.filter { picker.chats.contains($0) }
            updated.excluded.removeAll { picker.chats.contains($0) }
            updated.categories = picker.categories
            Task { @MainActor in
                do { _ = try await folderService.save(updated, id: id) } catch { app.modals.toast(peerError(error, strings)) }
            }
        }
    }
}
settingsLibrary.onFolderAddChats = { addChatsToFolder($0) }
func confirmDeleteFolder(_ id: Int64) {
    if folderService.isShared(id), let folderSharing {
        Task { @MainActor in await folderSharing.remove(id) }
        return
    }
    actions.modal.alert(title: strings("ChatList.Filter.Confirm.Remove.Header", fallback: "Delete Folder"),
                        info: strings("ChatList.Filter.Confirm.Remove.Text", fallback: "Are you sure you want to remove this folder?"),
                        ok: strings("ChatList.Filter.Confirm.Remove.OK", fallback: "Delete"), cancel: strings("Alert.Cancel", fallback: "Cancel"),
                        destructive: true) { _ in
        if chatList.list == .folder(id) { sidebar.select(.main); folders.select(.main); chatList.list = .main }
        folderService.delete(id)
    }
    LoomTransaction.flush()
}
/// A folder's menu (SidebarMenu.sidebarMenuItems): All Chats ▸ Edit Folders; a folder ▸ Edit, Add Chats, Read All
/// (when it has unread chats), Mute / Unmute All (a folder of chosen chats only), Delete.
func folderMenuItems(_ kind: ChatListKind) -> [MenuItem] {
    guard case let .folder(id) = kind else {
        return [MenuItem("editFolders", "ChatList.Filter.EditFilters", "Edit Folders", icon: "menu_edit")]
    }
    var items = [MenuItem("edit", "ChatList.Filter.Edit", "Edit", icon: "menu_edit"),
                 MenuItem("addChats", "ChatList.Filter.AddChats", "Add Chats", icon: "menu_plus")]
    let chats = account.store.list(.folder(id)).compactMap { account.store.chats[$0] }
    if chats.contains(where: { $0.unreadCount > 0 || $0.raw.bool("is_marked_as_unread") }) {
        items.append(MenuItem("readAll", "ChatList.Filter.ReadAll", "Read All", icon: "menu_folder_read"))
    }
    if let rules = folderService.rules[id], rules.categories == 0, !rules.excludeMuted, !rules.excludeRead, !rules.excludeArchived, !chats.isEmpty {
        items.append(chats.allSatisfy(\.muted) ? MenuItem("unmuteAll", "ChatList.Filter.UnmuteAll", "Unmute All", icon: "menu_unmuted")
                                              : MenuItem("muteAll", "ChatList.Filter.MuteAll", "Mute All", icon: "menu_mute"))
    }
    if folderService.isShared(id) { items.append(MenuItem("share", "ChatList.Filter.Share", "Share", icon: "menu_share")) }
    items.append(.separator)
    if let chatLock { items += [chatLock.folderItem(id), .separator] } // AlkuGram's locked folders
    items.append(MenuItem("delete", "ChatList.Filter.Delete", "Delete", destructive: true, icon: "menu_delete"))
    return items
}
func pickFolderMenu(_ kind: ChatListKind, _ item: String) {
    print("alkugram: folder menu pick: \(item)")
    switch (kind, item) {
    case (.main, "editFolders"): openSettings("filters")
    case let (.folder(id), "edit"): openFolderEditor(id)
    case let (.folder(id), "addChats"): addChatsToFolder(id)
    case (.folder, "readAll"): folderService.markRead(kind)
    case let (.folder(id), "muteAll"), let (.folder(id), "unmuteAll"):
        folderService.muteAll(id, muted: item == "muteAll") { chatId, seconds in listActions.setMute(chatId, seconds: seconds) }
    case let (.folder(id), "delete"): confirmDeleteFolder(id)
    case let (.folder(id), "lock"): chatLock?.toggle(folder: id)
    case let (.folder(id), "share"): Task { @MainActor in await folderSharing?.share(id) }
    default: break
    }
}
func openFolderMenu(_ kind: ChatListKind, from view: LoomView) {
    if case let .folder(id) = kind, folderService.rules[id] == nil {
        // Read the folder first (Mute All depends on its rules), then open.
        Task { @MainActor in
            _ = await folderService.folder(id)
            presentFolderMenu(kind, from: view)
        }
    } else {
        presentFolderMenu(kind, from: view)
    }
}
func presentFolderMenu(_ kind: ChatListKind, from view: LoomView) {
    let items = folderMenuItems(kind)
    print("alkugram: folder menu: \(items.map(\.id).joined(separator: " "))")
    var point = CGPoint(x: shell.listX + 20, y: 90)
    if let event = view.menuEvent { point = shell.convert(event.locationInWindow, from: nil) }
    menu.open(items, at: point, in: shell.bounds.size, title: menuTitle, pick: { pickFolderMenu(kind, $0) })
    LoomTransaction.flush()
}
sidebar.onMenu = { openFolderMenu($0, from: sidebarView) }
folders.onMenu = { openFolderMenu($0, from: foldersView) }
sidebar.onMove = { folderService.move(from: account.folderPlace($0), to: account.folderPlace($1)) }
folders.onMove = { folderService.move(from: account.folderPlace($0), to: account.folderPlace($1)) }

// Archive Settings: the Archived Chats row's menu ▸ Archive Settings.
func openArchiveSettings() {
    if shell.detail == nil || settingsDetail.stack.isEmpty {
        settingsDetail.clear()
            pushSettingsPage("settings.archive")
        shell.detail = settingsDetail
    } else {
        pushSettingsPage("settings.archive")
    }
    LoomTransaction.flush()
}
listActions.onArchiveSettings = { openArchiveSettings() }
do {
    // Settings ▸ Chat Folders counts each folder's chats: they change with the chats' folder positions.
    let changed = account.onChange
    account.onChange = { type in
        changed?(type)
        if type == "updateChatPosition", shell.detail != nil { settingsLibrary.setNeedsUpdate() }
    }
}

if let folderMenuAtStart = option("--folder-menu") {
    DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 0.6 : max(1, after - 4))) {
        // "first": the user's first folder (on a real account the ids are not known in advance).
        let first = account.store.folders.first?.id ?? 0
        let kind: ChatListKind = folderMenuAtStart == "all" ? .main : .folder(folderMenuAtStart == "first" ? first : Int64(folderMenuAtStart) ?? 0)
        openFolderMenu(kind, from: shell.sidebar != nil && shell.showsSidebar ? sidebarView : foldersView)
        if let pick = option("--folder-menu-pick") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { menu.pick(pick); LoomTransaction.flush() }
        }
    }
}
if let folderEditAtStart = option("--folder-edit") {
    DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 0.6 : max(1, after - 12))) {
        openFolderEditor(folderEditAtStart == "new" ? nil : folderEditAtStart == "first" ? account.store.folders.first?.id : Int64(folderEditAtStart))
        if let pick = option("--folder-pick") {
            DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 0.4 : 3)) {
                switch pick {
                case "include": folderEditor.onPick?(true)
                case "exclude": folderEditor.onPick?(false)
                default: folderEditor.onPickIcon?("folderIcon")
                }
                LoomTransaction.flush()
                // --folder-picker-pick <id,id…>: ticks the picker's rows (chat ids, cat.<type>) and presses Done;
                // --folder-title <name> --folder-save: names the folder and presses the bar's Done (demo checks).
                guard let ids = option("--folder-picker-pick") else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    for id in ids.split(separator: ",") { folderPickerView.onEmit?("toggle", [.string(String(id))]) }
                    folderPickerView.onEmit?("done", [])
                    if let title = option("--folder-title") {
                        folderEditorView?.runtime.set("title", .string(title))
                        folderEditorView?.handle("input", [.string("name"), .string(title), .list([])])
                    }
                    if flag("--folder-save") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { settingsBar.onEmit?("done", []); LoomTransaction.flush() }
                    }
                    LoomTransaction.flush()
                }
            }
        }
    }
}
if flag("--archive-settings") {
    DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 0.6 : max(1, after - 4))) { openArchiveSettings() }
}
// MARK: - End of chat list actions and folders ---------------------------------------------------------------------

// MARK: - The Mac's look (branch mac5-design): the divider between the list and the chat, the wallpaper, the header.
/// Dragging the divider resizes the list (SplitLayout.drag).
do {
    var dragStart: CGFloat?
    var dragging = false
    var pointsAtDivider = false
    window.onDivider = { event in
        let point = event.locationInWindow
        // splitViewIsCanMinimisize: the chats and the feed have a divider to drag.
        // What lies over the window (a modal, a menu, the viewer) gets its own presses there, as over the Mac's split view.
        let usable = window.contentView === shell && ["chats", "news"].contains(shell.page) && (dragStart != nil || !shell.isCovered(point))
        switch event.type {
        case .leftMouseDown:
            guard usable, shell.dividerContains(point) else { return false }
            dragStart = point.x
            return true
        case .leftMouseDragged:
            guard let start = dragStart else { return false }
            // The handle takes a drag once it moved by half its width.
            guard dragging || abs(point.x - start) > 5 else { return true }
            dragging = true
            shell.dragDivider(to: point.x)
            return true
        case .leftMouseUp:
            guard dragStart != nil else { return false }
            if dragging, !demo {
                LocalSettings.shared.set("list.width", Double(shell.preferredListWidth))
                LocalSettings.shared.set("list.compact", shell.isCompact)
            }
            dragStart = nil
            dragging = false
            return true
        case .mouseMoved:
            guard usable, shell.dividerContains(point) else {
                if pointsAtDivider { window.cursor = .arrow } // only the views under it with a pointer of their own set one
                pointsAtDivider = false
                return false
            }
            pointsAtDivider = true
            window.cursor = shell.isCompact ? .resizeRight : shell.bounds.width - point.x <= 380 ? .resizeLeft : .resizeLeftRight
            return true
        default: return false
        }
    }
}
// The chat's own wallpaper, else the account's, else the stock one. TDLib tells this client's own choice only, so
// what the Mac shows (kept in its settings) is not known here. `--wallpaper <n>` shows the n-th installed wallpaper.
history.serviceColors = { wallpaper.serviceColors }
history.isPlainWallpaper = { wallpaper.isPlain }
func paintWallpaper() {
    let colors = wallpaper.serviceColors
    emptyView.runtime.set("fill", .string(colors.fill.hex))
    emptyView.runtime.set("ink", .string(colors.text.hex))
    let look = chatLook?.palette ?? currentPalette
    shell.edges.color = look.bubbled ? wallpaper.edgeColor : look["chatBackground"]
}
/// Puts the wallpaper as it is now behind the chat.
func showWallpaper() {
    wallpaperVersion += 1
    chatIsPlain = !(chatLook?.palette ?? currentPalette).bubbled
    paintSides()
}
shell.onSides = { paintSides() }
func updateWallpaper() {
    var chosen = settingsLibrary.wallpaper(chat: history.chatId, dark: currentPalette.isDark)
    // The chat's own wallpaper, then its theme's, then that of all chats.
    if let themed = chatLook?.background, settingsLibrary.ownWallpaper(history.chatId) == nil { chosen = (themed, nil) }
    let background = wallpaperOverride ?? chosen.background
    var path = wallpaperOverride == nil ? chosen.path : nil
    if path == nil, let file = background?.file, let id = file.int("id") {
        let local = file.object("local")
        if local?.bool("is_downloading_completed") == true { path = local?.string("path") }
        path = path ?? wallpaperPaths[id]
        if path == nil, !demo, wallpaperRequested.insert(id).inserted {
            account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 8, "offset": 0, "limit": 0, "synchronous": true])) { file in
                guard let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return }
                wallpaperPaths[id] = path
                updateWallpaper()
            }
        }
    }
    guard wallpaper.set(background, path: path) else { return }
    if wallpaperOverride != nil { print("wallpaper: file \(path == nil ? "not here yet" : "ready")") }
    showWallpaper()
    paintWallpaper()
    history.setNeedsUpdate()
}
do {
    let changed = account.onChange
    account.onChange = { type in
        changed?(type)
        if type == "updateDefaultBackground" || type == "updateChatBackground" { updateWallpaper() }
    }
    history.onShow = { _ in updateWallpaper() }
}
updateWallpaper() // the folder column shows it before a chat is opened
paintWallpaper()
if let index = option("--wallpaper").flatMap(Int.init), !demo {
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
        account.client.send(TDObject("getInstalledBackgrounds", ["for_dark_theme": currentPalette.isDark && flag("--wallpaper-dark")])) { list in
            let all = list.objects("backgrounds")
            guard all.indices.contains(index) else { return }
            wallpaperOverride = ChatBackground(all[index])
            if let shown = wallpaperOverride {
                print("wallpaper: \(shown.kind) colours \(shown.colors.map { String($0, radix: 16) }) \(shown.mimeType) \(shown.file?.int("size") ?? 0) bytes")
            }
            updateWallpaper()
        }
    }
}
// The list's scroll-to-top button: shown once the list is scrolled more than 4 points, or in another folder than the
// first (PeersListController.updateScroller); a click scrolls up, and at the top goes to the first folder.
let listUpView = makeView("alkugram.chatlist.up")
listUpView.passesThroughUnpainted = true
var listScrolled = false
func layoutListUp() {
    let size = shell.bounds.size
    listUpView.runtime.set("w", .double(Double(size.width)))
    listUpView.runtime.set("h", .double(Double(size.height)))
    let first = chatList.list == .archive || chatList.list == folders.kinds.first
    listUpView.runtime.set("b", .record([
        "show": .bool(shell.page == "chats" && chatSearch.query.isEmpty && shell.showsList && (listScrolled || !first)),
        // The tab bar's capsule is 48 high, 16 from the bottom; the narrow list has none.
        "x": .double(Double(shell.listX + shell.listWidth) - 62), "y": .double(Double(size.height) - (shell.isCompact ? 0 : 64) - 22 - 40),
    ]))
}
shell.overlays = [listUpView] + shell.overlays
listView.onScroll = { element in
    let scrolled = element.scrollOffset.y > 4
    if scrolled != listScrolled { listScrolled = scrolled; layoutListUp() }
}
func scrollListUp() {
    if listScrolled, let scroll = listView.firstScroll() {
        listView.scroll(scroll, toOffset: 0, animated: true)
    } else if chatList.list != .archive, let first = folders.kinds.first {
        chatList.list = first
        folders.select(first)
        sidebar.select(first)
    }
}
listUpView.onEmit = { name, _ in if name == "up" { scrollListUp() } }
do {
    let sized = shell.onListSize
    shell.onListSize = { size in sized?(size); layoutListUp() }
    let selected = folders.onSelect
    folders.onSelect = { kind in selected?(kind); layoutListUp() }
    let picked = sidebar.onSelect
    sidebar.onSelect = { kind in picked?(kind); layoutListUp() }
    let tabbed = tabBar.onSelect
    tabBar.onSelect = { key in tabbed?(key); layoutListUp(); showOwnStatus() }
    let changed = account.onChange
    account.onChange = { type in
        changed?(type)
        if type == "updateUser" || type == "updateOption" { showOwnStatus() }
    }
}
/// The account's emoji status beside "Chats", or the Premium star (StatusView: only for Premium, not over contacts).
func showOwnStatus() {
    let me = account.store.myId.flatMap { account.store.users[$0] }
    let shown = me?.isPremium == true && tabBar.selectedKey == "chats" && chatList.list != .archive
    listTop.runtime.set("status", .string(shown ? CustomEmoji.status(me?.raw) : ""))
}
layoutListUp()
showOwnStatus()
/// With the folders on the left the QR button moves beside the Settings title (SettingsRootLoomLibrary's preferences).
func showSettingsFolders() {
    settingsView.runtime.set("folders", .record(["sidebar": .bool(usesSidebar), "count": .int(folders.hasFolders ? 2 : 0), "firstIsAllChats": .bool(true)]))
}
showSettingsFolders()
do {
    let updated = sidebar.onUpdate
    sidebar.onUpdate = { updated?($0); showSettingsFolders() }
}
// The ⓘ button's widget card, a document of its own in the empty chat view.
// Before the view: a document goes on without an action that comes after it.
libraries.implementAction("navigate.chat") { args, call in
    if let id = args.first.flatMap({ Int64($0.text) }) { openChat(id) }
    call.reply()
}
let tipsView = makeView("widget.recentpeers")
emptyView.media = { element, _ in
    // An open hidden space has a card of its own there.
    element.style.image == "emptyTips:chats" ? hiddenSpace?.card.map { embedded("hiddenspace", $0) } ?? embedded("tips", tipsView) : nil
}
emptyTips.onSearch = { _ = listTop.focusField(id: "search") }
if flag("--empty-tips") { DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 1 : max(1, after - 5))) { emptyTips.toggle() } }
do {
    let c = appTheme.palette["background"]
    let tint = Value.list([.double(c.r), .double(c.g), .double(c.b), .double(0.4)])
    for view in [listUpView, emptyView] { view.runtime.set("tint", tint) }
}
// --check-tabs: clicks each tab as GTK would (through the window's hit testing) and prints whether its page opened.
if flag("--check-tabs") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        let bar = tabBarView.convert(CGPoint.zero, to: nil), size = tabBarView.bounds.size
        let width = min(500, size.width - 40), left = bar.x + (size.width - width) / 2
        let keys = TabBarLibrary.shown
        for (index, key) in keys.enumerated().reversed() + [(keys.firstIndex(of: "chats") ?? 0, "chats")] {
            let place = CGPoint(x: left + 4 + (width - 8) * (CGFloat(index) + 0.5) / CGFloat(keys.count), y: bar.y + size.height - 40)
            for type in [LoomInputEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(LoomInputEvent(type: type, locationInWindow: place, timestamp: ProcessInfo.processInfo.systemUptime, window: window))
            }
            print("check-tabs: \(key): \(shell.page == key ? "opened" : "FAILED, still \(shell.page)")")
        }
    }
}
// MARK: - End of the Mac's look ------------------------------------------------------------------------------------

// MARK: - Reading and live status (branch mac6-reading) -------------------------------------------------------------
// Drafts (ChatDrafts.swift): each chat keeps its own text and reply; the composer changes with the chat.
let drafts = ChatDrafts(account: account, pane: pane)
drafts.readText = { pane.field.text }
drafts.writeText = { pane.field.set($0) }
drafts.readContent = { pane.field.content }
drafts.writeContent = { pane.field.set($0) }
pane.onWillSwitch = { drafts.willLeave() }
pane.onSwitch = { id in drafts.didOpen(id) }
pane.onEditDraft = { drafts.editing($0) }
do {
    pane.field.onChange { _ in
        // After the document's own step: a sent text empties the field right after chatPane.send.
        DispatchQueue.main.async {
            if pane.editing == nil { drafts.editSent() }
            drafts.textChanged()
        }
    }
    let raw = account.onRawUpdate
    account.onRawUpdate = { update in raw?(update); drafts.handle(update) }
    // Closing the window or leaving it for another app keeps what was typed.
    for name in [LoomWindow.didResignKeyNotification, LoomWindow.willCloseNotification] {
        NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { _ in drafts.save() }
    }
}
// Reading (ReadingController.swift): what is on screen in the focused window becomes read, unless something covers the
// chat, Spy Mode is on or the chat's rules say otherwise.
let chatRules = ChatRules(localSettings)
chatMenu.onRule = { chatId, item in
    if chatLock?.toggles(item, chatId) == true { return }
    if !chatRules.toggle(item, chatId) { NotHere.tell("chat menu \(item) for chat \(chatId)") }
}
chatMenu.rulesOn = { chatRules.on($0) }
let reading = ReadingController(account: account, rules: chatRules)
/// The history's rows, top to bottom, with their heights (as `historyRowHeights`, in order).
var historyRowOrder: [Int] = []
func historyViewport() -> HistoryViewport? {
    guard let scroll = historyView.firstScroll() else { return nil }
    let messages = history.messageRows
    var viewport = HistoryViewport(rows: historyRowOrder.map { .init(key: $0, message: messages[$0], height: historyRowHeights[$0] ?? 0) },
                                   offset: scroll.scrollOffset.y, height: scroll.frame.height, top: history.topInset, bottom: history.bottomInset)
    // The scroll offset counts rows Loom has not measured yet by a guess: the row it has on screen is what is true.
    if let place = historyView.scrollPosition(), let key = place.key.asDouble { viewport.anchor(key: Int(key), at: place.offset) }
    return viewport
}
reading.isWatching = {
    windowLock?.isLocked != true && window.isKeyWindow && shell.detail == nil && !viewer.isOpen && !actions.modal.isOpen && !actions.share.isOpen && !historyView.isHidden
}
reading.viewport = { history.thread?.isApart == true ? nil : history.chatId.flatMap { chat in historyViewport().map { (chat, history.thread, $0) } } }
do {
    let rows = history.onRows
    history.onRows = { value in
        historyRowOrder = (value.asList ?? []).compactMap { row in
            if case let .record(r) = row { return r["k"]?.asDouble.map { Int($0) } }
            return row.asDouble.map { Int($0.truncatingRemainder(dividingBy: 4_294_967_296)) }
        }
        rows?(value)
        reading.setNeedsUpdate()
    }
    let scroll = historyView.onScroll
    historyView.onScroll = { element in scroll?(element); reading.setNeedsUpdate() }
    NotificationCenter.default.addObserver(forName: LoomWindow.didBecomeKeyNotification, object: window, queue: nil) { _ in reading.setNeedsUpdate() }
    voice.onStart = { chat, id in reading.played(chatId: chat, messageId: id) }
}
// Typing and recording: others' (ChatActivities) in the chat list and the open chat's header, the user's own
// (ActivitySender) told to the open chat.
let activities = ChatActivities()
func activityText(_ chat: ChatSummary) -> ChatActivityText? {
    activityText(chat.id, activities.activities(chat.id), isPrivate: chat.type == "chatTypePrivate" || chat.type == "chatTypeSecret")
}
func activityText(_ chat: Int64, _ now: [ChatActivities.Activity], isPrivate: Bool = false) -> ChatActivityText? {
    ChatActivityText.resolve(now, isPrivate: isPrivate, strings: strings) { id, compact in
        if let user = account.store.users[id] { return compact && !user.firstName.isEmpty ? user.firstName : user.name }
        return account.store.chats[id]?.title ?? ""
    }
}
chatList.activity = { activityText($0) }
pane.activity = { activityText($0) }
pane.activityColor = { appTheme.palette["accent"].hex }
activities.onChange = { id in
    chatList.setNeedsUpdate()
    if id == pane.chatId { pane.update() }
}
do {
    let layers = listView.hostedLayers
    listView.hostedLayers = { element in
        guard element.style.image.hasPrefix(ChatListActivityLayer.prefix) else { return layers?(element) }
        return ChatListActivityLayer { selected in
            let c = selected ? appTheme.palette.listSelectionText : appTheme.palette["grayIcon"]
            return .init(r: c.r, g: c.g, b: c.b, a: c.a)
        }
    }
}
let typing = ActivitySender(account: account)
typing.allows = { chatRules.sendsTyping($0) }
/// The composer's text when the app last put it there itself (a draft, a message to edit): that is not typing.
var composerSet = ""
do {
    let write = drafts.writeText, writeContent = drafts.writeContent
    drafts.writeText = { composerSet = $0; write($0) }
    drafts.writeContent = { composerSet = $0.text; writeContent($0) }
    let willSwitch = pane.onWillSwitch
    pane.onWillSwitch = { typing.stop(); willSwitch?() }
    pane.field.onChange { content in
        guard pane.editing == nil, pane.place != .scheduled, let chat = pane.writeChatId else { return }
        let text = content.text
        if text == composerSet, !text.isEmpty { return }
        composerSet = ""
        typing.typed(text, in: chat, topic: pane.place?.sendTopic)
    }
    let raw = account.onRawUpdate
    account.onRawUpdate = { update in raw?(update); activities.handle(update) }
}
// The connection pill over the chat list (main.connecting.loom, MainConnectingController's place: 20 from the left,
// 12 above the tab capsule's 64 points; the document keeps 20 points around the pill).
//   --connection <WaitingForNetwork|ConnectingToProxy|Connecting|Updating> [--connection-hover]
let connecting = ConnectingStatus(strings: strings)
let connectingLibraries = Screens.declarations(["mainShell", "motion", "ui"])
connecting.install(into: connectingLibraries)
let connectingView: LoomView = {
    let document: Document
    do { document = try Screens.compile("main.connecting", libraries: connectingLibraries) } catch { fail("main.connecting.loom: \(error)") }
    var native = context
    native.libraries = connectingLibraries
    let view = LoomView(document: document, theme: appTheme.loomTheme, environment: environment, frame: .zero, native: native, trust: .app)
    view.install(libraries: connectingLibraries)
    view.backgroundToken = "clear"
    view.passesThroughUnpainted = true
    return view
}()
let connectingHost = FloatingHost(connectingView) { size in
    CGRect(x: shell.listX, y: size.height - 64 - 12 - 40 - 20, width: min(340, max(80, shell.listWidth)), height: 80)
}
connectingView.isHidden = connecting.text == nil
connecting.onChange = {
    connectingView.isHidden = connecting.text == nil || !shell.showsList
    connectingHost.relayout()
}
shell.overlays = [connectingHost] + shell.overlays
do {
    let raw = account.onRawUpdate
    account.onRawUpdate = { update in raw?(update); connecting.handle(update) }
    if let state = option("--connection") {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            connecting.handle(TDObject("updateConnectionState", ["state": ["@type": "connectionState" + state]]))
            if flag("--connection-hover") { _ = connectingView.handle("hover", [.bool(true)]) }
        }
    }
}
// Opening a chat at its first unread message, under the "Unread messages" row (the Mac's .unread position): the
// messages around the last read one are loaded, and nothing counts as read until the history stands there.
var openingChat = 0
func stopOpeningAtUnread() {
    openingChat += 1
    reading.isHeld = false
}
func openAtUnread(_ id: Int64) {
    stopOpeningAtUnread()
    guard let chat = account.store.chats[id], chat.unreadCount > 0, chat.lastReadInboxId > 0 else { return }
    let turn = openingChat
    reading.isHeld = true
    Task { @MainActor in
        if history.loadsFromServer { await history.pager.jump(id, to: chat.lastReadInboxId, before: 20, after: 60) }
        guard turn == openingChat else { return }
        history.setNeedsUpdate()
        settle(30, stood: 0)
    }
    // Scrolls to the unread row until the history really stands there (its rows may still be laid out).
    func settle(_ tries: Int, stood: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard turn == openingChat, history.chatId == id, history.thread == nil else { return }
            if tries > 0, let viewport = historyViewport(), !viewport.rows.isEmpty {
                if let key = history.unreadRowKey, viewport.rows.contains(where: { $0.key == key }) {
                    if !viewport.stands(at: key) { scrollHistory(toRow: key, offset: history.topInset); settle(tries - 1, stood: 0); return }
                    // Three times in a row: past the moment scrollHistory lets the history go again.
                    if stood < 2 { settle(tries - 1, stood: stood + 1); return }
                } else if history.pager.hasNewer(id) { settle(tries - 1, stood: 0); return }
            } else if tries > 0 { settle(tries - 1, stood: 0); return }
            reading.isHeld = false
            reading.setNeedsUpdate()
            loadNewerIfNeeded()
        }
    }
}
/// The next page once the end of a part of the past comes near; the rows on screen stay where they are.
func loadNewerIfNeeded() {
    if topics.pager != nil { loadNewerInTopic(); return } // mac7-topics
    guard !reading.isHeld, history.thread == nil, let chat = history.chatId, history.pager.hasNewer(chat), let scroll = historyView.firstScroll(),
          scroll.maxScrollOffset - scroll.scrollOffset.y < 600 else { return }
    Task { @MainActor in
        await history.pager.loadNewer(chat) {
            guard history.chatId == chat, let place = historyView.scrollPosition() else { return }
            historyView.setScrollPosition(place)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { historyView.setScrollPosition(nil) }
        }
    }
}
func showNewestMessages(_ chat: Int64) {
    Task { @MainActor in
        await history.pager.showNewest(chat)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard history.chatId == chat, let key = history.bottomRowKey else { return }
            scrollHistory(toRow: key, offset: shell.chatFrame.height - history.bottomInset)
        }
    }
}
do {
    let didSwitch = pane.onSwitch
    pane.onSwitch = { id in didSwitch?(id); if let id { openAtUnread(id) } }
    let scroll = historyView.onScroll
    historyView.onScroll = { element in scroll?(element); loadNewerIfNeeded() }
    let down = downView.onEmit
    downView.onEmit = { name, args in
        if name == "down", topics.pager?.hasNewer == true { showNewestInTopic(); return } // mac7-topics
        if name == "down", history.thread == nil, let chat = history.chatId, history.pager.hasNewer(chat) { showNewestMessages(chat); return }
        down?(name, args)
    }
    let raw = account.onRawUpdate
    account.onRawUpdate = { update in
        raw?(update)
        // A message sent from the past shows with the newest ones.
        guard history.thread == nil, update.type == "updateNewMessage", let message = update.object("message"), message.object("sending_state") != nil,
              let chat = message.int("chat_id"), chat == history.chatId, history.pager.hasNewer(chat) else { return }
        showNewestMessages(chat)
    }
}
// The buttons to unread mentions and reactions (chat.screen.layout.loom's slots over the scroll-to-bottom button).
let navigateView = makeView("alkugram.chat.navigate")
navigateView.passesThroughUnpainted = true
do {
    let c = appTheme.palette["background"]
    navigateView.runtime.set("tint", .list([.double(c.r), .double(c.g), .double(c.b), .double(0.4)]))
}
let navigateHost = FloatingHost(navigateView) { CGRect(origin: .zero, size: $0) }
shell.overlays = [navigateHost] + shell.overlays
/// AlkuGram: the first unread message is above what shows (AlkuGramChats+Host.swift).
var showsToUnread = false
func layoutNavigation() {
    let size = shell.bounds.size
    navigateView.runtime.set("w", .double(Double(size.width)))
    navigateView.runtime.set("h", .double(Double(size.height)))
    guard shell.detail == nil, !shell.chatIsCovered, history.thread == nil, let chat = history.chatId.flatMap({ account.store.chats[$0] }) else { navigateView.runtime.set("buttons", .list([])); return }
    navigateView.runtime.set("buttons", .list(ChatNavigation.buttons(
        mentions: chat.unreadMentionCount, reactions: chat.unreadReactionCount, unread: chat.unreadCount, scrollerShown: historyScrolledUp, toUnread: showsToUnread,
        x: shell.chatFrame.maxX - 64, scrollerY: shell.chatFrame.maxY - shell.inputHeight - 6 - 64, strings: strings).map(\.record)))
}
shell.onDetail = { layoutNavigation() }
/// The last mention and reaction gone to: the next click goes on from there while they stay unread (Spy Mode).
var navigatedTo: [String: Int64] = [:]
func navigateToUnread(_ kind: String) {
    guard let chat = history.chatId else { return }
    Task { @MainActor in
        guard let id = await history.pager.firstUnread(chat, reactions: kind == "reactions", after: navigatedTo["\(kind):\(chat)"] ?? 0),
              history.chatId == chat else { return }
        navigatedTo["\(kind):\(chat)"] = id
        revealMessage(id)
    }
}
navigateView.onEmit = { name, args in
    guard let kind = args.first?.asString, let chat = history.chatId else { return }
    if name == "navigate", kind == "unread" { backToUnread(); return }
    if name == "navigate" { navigateToUnread(kind) }
    if name == "navigateAll" { history.pager.readAll(chat, reactions: kind == "reactions") }
}
do {
    let layout = onChatActionsLayout
    onChatActionsLayout = { layout?($0); layoutNavigation() }
    let change = account.onChange
    account.onChange = { type in
        change?(type)
        switch type {
        case "updateChatUnreadMentionCount", "updateMessageMentionRead", "updateChatUnreadReactionCount", "updateMessageUnreadReactions", "updateChatReadInbox":
            layoutChatActions()
        default: break
        }
    }
}
// A message that was not sent: its mark asks whether to send it again or delete it (ChatMessageResend).
let failedView = makeView("alkugram.chat.failed")
let failedHost = FloatingHost(failedView) { CGRect(origin: .zero, size: $0) }
failedView.isHidden = true
shell.overlays += [failedHost]
var failedAsked: (chat: Int64, id: Int64)?
func closeFailedQuestion() {
    failedAsked = nil
    failedView.runtime.set("q", .record(["open": .bool(false), "title": .string(""), "info": .string(""), "delete": .string(""), "resend": .string(""), "retry": .bool(true)]))
    failedView.isHidden = true
}
func askAboutFailed(_ chat: Int64, _ id: Int64) {
    guard let message = account.history.messages(chat).first(where: { $0.id == id }), message.delivery == .failed else { return }
    let why = ChatSendFailure(message.failure, chat: account.store.chats[chat], strings: strings)
    failedAsked = (chat, id)
    let size = shell.bounds.size
    failedView.runtime.set("w", .double(Double(size.width)))
    failedView.runtime.set("h", .double(Double(size.height)))
    failedView.isHidden = false
    failedView.runtime.set("q", .record([
        "open": .bool(true), "title": .string(strings("Alert.SendError.Header")), "info": .string(why.text),
        "delete": .string(strings("Alert.SendError.Delete")), "resend": .string(strings("Alert.SendError.Resend")), "retry": .bool(why.allowsRetry),
    ]))
}
failedView.onEmit = { name, args in
    guard name == "failed", let asked = failedAsked else { return }
    closeFailedQuestion()
    switch args.first?.asString {
    case "resend": account.resend(asked.chat, [asked.id])
    case "delete":
        if demo { print("alkugram: demo: delete the failed message \(asked.id)") } else { account.deleteMessages(asked.chat, [asked.id], revoke: false) }
    default: break
    }
}
do {
    let click = historyClicks.onClick
    historyClicks.onClick = { target, row in
        let ids = target.split(separator: ":").dropFirst().compactMap { Int64($0) }
        if target.hasPrefix("failed:"), ids.count == 2 { askAboutFailed(ids[0], ids[1]); return }
        click?(target, row)
    }
    let key = window.onKey
    window.onKey = { event in
        if event.keyCode == 53, failedAsked != nil { closeFailedQuestion(); return true }
        return key?(event) ?? false
    }
    let watching = reading.isWatching
    reading.isWatching = { failedAsked == nil && watching() }
    let size = onChatActionsLayout
    onChatActionsLayout = { s in
        size?(s)
        failedView.runtime.set("w", .double(Double(s.width)))
        failedView.runtime.set("h", .double(Double(s.height)))
    }
}
// Checks (with --demo): `--long-chat` adds a chat (3900) of 400 invented messages answered as by TDLib, 250 of them
// unread; `--navigate mentions|reactions [n]` clicks that button n times; `--newest` then goes down; `--failed <code>`
// adds a message that was not sent to the open chat and asks about it.
let demoLongChat = demo && flag("--long-chat") ? DemoLongChat() : nil
if let demoLongChat {
    account.client.recorder = { demoLongChat.answer($0) ?? TDObject("error", ["code": 404, "message": "demo"]) }
    history.loadsFromServer = true
    account.store.apply(demoLongChat.chatUpdate)
}
if demo {
    func report(_ what: String) {
        guard let chat = history.chatId, let seen = historyViewport()?.seen() else { return }
        print("alkugram: \(what): shows \(seen.visible.map { $0 >> 20 }) newer below \(history.pager.hasNewer(chat)) held \(reading.isHeld)")
    }
    if demoLongChat != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 7) { report("opened") } }
    if let kind = option("--navigate") {
        for n in 0..<(option("--times").flatMap(Int.init) ?? 1) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.2 + 1.5 * Double(n)) { navigateToUnread(kind) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.5 + 1.5 * Double(n)) { report("went to \(kind) \(n + 1)") }
        }
    }
    if flag("--newest"), let chat = Optional(DemoLongChat.chat) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 7.2) { showNewestMessages(chat) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.2) { report("newest") }
    }
    if let code = option("--failed") {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard let chat = history.chatId else { return }
            let state: [String: Any] = ["@type": "messageSendingStateFailed", "can_retry": true, "error": ["@type": "error", "code": 400, "message": code]]
            account.history.insert([TDObject([
                "@type": "message", "id": Int64(99_000_000_000), "chat_id": chat, "date": Int(Date().timeIntervalSince1970), "is_outgoing": true,
                "sender_id": ["@type": "messageSenderUser", "user_id": 1000], "sending_state": state,
                "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "This one did not go", "entities": []]],
            ] as [String: Any])])
            history.setNeedsUpdate()
            if !flag("--failed-mark") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { askAboutFailed(chat, 99_000_000_000) } }
        }
    }
}
// `--live-demo` (with --demo): invented people type, record and choose stickers in the demo's chats.
if demo, flag("--live-demo") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
        func act(_ chat: Int64, _ sender: Int64, _ action: String) {
            activities.handle(TDObject("updateChatAction", ["chat_id": chat, "sender_id": ["@type": "messageSenderUser", "user_id": sender], "action": ["@type": action]]))
        }
        let open = pane.chatId ?? 0
        let privates = account.store.mainList.filter { account.store.chats[$0]?.type == "chatTypePrivate" && $0 != account.store.myId && $0 != open }
        for (chat, action) in zip(privates, ["chatActionTyping", "chatActionRecordingVoiceNote", "chatActionUploadingPhoto", "chatActionChoosingSticker"]) { act(chat, chat, action) }
        if account.store.chats[open]?.type == "chatTypePrivate" { act(open, open, option("--live-action") ?? "chatActionTyping") }
        else { act(open, 2001, option("--live-action") ?? "chatActionTyping") }
    }
}
// Checks: `--then-open <chat id>` switches to another chat 0.8 s after `--draft` put its text in the composer, and
// `--then-back` returns; both print the composer's length, so a text carried into another chat shows.
if let thenOpen = option("--then-open").flatMap(Int64.init) {
    let first = 1.8
    func composerLine() -> String {
        "chat \(pane.chatId ?? 0) composer \"\(demo ? inputView.runtime.value(of: "draft")?.asString ?? "" : "…")\""
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + first) {
        let back = pane.chatId
        print("alkugram: before switching: \(composerLine())")
        openChat(thenOpen)
        LoomTransaction.flush()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            print("alkugram: after switching: \(composerLine())")
            guard flag("--then-back"), let back else { return }
            openChat(back)
            LoomTransaction.flush()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { print("alkugram: back: \(composerLine())") }
        }
    }
}
// MARK: - End of reading and live status

// MARK: - Mac parity gaps (branch mac5-polish) ----------------------------------------------------------------------
// ui.shake in the settings pages: the folder editor's empty or too long name, its empty list of chats.
//   --folder-edit new --folder-try <name> [--shot-early <seconds>]  names the folder (- : no name) and presses Done
settingsUI.onShake = { id in
    let shaken = settingsDetail.top.map { Shake.field($0, id, red: appTheme.palette["redUI"]) } ?? false
    print("alkugram: settings: shake \(id)\(shaken ? "" : " (not on screen)")")
    LoomTransaction.flush()
}
if let name = option("--folder-try") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        let title = name == "-" ? "" : name
        folderEditorView?.runtime.set("title", .string(title))
        folderEditorView?.handle("input", [.string("name"), .string(title), .list([])])
        settingsBar.onEmit?("done", [])
        LoomTransaction.flush()
    }
}
// The profile's Share opens the share modal with the profile's link; its call buttons are
// set with the calls below.
//   --profile <id> --profile-action share [--share-pick <chat id> --confirm (demo mode only)]   --profile-action call|video   --header-call
do {
    let act = profile.onAction
    profile.onAction = { id, chatId in
        switch id {
        case "share":
            print("alkugram: profile action share for \(chatId)")
            guard let link = profile.shareLink() else { print("alkugram: profile share: no link"); return }
            actions.shareLink(link)
            if let pick = sharePickAtStart.flatMap(Int64.init) {
                actions.share.toggle(pick)
                if confirmAtStart, demo { actions.share.send("") }
            }
        default: act?(id, chatId)
        }
    }
    let unbuilt = tabPages.onUnbuilt
    tabPages.onUnbuilt = { what in
        if what == "recentCalls.call" || what == "recentCalls.newCall" { actions.explainCalls(strings("PeerInfo.Action.Call", fallback: "Call")) } else { unbuilt?(what) }
    }
}
if flag("--header-call") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { pane.button("call"); LoomTransaction.flush() } }
// The video viewer's speed menu (the Mac's showOptionsMenu: a slider from 0.2 to 2.5, the speed, Set to Default),
// full screen (F, the panel's button, Escape) and the panel hiding a second after the pointer rests.
//   --viewer <id> [--viewer-rate <speed>] [--viewer-options] [--viewer-slide <speed>] [--viewer-fullscreen] [--viewer-idle]
let viewerMenuTheme = AppTheme(palette: Palette.builtIn("nightAccent") ?? palette, scale: scale)
let viewerMenus = NativeMenus(window: window, view: shell, style: {
    LoomMenuPresenter.Style(backdrop: .blur, dark: true, fill: LoomTheme.rgb(0x2B2B2B, 0.96))
}) {
    let view = LoomView(document: nativeMenuDocument, theme: viewerMenuTheme.loomTheme, environment: environment, frame: .zero, native: context, trust: .app)
    view.install(libraries: libraries)
    view.backgroundToken = "clear"
    return view
}
viewerMenus.enabled = !inWindowMenus
do {
    let windows = extraMenuWindows
    extraMenuWindows = { windows() + viewerMenus.windows }
    let options = MenuOverlay()
    options.native = viewerMenus
    viewer.optionsOpen = { viewerMenus.isOpen }
    viewerMenus.onSlide = { value in
        let rate = MediaViewer.snappedRate(value)
        viewer.playbackRate = rate
        viewerMenus.update("rate", ["value": .double(rate)])
        viewerMenus.update("speed", ["title": .string(MediaViewer.rateText(rate))])
        LoomTransaction.flush()
    }
    viewer.onOptions = {
        let rate = viewer.playbackRate
        var items = [MenuItem("rate", "", "", kind: .info), MenuItem("speed", "", MediaViewer.rateText(rate), kind: .info)]
        if rate != 1 { items += [MenuItem("line", "", "", kind: .separator), MenuItem("reset", "PlaybackSpeed.SetToDefault", "Set to Default")] }
        // The Mac's qualities (GalleryVideoLoomLibrary.showOptionsMenu), "Auto" and those the video has.
        let qualities = viewer.qualities, chosen = viewer.quality.key
        if !qualities.isEmpty {
            items += [MenuItem("qualityLine", "", "", kind: .separator), MenuItem("quality:auto", "Video.Quality.Auto", "Auto")]
            items += qualities.map { MenuItem("quality:\($0.key)", "", $0.title) }
        }
        let checked = "quality:" + (chosen.map(String.init) ?? "auto")
        viewerMenus.fields = [checked: ["check": .bool(true)], "rate": ["kind": .string("slider"), "value": .double(rate), "min": .double(0.2), "max": .double(2.5)]]
        var place = CGPoint(x: shell.bounds.midX, y: shell.bounds.midY)
        if let badge = viewerVideoPanel.element(id: "options") {
            let r = viewerVideoPanel.convert(viewerVideoPanel.rect(of: badge), to: shell)
            place = CGPoint(x: r.minX, y: r.maxY + 4)
        }
        if inWindowMenus {
            // No popups: the badge goes through the usual speeds.
            viewer.playbackRate = [1, 1.5, 2, 0.5].first { $0 > rate } ?? (rate >= 2 ? 0.5 : 1)
            guard !qualities.isEmpty else { return }
            items = items.filter { $0.id.hasPrefix("quality:") }
        }
        options.open(items, at: place, in: shell.bounds.size, title: { menuTitle($0) + (inWindowMenus && $0.id == checked ? " ✓" : "") }) { id in
            if id == "reset" { viewer.playbackRate = 1 }
            if id.hasPrefix("quality:") { viewer.choose(VideoQuality(setting: String(id.dropFirst(8)))) }
        }
    }
    var wentFull = false, seenFull = false
    viewer.onFullscreen = { on in
        viewerHost.fullscreen = on
        seenFull = false
        if on { wentFull = !FullScreen.isOn; FullScreen.set(true) } else if wentFull { wentFull = false; FullScreen.set(false) }
    }
    let size = viewerHost.onSize
    viewerHost.onSize = { value in
        size?(value)
        guard viewer.fullscreen else { return }
        if FullScreen.isOn { seenFull = true } else if seenFull {
            // The desktop took the window out of full screen.
            wentFull = false
            DispatchQueue.main.async { viewer.leftFullscreen() }
        }
    }
    let pointer = window.onPointer
    window.onPointer = { event in
        pointer?(event)
        guard viewer.isOpen, [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp].contains(event.type) else { return }
        viewer.pointerMoved(to: viewerHost.convert(event.locationInWindow, from: nil))
        let p = viewerVideoPanel.convert(event.locationInWindow, from: nil)
        let panel = viewerVideoPanel.element(id: "controlsPanel").map { viewerVideoPanel.rect(of: $0).contains(p) } ?? false
        viewer.pointer(insideVideo: viewerVideoPanel.bounds.contains(p), insideControls: panel, press: event.type == .leftMouseDown)
    }
    let rate = option("--viewer-rate").flatMap(Double.init), slide = option("--viewer-slide").flatMap(Double.init)
    let showOptions = flag("--viewer-options"), full = flag("--viewer-fullscreen"), idle = flag("--viewer-idle")
    let left = flag("--viewer-fullscreen-leave")
    if rate != nil || showOptions || full || idle {
        DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 2 : max(1.5, after - 2))) {
            func click(_ id: String) { if let e = viewerVideoPanel.element(id: id) { viewerVideoPanel.tap(e) } else { print("alkugram: viewer: no \(id)") } }
            if let rate { viewer.playbackRate = rate }
            if full { click("toggleFullscreen") }
            LoomTransaction.flush()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if left { _ = viewer.key(53, characters: "") }
                if showOptions { click("options") }
                if let slide { viewerMenus.onSlide?(slide) }
                if idle { viewer.pointer(insideVideo: true, insideControls: false) }
                LoomTransaction.flush()
                print("alkugram: viewer: speed \(viewer.playbackRate), window full screen \(FullScreen.isOn)")
            }
        }
    }
}
// The full reaction picker behind the reaction strip's expand button (ReactionPicker, the Mac's entertainment.emojies.loom).
//   --menu last --menu-react more   opens it; then --reaction-search <text>, --reaction-pick <emoji> (demo mode and Saved Messages only)
//   --strip-scroll <points>         scrolls the strip sideways first
let reactionPicker = ReactionPicker(account: account, panel: entertainment)
reactionPicker.onOpenSet = { entertainment.onOpenSet?($0) }
reactionPicker.onPremium = { entertainment.onPremium?() }
reactionPicker.copy = { text in TextClipboard.copy(text) }
let reactionLibraries = Screens.declarations(["emojies", "motion", "ui"])
reactionPicker.install(into: reactionLibraries)
/// The picker's menus and its offer of Premium; the window's modals show them (connected where `app` is made).
let reactionUI = SettingsUILibrary()
reactionUI.install(into: reactionLibraries)
let reactionPickerView: LoomView = {
    let document: Document
    do { document = try Screens.compile("entertainment.emojies", libraries: reactionLibraries) } catch { fail("entertainment.emojies.loom: \(error)") }
    var native = LoomUIContext(theme: theme, localize: { strings($0) })
    native.makeGlass = { MacGlass($0) }
    native.libraries = reactionLibraries
    let view = LoomView(document: document, theme: theme, environment: environment, frame: CGRect(origin: .zero, size: ReactionPicker.size), native: native, trust: .app)
    view.install(libraries: reactionLibraries)
    view.backgroundToken = "clear"
    view.runtime.set("width", .double(Double(ReactionPicker.size.width)))
    // The Mac's fill where its glass has no blur to offer (ReactionsPopup.material): Loom's glass on Linux does not take
    // a grey tint, so the picker would show the chat through its rows.
    view.runtime.set("popupMaterial", .string("plain"))
    view.hostedLayers = { reactionPicker.hostedLayer($0) }
    view.onScroll = { [weak view] element in view?.runtime.set("offset", .double(Double(element.scrollOffset.y))) }
    return view
}()
reactionPicker.topRow = { reactionPickerView.topRow() }
reactionPicker.onScroll = { key, offset in
    reactionPickerView.scrollList(to: .string(key), offset: offset)
}
let reactionPickerOverlay = makeView("alkugram.reactions.picker")
reactionPickerOverlay.isHidden = true
reactionPickerOverlay.media = { element, _ in element.style.image == "reactionPicker:page" ? embedded("reactionPicker", reactionPickerView) : nil }
reactionPickerOverlay.onEmit = { name, _ in if name == "picker" { reactionPicker.close() } }
shell.overlays = shell.overlays + [reactionPickerOverlay]
/// The glass of the reaction picker in the open theme.
func reactionGlass() -> Value {
    let c = appTheme.palette["background"], t = appTheme.palette["text"]
    let f = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b < 0.5 ? 0.1 : 0.02
    let mix = RGBA(c.r + (t.r - c.r) * f, c.g + (t.g - c.g) * f, c.b + (t.b - c.b) * f)
    return .list([.double(mix.r), .double(mix.g), .double(mix.b), .double(0.92)])
}
/// Presses and releases the pointer at a point of a view (for checks: it goes through the document's hit testing).
func pointerClick(_ view: LoomView, at p: CGPoint) {
    let place = view.convert(p, to: nil)
    for type in [LoomInputEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = LoomInputEvent(type: type, locationInWindow: place, timestamp: ProcessInfo.processInfo.systemUptime, window: view.window)
        if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
    }
    LoomTransaction.flush()
}
//   --strip-click <x>  clicks the strip at x points from its capsule's left end
if let x = option("--strip-click").flatMap(Double.init) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { if let strip = nativeMenus.strip { pointerClick(strip, at: CGPoint(x: 10 + x, y: 25)) } }
}
let stripScroll = option("--strip-scroll").flatMap(Double.init)
do {
    let makeStrip = nativeMenus.makeStrip
    nativeMenus.makeStrip = {
        let view = makeStrip?() ?? LoomView(document: Document(), frame: .zero)
        view.hostedLayers = { reactionPicker.hostedLayer($0) }
        if let stripScroll {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                // A mouse wheel over the strip, as GTK would send it.
                view.scrollWheel(with: LoomInputEvent(type: .scrollWheel, locationInWindow: CGPoint(x: 100, y: 25), timestamp: ProcessInfo.processInfo.systemUptime,
                                                      window: view.window, scrollingDeltaY: -CGFloat(stripScroll)), at: CGPoint(x: 100, y: 25))
                LoomTransaction.flush()
                print("alkugram: strip scrolled to \(view.runtime.value(of: "sx")?.asDouble ?? 0)")
            }
        }
        return view
    }
    let menuStarts = actions.onReactions
    actions.onReactions = { reactions in
        menuStarts?(reactions)
        entertainment.customEmoji.load(reactions.all.compactMap(MessageReactions.customId))
    }
}
let reactionSearchAtStart = option("--reaction-search")
let reactionPickAtStart = option("--reaction-pick")
/// Where the reaction that is being picked stands in the window: the pointer in the full picker (a flight starts there).
var pickedReaction: CGPoint?
actions.onMoreReactions = { reactions, put in
    let react: (String, Bool) -> Void = { key, big in
        pickedReaction = window.pressed.map { shell.convert($0, from: nil) }
        put(key, big)
        pickedReaction = nil
    }
    let strip = menu.strip.bar.width > 0 ? menu.strip : nativeMenus.expandedStrip // a menu without room for a popup is drawn in the window
    LiveRestyle.apply(appTheme.loomTheme, to: reactionPickerView)
    reactionPicker.open(reactions, over: strip.bar, visible: strip.visible, in: shell.bounds.size, react: react)
    // --reaction-scroll <row id>: the picker scrolled to a row (pack_<id>)
    if let row = option("--reaction-scroll") { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { reactionPicker.onScroll?(row, 0); LoomTransaction.flush() } }
    print("alkugram: reaction picker: \(reactions.all.count) reactions, custom emoji \(reactions.allowsCustom ? "allowed" : "not allowed")")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
        if let reactionSearchAtStart {
            reactionPickerView.runtime.set("query", .string(reactionSearchAtStart))
            _ = reactionPickerView.handle("queryChanged", [.string(reactionSearchAtStart)])
            DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 0 : 0.6)) {
                print("alkugram: reaction search \(reactionSearchAtStart): \((reactionPicker.found ?? []).joined(separator: " "))")
            }
        }
        if let reactionPickAtStart {
            guard demo || pane.chatId == account.store.myId else { print("alkugram: --reaction-pick is for demo mode and Saved Messages only"); return }
            if let cell = reactionPickerView.element(id: "a.reactions_popular." + reactionPickAtStart) ?? reactionPickerView.element(id: "a.reactions_recent." + reactionPickAtStart) {
                reactionPickerView.tap(cell)
                if !demo, let chatId = pane.chatId, let id = menuAtStart?() {
                    // What the server says of the message a moment later.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                        Task { @MainActor in
                            let message = try? await account.client.request(TDObject("getMessage", ["chat_id": chatId, "message_id": id]))
                            let kinds = message?.object("interaction_info")?.object("reactions")?.objects("reactions").compactMap { $0.object("type")?.string("emoji") } ?? []
                            print("alkugram: reactions of the message now: \(kinds.joined(separator: " "))")
                        }
                    }
                }
                print("alkugram: --reaction-pick \(reactionPickAtStart): picker \(reactionPicker.isOpen ? "still open" : "closed")")
            } else { print("alkugram: --reaction-pick: no \(reactionPickAtStart) on screen") }
        }
        LoomTransaction.flush()
    }
}
func layoutReactionPicker() {
    let f = reactionPicker.frame, size = shell.bounds.size
    reactionPickerOverlay.runtime.set("w", .double(Double(size.width)))
    reactionPickerOverlay.runtime.set("h", .double(Double(size.height)))
    reactionPickerOverlay.runtime.set("tint", reactionGlass())
    reactionPickerOverlay.runtime.set("p", .record(["open": .bool(reactionPicker.isOpen), "x": .double(Double(f.minX)), "y": .double(Double(f.minY)),
                                                    "w": .double(Double(f.width)), "h": .double(Double(f.height))]))
}
reactionPicker.onChange = {
    if reactionPicker.isOpen {
        reactionPickerView.runtime.set("query", .string(""))
        reactionPickerView.runtime.set("selectedCategory", .string(""))
        reactionPickerView.runtime.set("searchFocused", .bool(false))
        reactionPickerView.runtime.set("activeTab", .string("recent"))
        reactionPicker.onScroll?("reactions_popular", 46)
        reactionPickerOverlay.isHidden = false
        layoutReactionPicker()
        _ = reactionPickerView.handle("playAppearance", [reactionPicker.carried, .bool(true)])
    } else {
        layoutReactionPicker()
        window.makeFirstResponder(nil)
        // The panel fades out first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { reactionPickerOverlay.isHidden = !reactionPicker.isOpen }
    }
}
do {
    let key = window.onKey
    window.onKey = { event in
        guard reactionPicker.isOpen else { return key?(event) ?? false }
        if event.keyCode == 53 {
            // The search first (the document's `key` handler), then the picker.
            if reactionPicker.found != nil {
                _ = reactionPickerView.handle("scrollup")
            } else { reactionPicker.close() }
            return true
        }
        // Typing goes to the search field (`meta typeFocus`).
        if let field = reactionPickerView.textInputResponder(id: "searchField"), window.firstResponder !== field,
           let text = event.characters, let first = text.unicodeScalars.first, first.value >= 0x20, first.value != 0x7F,
           event.modifierFlags.intersection([.control, .command, .option]).isEmpty {
            startTyping(reactionPickerView, "searchField", event)
            return true
        }
        return false
    }
    let size = shell.onChatSize
    shell.onChatSize = { value in
        size?(value)
        if reactionPicker.isOpen { reactionPicker.close() }
    }
}
// Mute Until...: the Mac's date picker (app.date_picker.loom with calendar.picker.loom) over the window.
//   --chat-menu --chat-menu-hover mute/sound   --list-menu <id> --list-menu-pick mute/muteUntil   (submenu rows by path)
//   --date-calendar  opens the month calendar   --date-pick <days>  picks the day so many days ahead   --date-done  confirms (demo mode only)
let dateSelector = DateSelector(strings: strings)
let dateLibraries = Screens.declarations(["dateSelector", "account", "navigate", "ui"])
dateSelector.install(into: dateLibraries)
let calendarLibraries = Screens.declarations(["calendarPicker", "ui"])
dateSelector.installCalendar(into: calendarLibraries)
func makeDateView(_ name: String, _ libraries: LoomLibraries, _ size: CGSize) -> LoomView {
    let document: Document
    do { document = try Screens.compile(name, libraries: libraries) } catch { fail("\(name).loom: \(error)") }
    var native = LoomUIContext(theme: theme, localize: { strings($0) })
    native.makeGlass = { MacGlass($0) }
    native.libraries = libraries
    let view = LoomView(document: document, theme: theme, environment: environment, frame: CGRect(origin: .zero, size: size), native: native, trust: .app)
    view.install(libraries: libraries)
    view.backgroundToken = "clear"
    return view
}
let datePickerView = makeDateView("app.date_picker", dateLibraries, CGSize(width: 330, height: 70))
let dateCalendarView = makeDateView("calendar.picker", calendarLibraries, CGSize(width: 300, height: 300))
let dateOverlay = makeView("alkugram.date.picker")
dateOverlay.isHidden = true
dateOverlay.media = { element, _ in
    switch element.style.image {
    case "date:picker": return embedded("datePicker", datePickerView)
    case "date:calendar": return embedded("dateCalendar", dateCalendarView)
    default: return nil
    }
}
shell.overlays = shell.overlays + [dateOverlay]
dateOverlay.onEmit = { name, args in
    guard name == "date" else { return }
    switch args.first?.asString {
    case "close": dateSelector.close()
    case "done": _ = datePickerView.handle("primary")
    case "closeCalendar": dateSelector.closeCalendar()
    default: break
    }
}
dateSelector.onShake = { id in Shake.whole(datePickerView, id) }
var dateWasOpen = false
dateSelector.onChange = {
    let size = shell.bounds.size
    dateOverlay.runtime.set("w", .double(Double(size.width)))
    dateOverlay.runtime.set("h", .double(Double(size.height)))
    if dateSelector.isOpen, !dateWasOpen {
        for view in [dateOverlay, datePickerView, dateCalendarView] { LiveRestyle.apply(appTheme.loomTheme, to: view) }
        for (name, value) in dateSelector.state() { datePickerView.runtime.set(name, value) }
        dateOverlay.isHidden = false
        _ = datePickerView.handle("applyDay", [dateSelector.state()["start"] ?? .null])
    }
    dateWasOpen = dateSelector.isOpen
    dateOverlay.runtime.set("d", .record(["open": .bool(dateSelector.isOpen), "title": .string(dateSelector.title), "button": .string(dateSelector.button)]))
    var place = CGPoint.zero
    if let calendar = dateSelector.calendar, let anchor = datePickerView.element(id: calendar.anchor) {
        for (name, value) in dateSelector.calendarState(scale: Double(scale)) { dateCalendarView.runtime.set(name, value) }
        let r = datePickerView.convert(datePickerView.rect(of: anchor), to: shell)
        place = CGPoint(x: max(6, min(r.minX - 8, size.width - 306)), y: r.maxY + 306 <= size.height ? r.maxY + 6 : max(6, r.minY - 306))
    }
    dateOverlay.runtime.set("c", .record(["open": .bool(dateSelector.calendar != nil), "x": .double(Double(place.x)), "y": .double(Double(place.y))]))
    if !dateSelector.isOpen { dateOverlay.isHidden = true; window.makeFirstResponder(nil) }
}
let dateCalendarAtStart = flag("--date-calendar"), dateDoneAtStart = flag("--date-done")
let datePickAtStart = option("--date-pick").flatMap(Int.init)
chatMenu.onMuteUntil = { chosen in
    dateSelector.open(title: strings("ChatList.Mute.Until.Title", fallback: "Mute Until…"), button: strings("ChatList.Mute.Until.OK", fallback: "Mute"), chosen: chosen)
    if dateCalendarAtStart || datePickAtStart != nil {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if let day = datePickerView.element(id: "day") { datePickerView.tap(day) }
            if let days = datePickAtStart {
                let date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(days) * 86400)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { _ = dateCalendarView.handle("pickDay", [.int(Int(date.timeIntervalSince1970))]); LoomTransaction.flush() }
            }
            LoomTransaction.flush()
        }
    }
    if dateDoneAtStart, demo {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if let done = dateOverlay.element(id: "date.done") { dateOverlay.tap(done) }; LoomTransaction.flush() }
    }
}
do {
    let key = window.onKey
    window.onKey = { event in
        guard dateSelector.isOpen else { return key?(event) ?? false }
        switch event.keyCode {
        case 53: if dateSelector.calendar != nil { dateSelector.closeCalendar() } else { dateSelector.close() }; return true
        case 36, 76: if dateSelector.calendar == nil { _ = datePickerView.handle("primary") }; return true
        case 123 where dateSelector.calendar != nil: _ = dateCalendarView.handle("step", [.bool(false)]); return true
        case 124 where dateSelector.calendar != nil: _ = dateCalendarView.handle("step", [.bool(true)]); return true
        default: return false
        }
    }
    let size = shell.onChatSize
    shell.onChatSize = { value in size?(value); if dateSelector.isOpen { dateSelector.onChange?() } }
}
// MARK: - End of Mac parity gaps -------------------------------------------------------------------------------------

// MARK: - Stories (branch mac5-stories) ----------------------------------------------------------------------------
// The stories above the chat list (StoryStrip over the Mac's chatlist.stories-strip.loom) and the rings around the
// avatars of the list, the chat header and the profile (StoryRings).
//   --stories open|wheel   opens the strip at start (wheel: as a wheel notch up over the list does)
StoryRings.palette = { appTheme.palette }
do {
    // After the layers set before (custom emoji, typing).
    let layers = listView.hostedLayers
    listView.hostedLayers = { StoryRings.hostedLayer($0) ?? layers?($0) }
}
let storyStrip = StoryStrip(account: account, avatars: avatars, strings: strings, view: makeView("chatlist.stories-strip"))
shell.storyStrip = storyStrip.container
storyStrip.onLayout = { layout in
    listTop.runtime.set("titleX", .double(layout.titleX.map(Double.init) ?? -1))
    listTop.runtime.set("shift", .double(Double(75 * layout.progress)))
    shell.setStories(frame: layout.visible ? layout.frame : nil, progress: layout.progress)
}
/// The strip follows the column's title, the list shown and the tab.
func syncStories() {
    let title = listTop.runtime.value(of: "title")?.asString ?? ""
    let back = listTop.runtime.value(of: "back")?.asString ?? ""
    storyStrip.width = shell.listWidth
    storyStrip.kind = chatList.list == .archive ? .archive : .main
    storyStrip.enabled = shell.page == "chats" && !shell.isCompact && !AlkuGramSwitch.hideStories.isOn
    storyStrip.title = title
    storyStrip.leftInset = back.isEmpty ? 0 : 30 + StoryStrip.width(back, size: 14)
    storyStrip.update()
}
// The archive's title is set right after its list.
chatList.onList = { DispatchQueue.main.async { syncStories(); LoomTransaction.flush() } }
do {
    let changed = account.onChange
    var scheduled = false
    account.onChange = { type in
        changed?(type)
        guard ["updateChatActiveStories", "updateStoryDeleted", "updateUser", "updateSupergroup", "updateNewChat", "updateChatTitle", "updateChatPhoto", "updateOption"].contains(type),
              !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(30)) {
            scheduled = false
            syncStories()
            if type != "updateUser" { pane.update() }
        }
    }
    let avatarsChanged = avatars.onChange
    avatars.onChange = { avatarsChanged?(); storyStrip.update() }
    let select = tabBar.onSelect
    tabBar.onSelect = { key in select?(key); syncStories() }
    let size = shell.onListSize
    shell.onListSize = { value in size?(value); syncStories() }
    // The column was laid out before anyone listened, and with the folders on top it does not change afterwards: the
    // tab capsule and the top bar would keep their documents' default sizes.
    shell.onListSize?(CGSize(width: shell.listWidth, height: shell.bounds.height))
    // A search takes the whole column: the open strip closes.
    let topEmit = listTop.onEmit
    listTop.onEmit = { name, args in
        if name == "searchFocus", args.first?.isTruthy == true { storyStrip.setRevealed(false) }
        topEmit?(name, args)
    }
    let authChanged = account.onAuthState
    account.onAuthState = { state in
        authChanged?(state)
        // Both story lists (loadActiveStories, a read: no author learns of it).
        if state == .ready { Task { @MainActor in await account.loadStories(.main); await account.loadStories(.archive) } }
    }
    let scrolled = listView.onScroll
    listView.onScroll = { element in
        scrolled?(element)
        storyStrip.listScrolled(to: element.scrollOffset.y)
    }
}
storyStrip.onScrollList = { delta in
    listView.scrollWheel(with: LoomInputEvent(type: .scrollWheel, locationInWindow: .zero, timestamp: 0, window: window, scrollingDeltaY: -delta), at: CGPoint(x: 40, y: 40))
}
/// Whether a wheel event over the window belongs to the story strip: over the chat list or the strip above it.
func routeStoryScroll(_ event: LoomInputEvent) -> Bool {
    let point = event.locationInWindow
    guard shell.page == "chats", !shell.searching, shell.showsList, !shell.isCompact, shell.overlay == nil, point.x >= shell.listX, point.x < shell.listX + shell.listWidth,
          let hit = shell.hitTest(point) else { return false }
    let strip = hit.isDescendant(of: storyStrip.container)
    // The tab capsule's view covers the whole column.
    guard strip || [listView, listTop, tabBarView, foldersView].contains(where: { hit.isDescendant(of: $0) }) else { return false }
    return storyStrip.scroll(event, overStrip: strip)
}
// The tab capsule's view spans the column: unpainted, it took every click meant for the list and the strip under it.
tabBarView.passesThroughUnpainted = true
// So did the "choose a chat" view over an open chat: the header (its story ring, the title) got no click.
(shell.empty as? LoomView)?.passesThroughUnpainted = true
let storyScrollMonitor = LoomInputEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in routeStoryScroll(event) ? nil : event }
if demo {
    DispatchQueue.main.async {
        for update in DemoStories.updates() { account.stories.apply(update) }
        syncStories()
        chatList.setNeedsUpdate()
        pane.update()
    }
}
if let mode = option("--stories") {
    DispatchQueue.main.asyncAfter(deadline: .now() + (demo ? 0.8 : max(1, after - 4))) {
        guard mode == "wheel" else { storyStrip.setRevealed(true); return }
        let point = CGPoint(x: shell.listX + 60, y: 400)
        window.sendEvent(LoomInputEvent(type: .scrollWheel, locationInWindow: point, timestamp: 0, window: window, scrollingDeltaY: 1, hasPreciseScrollingDeltas: false))
    }
}
// The viewer (StoryViewer): the Mac's three documents, our two for what the Mac draws natively, over the window.
let storyTexts = HostTexts()
let stories = StoryViewer(account: account, avatars: avatars, strings: strings, texts: storyTexts)
stories.loadsFromServer = !demo
stories.scale = CGFloat(scale)
// openStory tells the author: never from a headless shot (as marksChatsOpen). The viewer does not open there either.
stories.marksStoriesOpen = shot == nil
// Nor do a reply or a reaction leave it.
stories.allowsSending = shot == nil
let storyViewer: (view: LoomView, stage: LoomView, chrome: LoomView, input: LoomView, over: LoomView, host: StoryViewerHost) = {
    // The Mac draws the viewer with its dark appearance, whatever the theme.
    // Icons at the display's own scale: the Mac's documents centre some of them in larger boxes, unscaled.
    let look = AppTheme(palette: Palette.builtIn("dark") ?? palette, scale: Double(window.backingScaleFactor))
    look.avatars = { avatars.image($0) }
    for prefix in ["storyViewer", "storyChrome", "storyInput"] { look.generated[prefix] = { [icons = look.icons] in stories.image($0, icons: icons) } }
    let theme = look.loomTheme
    let libraries = Screens.declarations(["ui", "motion", "storyViewer"])
    stories.install(into: libraries)
    func make(_ name: String, registry: LoomHostText? = nil) -> LoomView {
        let document: Document
        do { document = try Screens.compile(name, libraries: libraries) } catch { fail("\(name).loom: \(error)") }
        var native = LoomUIContext(theme: theme, localize: { strings($0) })
        native.libraries = libraries
        let view = LoomView(document: document, theme: theme, environment: environment, frame: .zero, native: native, trust: .app, hostTextRegistry: registry)
        view.install(libraries: libraries)
        if let background = document.meta["background"]?.asString { view.backgroundToken = background }
        view.hostedLayers = { stories.hostedLayer($0) }
        return view
    }
    let view = make("stories.viewer"), stage = make("alkugram.story.stage"), chrome = make("stories.viewer.chrome", registry: storyTexts.registry)
    let input = make("stories.viewer.input"), over = make("alkugram.story.over", registry: storyTexts.registry)
    for view in [chrome, input, over] { view.passesThroughUnpainted = true }
    stage.onEmit = { name, args in if name == "stage" { stories.stageEvent(args) } }
    chrome.onEmit = { name, args in stories.chromeEvent(name, args) }
    input.onEmit = { name, _ in stories.inputEvent(name) }
    over.onEmit = { name, args in if name == "over" { stories.overEvent(args) } }
    return (view, stage, chrome, input, over, StoryViewerHost(viewer: view, stage: stage, chrome: chrome, input: input, over: over))
}()
storyViewer.host.onSize = { stories.size = $0 }
stories.onLayout = { layout in
    storyViewer.host.layout = layout
    storyViewer.chrome.runtime.set("width", .double(Double(layout.story.width)))
    storyViewer.chrome.runtime.set("height", .double(Double(layout.story.height)))
}
stories.onStage = { storyViewer.stage.runtime.set("v", $0) }
stories.onChrome = { storyViewer.chrome.runtime.set($0, $1) }
stories.onInput = { _ = storyViewer.input.handle("update", [$0]) }
stories.onOver = { storyViewer.over.runtime.set("v", $0) }
stories.onClearDraft = { _ = storyViewer.over.handle("clear", []) }
stories.onFocus = { on in
    if on { _ = storyViewer.over.focusField(id: "story.reply") } else { _ = window.makeFirstResponder(nil) }
}
stories.onOpen = { open in
    shell.overlays = shell.overlays.filter { $0 !== storyViewer.host } + (open ? [storyViewer.host] : [])
    if open { storyViewer.host.frame = shell.bounds; stories.size = shell.bounds.size; storyViewer.view.runtime.set("closing", .bool(false)) }
}
stories.onSeen = { syncStories(); chatList.setNeedsUpdate(); pane.update() }
stories.onOpenChat = { chat, message in
    openChat(chat)
    if let message { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { revealMessage(message) } }
}
stories.onOpenInfo = { openProfile($0) }
stories.onOpenURL = { openLink($0) }
stories.onOpenTarget = { target in
    if target.hasPrefix("url:") { openLink(String(target.dropFirst(4))) }
    else if target.hasPrefix("mention:") { openUsername(String(target.dropFirst(8))) }
    else if target.hasPrefix("user:"), let id = Int64(target.dropFirst(5)) { openProfile(id) }
    else if ["hashtag:", "code:", "phone:", "card:"].contains(where: target.hasPrefix) { performHistoryTarget(target) }
    else { NotHere.tell("story link \(target.prefix(while: { $0 != ":" }))") }
}
/// Opens the viewer. Never on a real account from a headless shot.
func openStories(_ chatId: Int64, among chats: [Int64]? = nil) {
    guard demo || shot == nil else { print("alkugram: stories open in demo mode only for shots"); return }
    stories.open(chatId, among: chats)
}
stories.isFieldFocused = { storyViewer.over.focusedFieldId != nil }
stories.isMenuOpen = { menu.isOpen }
storyStrip.onOpen = { chatId in openStories(chatId, among: storyStrip.chatIds) }
// Rows, the header and the profile open that chat's stories only; the archive's row opens the hidden ones.
chatList.onStory = { chatId in
    if let chatId { openStories(chatId); return }
    let hidden = account.stories.list(.archive).map(\.chatId)
    if let first = hidden.first { openStories(first, among: hidden) }
}
pane.onStory = { openStories($0) }
// The profile's Posts tab; the demo's pictures go by "media:viewer:demo:story:<n>".
profile.onOpenStory = { chat, ids, story in
    guard demo || shot == nil else { return }
    stories.open(chat, posted: ids, at: story)
}
do {
    let images = ChatHistoryLibrary.viewerImages
    ChatHistoryLibrary.viewerImages = { name in
        name.hasPrefix("media:viewer:demo:story:") ? DemoStories.picture(String(name.dropFirst("media:viewer:".count))) : images?(name)
    }
}
do {
    let action = profile.onAction
    profile.onAction = { id, chatId in
        if id == "story" { openStories(chatId) } else { action?(id, chatId) }
    }
    let key = window.onKey
    window.onKey = { event in
        guard stories.isOpen, shell.overlay == nil else { return key?(event) ?? false }
        let code = Int(event.keyCode)
        if code == 53 {
            // What lies over the story closes first (the document's `escape`), then the viewer: directly, for the
            // document's own closing is lost when it has not been drawn yet.
            if stories.isPlain { stories.close() } else { _ = storyViewer.view.handle("escape", []) }
            return true
        }
        // The reply field keeps its keys.
        if stories.isFocused { return false }
        if let name = stories.keyName(code) { _ = storyViewer.view.handle("key", [.string(name)]) }
        return true
    }
}
// For demo shots: `--story <chat id>` opens a chat's stories (`--story strip:<chat id>`: going on to the strip's others),
// then `--story-keys left,right,up,down,space,esc,click:<x>:<y>,wait` presses keys, clicks and waits a second, `--story-do focus|panel|caption|privacy|react|reply|menu`
// does one of those.
if let start = option("--story") {
    if !demo { print("alkugram: --story works in demo mode only") } else {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            let strip = start.hasPrefix("strip:")
            guard let chat = Int64(strip ? String(start.dropFirst(6)) : start) else { return }
            strip ? storyStrip.onOpen?(chat) : openStories(chat)
            var delay = 0.3
            for name in (option("--story-keys") ?? "").split(separator: ",").map(String.init) {
                let codes = ["left": 123, "right": 124, "down": 125, "up": 126, "space": 49, "esc": 53]
                // `click:<x>:<y>`: a real click in the window.
                let at = name.split(separator: ":").dropFirst().compactMap { Double($0) }
                if name.hasPrefix("click:"), at.count == 2 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        for type in [LoomInputEvent.EventType.leftMouseDown, .leftMouseUp] {
                            window.sendEvent(LoomInputEvent(type: type, locationInWindow: CGPoint(x: at[0], y: at[1]), timestamp: MediaClock.now(), window: window))
                        }
                    }
                    delay += 0.3
                    continue
                }
                if name == "wait" { delay += 1; continue }
                guard let code = codes[name] else { continue }
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    _ = window.onKey?(LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: 0, window: window, keyCode: UInt16(code)))
                }
                delay += 0.15
            }
            for what in (option("--story-do") ?? "").split(separator: ",").map(String.init) {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    switch what {
                    case "focus": stories.inputEvent("focus")
                    case "panel": stories.inputEvent("likePanel")
                    case "caption": stories.toggleCaption()
                    case "privacy": stories.showPrivacy()
                    case "react": stories.react("🔥")
                    case "reply": stories.send("Nice!")
                    case "menu": stories.chromeEvent("more", [])
                    case "manage": stories.inputEvent("more")
                    case "viewers", "delete", "share", "repost", "attach": stories.inputEvent(what)
                    case "editCaption": if let item = stories.current { stories.onManage?("caption", item) }
                    case "report", "stealth", "cover": if let item = stories.current { stories.onManage?(what, item) }
                    case "hide": storyViewerFeatures?.perform("hide", stories.chatId, nil)
                    default: print("alkugram: --story-do \(what)?")
                    }
                }
                delay += 0.15
            }
        }
    }
}
// MARK: - End of stories -------------------------------------------------------------------------------------------

// MARK: - Features: each lives in its own file (Xxx+Host.swift) and gets one line here (docs/building-blocks.md).
let app = AppContext(account: account, strings: strings, avatars: avatars, window: window, shell: shell, pane: pane, history: history, actions: actions,
                     settings: settingsLibrary, menu: menu, demo: demoServer, palette: { currentPalette }) { name, libraries in
    var native = context
    native.libraries = libraries
    let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: appTheme.loomTheme, environment: environment, frame: .zero, native: native, images: customEmoji.images, trust: .app)
    view.hostedLayers = { customEmoji.hostedLayer($0) }
    view.install(libraries: libraries)
    if let background = view.runtime.document.meta["background"]?.asString { view.backgroundToken = background }
    return view
}
app.historyMotion = historyMotion
installDust(app, view: historyView)
installSwipeReply(app, view: historyView)
// What the server refuses is said, never swallowed; the demo's server refuses what its script leaves out.
actions.say = { app.modals.toast($0) }
if !demo {
    account.client.onRefused = { error in
        app.modals.toast(peerError(TDError(code: error.int("code") ?? 0, message: error.string("message") ?? ""), strings))
    }
}
app.modals.connect(reactionUI)
NotHere.show = { text in app.modals.toast(strings(StarsLibrary.notHereKey, fallback: text)) }
appStands = true
app.openChat = { openChat($0) }
app.openProfile = { openProfile($0) }
app.openSettings = { openSettings($0) }
app.pushSettingsPage = { pushSettingsPage($0, title: $1, state: $2) }
app.revealMessage = { revealMessage($0) }
app.openTab = { tabBar.select($0) }
installServerClock(app)
installAlkuGram(app) // alku1-alku: AlkuGram's own features (Sources/alkugram/AlkuGram)
installShared(app, settingsUI: settingsUI)
installPeerActions(app)
installPeers(app, profile: profile, column: profileColumn, ui: profileUI)
installContacts(app, list: contactsView, pages: tabPages)
installRecentCalls(app, list: callsView, pages: tabPages)
installCompose(app, bar: makeView("alkugram.settings.bar"))
installAdmin(app, bar: makeView("alkugram.settings.bar"), profile: profile, column: profileColumn) // mac7-admin: the Edit pages of groups and channels
installFiles(app, view: historyView, clicks: historyClicks, voice: voice)
installReactions(app, view: historyView)
installEffects(app, view: historyView, clicks: historyClicks, playback: mediaPlayback, emoji: entertainment.customEmoji, picked: { pickedReaction ?? nativeMenus.pickedReaction ?? menu.pickedReaction })
installChecklists(app, clicks: historyClicks)
installWidgets(app, view: historyView, clicks: historyClicks, profile: profile, column: profileColumn)
installPolls(app, view: historyView, clicks: historyClicks)
installCards(app, view: historyView, clicks: historyClicks, viewer: viewer) { chat, story in
    // Seeing a story is told to its author: never from a shot of a real account.
    guard demo || shot == nil else { print("alkugram: stories open in demo mode only for shots"); return }
    stories.open(chat, posted: [story], at: story)
} call: { user, video in
    // Nor does a shot ring anyone.
    guard demo || shot == nil else { print("alkugram: calls start in demo mode only for shots"); return }
    calls.start(userId: user, video: video)
}
// mac6-search: the list's search, the quick switcher, the search in a chat and its calendar; links.
installSearch(app, search: chatSearch, results: searchView, top: listTop, header: headerView)
installDownloads(app, search: chatSearch, results: searchView)
installTopics(app) // mac7-topics: comments, reply threads, forum topics, Saved Messages by chat, channel messages
MainActor.assumeIsolated { installChatFrame(app) } // cmp1-header: what the bars above and under the chat open
installTopicStrip(app) // cmp1-header: a forum's topics inside its chat
installCommunities(app) // mac7-topics: communities
installLinks(app, theme: appTheme)
installStickers(app) // mac6-stickers: after the links, which open its set window
installPlayer(app, voice: voice, theme: appTheme)
installRoundPip(app, voice: voice)
installSingleTimeMedia(app, voice: voice)
installMediaControls(app, voice: voice) // mac8-rest
installTranscription(app, theme: appTheme)
installRecording(app, typing: typing, stopPlayback: { voice.pause() }, theme: appTheme)
installProxy(app)
installOtherAccounts(app) // mac9-extra: notifications from the accounts that are not open
installSecurity(app)
installSettingsPages(app)
installLanguages(app, sign: authFlow, pages: tabPages)
MainActor.assumeIsolated { installHiddenChats(app) } // before the passcode, whose Ctrl+L it takes first
MainActor.assumeIsolated { installLockdown(app) } // after the hidden chats: it answers for its own row of the privacy page
MainActor.assumeIsolated { installPasscode(app) } // with the keys of the encrypted databases (Encryption+Host)
installGeneral(app)
installCallDevices(app) // mac9-extra
installFolderSharing(app)
installComposer(app, input: inputView)
MainActor.assumeIsolated { installAccessory(app, input: inputView) } // mac7-text
installSettingsSearch(app)
let preview = installPreview(app)
let photoEditors = installPhotoEditor(app, preview: preview)
installStickerMaker(app)
installAvatarConstructor(app)
installQRStudio(app)
installStoryPosting(app, editors: photoEditors, strip: storyStrip) // mac7-post: new stories, managing yours
installStoryViewer(app, strip: storyStrip, share: shareView, report: modalView, preview: preview) // mac9-canvas
installStoryRecording(app) // mac10-last: voice and round messages in reply to a story
MainActor.assumeIsolated { installFormatting(app, input: inputView, preview: preview) } // mac7-text
MainActor.assumeIsolated { installSpelling(app, input: inputView) } // mac9-extra
MainActor.assumeIsolated { installEmojiSwap(app, input: inputView) } // alku3-rest2
installChatState(app, preview: preview)
adminHost?.installLog() // mac7-admin: Recent Actions, after ChatState took the header's ⋯
installSecretChats(app, profile: profile)
let attach = installAttach(app, preview: preview)
installCamera(app, attach: attach, preview: preview) // mac9-tail
installLiveLocation(app, attach: attach) // mac9-tail
installForwards(app) // mac9-tail
installStars(app, clicks: historyClicks, pages: tabPages, profile: profile, column: profileColumn, profileLibraries: profileLibraries, emoji: customEmoji, theme: appTheme) // mac7-stars: Stars, gifts, Premium
installMarket(app) // alku2-market: prices and owners from outside Telegram
installWallet(app, pages: tabPages, emoji: customEmoji, theme: appTheme) // alku3-wallet: the TON wallet, to look at, and Settings' mini apps
MainActor.assumeIsolated { installBots(app, input: inputView, attach: attach) } // mac7-bots
MainActor.assumeIsolated { installBusiness(app, attach: attach, theme: appTheme) } // mac8-biz: Telegram Business
MainActor.assumeIsolated { installPayments(app) } // mac10-pay: after Stars, bots, cards, links and topics
MainActor.assumeIsolated { installOwnProfile(app, profile: profile, column: profileColumn) }
installPointerScript(app)
installChatThemes(app, views: [historyView, inputView, headerView, downView])
installScript(app)
installMessageMenu(app, viewer: viewer, chatMenu: chatMenu, share: shareView) // mac7-extras
installPinned(app, header: headerView) // mac7-extras: the pinned messages' list and cycling
installInstantView(app, theme: appTheme, viewer: viewer, menuStyle: nativeMenus.style, makeMenu: nativeMenus.makeContent) // mac7-extras: after the links
MainActor.assumeIsolated { installChatExport(app) } // mac7-extras
installFactCheck(app) // mac7-extras
installBirthdays(app) // mac7-extras
installSponsored(app) // mac7-extras
installNews(app, chatMenu: chatMenu, theme: appTheme) // alku3-news
installRichMessages(app) { historyViewport()?.seen().visible ?? [] } // mac7-extras
installCodeColors(app) // alku4-textai
installTranslation(app, chatMenu: chatMenu, header: headerView) { historyViewport()?.seen().visible ?? [] }
installAIEditor(app, input: inputView) // alku4-textai: after the translation
installSummaries(app) // alku4-textai: after the translation
installMarks(app, chatMenu: chatMenu) // mac8-rest
installPhoneChange(app)
installStorageMedia(app)
MainActor.assumeIsolated { installChatListForums(app) }
installEmojiPopover(app, preview: preview) // mac9-tail: before the peek, which lies over it
installMediaPeek(app, history: historyView, clicks: historyClicks)
installFolderDrag(app, list: listView, sidebar: sidebarView, strip: foldersView, actions: listActions)
MainActor.assumeIsolated { installDates(app) } // mac8-select
MainActor.assumeIsolated { installTextSelection(app, view: historyView) } // mac8-select: its keys come before the others'
MainActor.assumeIsolated { installMCP(app) } // docs/mcp.md
MainActor.assumeIsolated { installPlugins(app) } // alku1-plugins: last, over every other menu item and update handler
installVideoPip(app, viewer: viewer) // alku4-media2: the small window over the others
MainActor.assumeIsolated { installExternalVideos(app) } // alku4-media2: YouTube and Vimeo in their own players
installTray(app)
installStartup(app)
installOneCopy(app)
installPanel(app)
installChatListLook(app)
installWindowLayout(app) // mac9-window: last, so that Escape and the back button come here after everyone else
do { // an open menu lies over everything: Escape is its first
    let key = window.onKey
    window.onKey = { event in menu.takesEscape(Int(event.keyCode)) || key?(event) == true }
}
// MARK: - End of features

// MARK: - Calls (branch mac5-calls) --------------------------------------------------------------------------------
// Private calls: `calls.start(userId:video:)` places one (a call button's entry point). The media engine is
// libalkucalls.so (scripts/linux/build-calls.sh), found at run time: without it a call button says why, and incoming
// calls are left to the user's other devices. A headless shot of a real account follows no calls at all.
//   --call-demo <incoming|incoming-video|requesting|ringing|connecting|key|active|muted|weak|video|busy|ended|failed|rating|feedback>
//     (--demo only) plays that state with a scripted server and an engine without media; the shot is of the call window
//     live: a real call through the engine with a second one in this process (a tone and a test picture, no devices)
//   --call-info  prints the engine's versions and devices
let callDemo = demo ? option("--call-demo") : nil
let callServer = ScriptedCallServer(callId: 1)
let callEngine: CallEngine?
var callEngineProblem = ""
if demo, callDemo != "live" {
    callEngine = FakeCallEngine()
} else if shot != nil, !demo {
    callEngine = nil
} else {
    do { callEngine = try TgcallsEngine() } catch {
        callEngine = nil
        callEngineProblem = "\(error)"
    }
}
if flag("--call-info") {
    if let engine = callEngine {
        print("alkugram: call engine: versions \(engine.versions.joined(separator: " ")), layer \(engine.maxLayer)")
        print("alkugram: call devices: \(engine.devices(input: true).count) inputs, \(engine.devices(input: false).count) outputs, \(engine.cameras().count) cameras")
    } else {
        print("alkugram: no call engine: \(callEngineProblem)")
    }
    fflush(stdout)
}
let calls = CallController(engine: callEngine, engineProblem: callEngineProblem) { request, completion in
    if demo { callServer.send(request, completion); return }
    // Requests go out in order: signaling must not overtake itself.
    account.client.send(request) { result in DispatchQueue.main.async { completion?(result) } }
}
let callUI = CallUI(controller: calls,
                    screen: CallScreenLibrary(account: account, controller: calls, avatars: avatars, strings: strings, icons: appTheme.icons, scale: scale),
                    strings: strings,
                    host: CallUI.Host(environment: environment, theme: appTheme, context: context, present: { view in
                        shell.overlays = shell.overlays + [view]
                        view.frame = shell.bounds
                    }, dismiss: { view in shell.overlays = shell.overlays.filter { $0 !== view } }, menuStyle: nativeMenus.style, menuDocument: nativeMenuDocument))
callUI.playsTones = shot == nil
callUI.onRated = { print("alkugram: call rated: \($0)") }
func callPeerName(_ id: Int64) -> String { account.store.users[id]?.name ?? "" }
var callNotifier: CallNotifier?
if shot == nil, case let .success(bus) = DBusConnection.session() {
    let notifier = CallNotifier(bus: bus)
    notifier.onActivationToken = { callUI.activate($0) }
    notifier.onAnswer = { answer in
        switch answer {
        case .open: callUI.bringToFront()
        case .accept: calls.accept(); callUI.bringToFront()
        case .decline: if calls.state?.phase == .ringing { calls.hangUp() }
        }
    }
    callNotifier = notifier
}
var callWasRinging = false
var callHasSound = false
calls.onChange = { state in
    let sound: Bool
    switch state?.phase {
    case .requesting, .connecting, .active, .reconnecting: sound = true
    default: sound = false
    }
    if sound, !callHasSound { app.silence() }
    callHasSound = sound
    callUI.update(state)
    let ringing = state?.phase == .ringing
    if ringing != callWasRinging {
        callWasRinging = ringing
        if ringing, let state {
            callNotifier?.show(title: callPeerName(state.userId), body: strings("Call.StatusCalling", fallback: "is calling you..."),
                               accept: strings("Call.Accept", fallback: "Accept"), decline: strings("Call.Decline", fallback: "Decline"),
                               image: account.store.chats[state.userId].flatMap {
                                   avatars.pngFile(for: $0, in: URL(fileURLWithPath: directory).appendingPathComponent("alkugram/notification-avatars"))
                               })
        } else {
            callNotifier?.hide()
        }
    }
}
calls.onReplace = { current, next, proceed in
    window.show()
    actions.modal.alert(title: strings("Call.Confirm.DiscardCurrent.Header", fallback: "Call in Progress"),
                        info: strings("Call.Confirm.DiscardCurrent.Description", fallback: "Finish the call with %@ and start a new one with %@?")
                            .replacingFirst("%@", with: callPeerName(current)).replacingFirst("%@", with: callPeerName(next)),
                        ok: strings("Modal.Yes", fallback: "Yes"), cancel: strings("Modal.Cancel", fallback: "Cancel")) { _ in proceed() }
    LoomTransaction.flush()
}
calls.onProblem = { problem in
    let text: String
    switch problem {
    case let .noEngine(reason):
        FileHandle.standardError.write(Data("alkugram: calls: \(reason)\n".utf8))
        text = "Calls need the call library, which is not installed."
    case .noCamera: text = "The camera is not available."
    case let .refused(user, message):
        switch message {
        case "USER_PRIVACY_RESTRICTED":
            text = strings("Call.PrivacyErrorMessage", fallback: "Sorry, you cannot call %@ because of their privacy settings.").replacingFirst("%@", with: callPeerName(user))
        case "PARTICIPANT_VERSION_OUTDATED":
            text = strings("Call.ParticipantVersionOutdatedError", fallback: "%@'s app does not support calls.").replacingFirst("%@", with: callPeerName(user))
        case "": text = strings("UnknownError", fallback: "An error occurred.")
        default: text = message
        }
    }
    showListNotice(text)
}
do {
    let raw = account.onRawUpdate
    account.onRawUpdate = { update in
        raw?(update)
        calls.handle(update)
    }
}
// The Calls tab: a row calls again, its menu deletes, the header's button picks whom to call.
tabPages.onCall = { calls.start(userId: $0) }
app.modals.connect(pagesUI)
tabPages.onDeleteAllCalls = { title, text, ok, cancel, option, done in
    actions.modal.alert(title: title, info: text, options: [ChatModal.Option(option, on: false)], ok: ok, cancel: cancel, destructive: true) { done($0.first ?? false) }
    LoomTransaction.flush()
}
tabPages.onCallsError = { app.modals.toast($0) }
tabPages.onDeleteCalls = { title, text, ok, cancel, option, done in
    actions.modal.alert(title: title, info: text, options: [ChatModal.Option(option, on: true)], ok: ok, cancel: cancel, destructive: true) { done($0.first ?? false) }
    LoomTransaction.flush()
}
let callPickerView = makeView("alkugram.folder.picker")
callPickerView.isHidden = true
shell.overlays = shell.overlays + [callPickerView]
var callPick: Int64?
var callPickQuery = ""
func showCallPicker() {
    let needle = callPickQuery.trimmingCharacters(in: .whitespaces).lowercased()
    let rows: [Value] = tabPages.contactUsers.compactMap { id in account.store.users[id] }.filter { needle.isEmpty || $0.name.lowercased().contains(needle) }.map { user in
        .record(["kind": .string("row"), "id": .string(String(user.id)), "title": .string(user.name),
                 "avatar": .string(avatars.name(forUser: user, id: user.id, size: 32)), "picked": .bool(callPick == user.id)])
    }
    callPickerView.runtime.set("w", .double(Double(shell.bounds.width)))
    callPickerView.runtime.set("h", .double(Double(shell.bounds.height)))
    callPickerView.runtime.set("p", .record([
        "open": .bool(true), "title": .string(strings("RecentCalls.NewCall", fallback: "Create New Call")), "done": .string(strings("RecentCalls.NewCall.OK", fallback: "Call")),
        "cancel": .string(strings("Modal.Cancel", fallback: "Cancel")), "placeholder": .string(strings("SearchField.Search", fallback: "Search")), "rows": .list(rows),
    ]))
    callPickerView.isHidden = false
    LoomTransaction.flush()
}
func closeCallPicker() {
    callPickerView.isHidden = true
    callPickerView.runtime.set("p", .record(["open": .bool(false), "rows": .list([])]))
    LoomTransaction.flush()
}
tabPages.onNewCall = {
    callPick = nil
    callPickQuery = ""
    callPickerView.runtime.set("query", .string(""))
    tabPages.loadContactUsers()
    showCallPicker()
}
callPickerView.onEmit = { name, args in
    switch name {
    case "toggle": callPick = args.first.flatMap { Int64($0.text) }; showCallPicker()
    case "search": callPickQuery = args.first?.text ?? ""; if !callPickerView.isHidden { showCallPicker() }
    case "done": closeCallPicker(); if let callPick { calls.start(userId: callPick) }
    default: closeCallPicker()
    }
}
do {
    let raw = account.onRawUpdate
    account.onRawUpdate = { update in
        raw?(update)
        tabPages.handleCallUpdate(update)
    }
    let key = window.onKey
    window.onKey = { event in
        if event.keyCode == 53, !callPickerView.isHidden { closeCallPicker(); return true }
        if event.keyCode == 53, callUI.modal != nil { callUI.closeModal(); return true }
        return key?(event) ?? false
    }
}
if flag("--new-call") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { tabPages.onNewCall?() } }
/// `--call-demo live`: the other side is a second controller and engine; the scripted servers pass the signaling on.
var callPeer: CallController?
func playLiveCall() {
    guard let mine = callEngine as? TgcallsEngine, let theirs = try? TgcallsEngine(),
          let user = account.store.users.values.filter({ $0.id != account.store.myId }).min(by: { $0.id < $1.id })?.id else { fail("no call engine: \(callEngineProblem)") }
    mine.testTone = 440
    theirs.testTone = 1000
    let far = ScriptedCallServer(callId: 2)
    let peer = CallController(engine: theirs) { request, completion in
        far.send(request, completion)
        if request.type == "sendCallSignalingData", let data = Data(base64Encoded: request.string("data") ?? "") { callServer.signaling(data) }
    }
    callPeer = peer
    peer.cameraDevice = "test"
    calls.cameraDevice = "test"
    far.onUpdate = { peer.handle($0) }
    callServer.onUpdate = { calls.handle($0) }
    callServer.onRequest = { request in
        if request.type == "sendCallSignalingData", let data = Data(base64Encoded: request.string("data") ?? "") { far.signaling(data) }
    }
    calls.start(userId: user, video: true)
    far.incoming(from: 1, video: true)
    peer.accept()
    for server in [callServer, far] {
        server.exchangingKeys()
        server.ready()
    }
}
/// Plays a state of a call without TDLib or media.
func playCallDemo(_ name: String) {
    if name == "live" { playLiveCall(); return }
    let engine = callEngine as! FakeCallEngine
    guard let user = account.store.users.values.filter({ $0.id != account.store.myId }).min(by: { $0.id < $1.id })?.id else { return }
    callServer.onUpdate = { calls.handle($0) }
    func connect(video: Bool = false) {
        calls.start(userId: user, video: video)
        callServer.pending(received: true)
        callServer.exchangingKeys()
        callServer.ready()
        engine.media?.emit(.signalBars(4))
        engine.media?.emit(.connected)
        engine.media?.emit(.audioLevel(0.4))
    }
    switch name {
    case "incoming", "incoming-video": callServer.incoming(from: user, video: name == "incoming-video")
    case "requesting": calls.start(userId: user)
    case "ringing": calls.start(userId: user); callServer.pending(received: true)
    case "connecting": calls.start(userId: user); callServer.exchangingKeys()
    case "key": connect(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { callUI.screen.toggleKey() }
    case "active": connect()
    case "muted":
        connect()
        calls.toggleMute()
        engine.media?.emit(.remoteMedia(audio: false, video: .inactive))
    case "weak":
        connect()
        engine.media?.emit(.remoteBatteryLow(true))
        engine.media?.emit(.reconnecting)
    case "video":
        connect(video: true)
        engine.media?.emit(.remoteMedia(audio: true, video: .active))
        engine.media?.frames.push(CallFrame.pattern(width: 640, height: 480, hue: 0))
        calls.camera?.frames.push(CallFrame.pattern(width: 320, height: 240, hue: 1))
    case "busy": calls.start(userId: user); callServer.discarded("callDiscardReasonDeclined")
    case "failed": calls.closeDelay = 60; connect(); engine.media?.emit(.failed)
    case "ended": calls.closeDelay = 60; connect(); callServer.discarded("callDiscardReasonHungUp")
    case "rating": connect(); callServer.discarded("callDiscardReasonHungUp", rating: true); calls.hangUp()
    case "feedback": callUI.openFeedback(1, stars: 2, video: false)
    default: fail("unknown --call-demo \(name)")
    }
}
if let callDemo { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { playCallDemo(callDemo) } }
installGroupCalls(app, GroupCallParts(environment: environment, theme: appTheme, context: context, menuDocument: nativeMenuDocument,
                                      calls: calls, cameras: callEngine, silent: shot != nil), shot: shot != nil)
// The header's, the profile's and the ⋯ menu's call buttons. Only a person can be called (TDLib's private chat ids are
// the user's); in a group or channel they open its video chat (GroupCall+Host.swift).
//   --header-call, --profile <id> --profile-action call|video  press them (with --demo)
do {
    func place(_ chatId: Int64?, video: Bool) {
        let chatId = chatId.map { account.store.secretChat($0)?.int("user_id") ?? $0 }
        guard let chatId else { return }
        if account.store.users[chatId] != nil { calls.start(userId: chatId, video: video) } else { groupCallUI?.open(chatId) }
    }
    pane.onCall = { place(history.chatId, video: false) }
    chatMenu.onVideoCall = { place($0, video: true) }
    chatMenu.onVideoChat = { groupCallUI?.open($0) }
    let act = profile.onAction
    profile.onAction = { id, chatId in
        switch id {
        case "call": place(chatId, video: false)
        case "video": place(chatId, video: true)
        case "videoChat": groupCallUI?.open(chatId)
        default: act?(id, chatId)
        }
    }
}
// MARK: - End of calls ---------------------------------------------------------------------------------------------

if demo {
    for update in DemoStickers.premium(Demo.updates(), me: 1000) { account.store.apply(update) }
    DemoSettings.shared?.begin(premium: flag("--demo-premium"))
    for message in Demo.messages() { account.history.insert([message]) }
    account.history.markLoaded(2001)
    for update in Demo.edits(account.history) { account.history.apply(update) }
    DemoBots.fill(account)
    demoServer.map(DemoBubbles.install)
    if flag("--demo-bubbles") {
        let bubbles = DemoBubbles.updates(now: Int(Date().timeIntervalSince1970))
        for update in bubbles.chat { account.store.apply(update) }
        account.history.insert(bubbles.messages)
    }
    if flag("--bot-start") { DemoBots.empty(account) }
    chatList.setNeedsUpdate()
    folders.update()
    sidebar.update()
    if let tab = option("--folder").flatMap(Int.init), folders.kinds.indices.contains(tab) { folders.select(folders.kinds[tab]); sidebar.select(folders.kinds[tab]) }
    openRequested()
} else {
    encryption?.open() // Encryption+Host: account.start() once the database's key is there
}

if let sweep = option("--sweep"), demo {
    LoomLinuxDisplay.shared.iterate(for: after)
    let code = ButtonSweep(app).run(sweep)
    fflush(stdout); _exit(code)
}
if let shot {
    LoomLinuxDisplay.shared.iterate(for: after)
    // mac7-group: so is a video chat's, with its menus.
    if let png = groupCallUI?.snapshot() {
        try Data(png.png).write(to: URL(fileURLWithPath: shot))
        print("\(shot): video chat window \(png.width)x\(png.height)")
        fflush(stdout); _exit(0)
    }
    // mac5-calls: a call demo's shot is of its window.
    if let callWindow = callUI.window, let canvas = callWindow.snapshot() {
        try Data(canvas.png()).write(to: URL(fileURLWithPath: shot))
        print("\(shot): call window \(canvas.width)x\(canvas.height)")
        fflush(stdout); _exit(0)
    }
    // mac7-extras: an open article's shot is of its window.
    if let instant = instantViewHost, let window = instant.window, let canvas = window.snapshot() {
        for case let popup as LoomLinuxWindow in instant.menus?.windows ?? [] {
            guard let picture = popup.snapshot() else { continue }
            let k = Double(canvas.width) / Double(max(1, window.contentSize.width))
            canvas.paint(picture.snapshot(), at: Double(popup.frame.minX - window.frame.minX) * k, Double(popup.frame.minY - window.frame.minY) * k)
        }
        try Data(canvas.png()).write(to: URL(fileURLWithPath: shot))
        print("\(shot): Instant View window \(canvas.width)x\(canvas.height)")
        fflush(stdout); _exit(0)
    }
    guard let canvas = snapshotWithMenus() else { fail("no snapshot") } // mac4-desktop: with the native menus
    try Data(canvas.png).write(to: URL(fileURLWithPath: shot))
    print("\(shot): \(canvas.width)x\(canvas.height), \(account.store.mainList.count) chats, \(history.chatId.map { account.history.messages($0).count } ?? 0) messages shown")
    fflush(stdout); _exit(0)
}
FreeMemory.begin()
LoomLinuxDisplay.shared.run()
pluginWindows?.plugins.stopAll()
