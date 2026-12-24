import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The small chats of the settings pages (`Media("chatPreview:…")`, `Media("appearance.preview:…")`): two or three invented
/// messages drawn by the chat's own history (ChatHistoryLibrary) over an account of their own that talks to nobody, so a
/// preview shows exactly what the chat will look like.
public final class ChatPreviews {
    /// What a preview says and in which colours.
    public struct Scene {
        public var palette: Palette
        /// The sender's name and colour of the incoming messages (nil: a private chat, no name).
        public var sender: String?
        public var colorId = 5
        /// Your own name, over a reply to you.
        public var me: String?
        public var messages: [(text: String, outgoing: Bool, repliesTo: Int?)] = []
        public init(palette: Palette) { self.palette = palette }
    }

    final class Preview {
        let account: Account
        let history: ChatHistoryLibrary
        let view: LoomView
        var rows: [Value] = []
        var height: CGFloat = 100
        var key = ""
        /// Where it is shown, and the heights already measured by width.
        weak var holder: LoomPlatformView?
        var heights: [CGFloat: CGFloat] = [:]

        init(account: Account, history: ChatHistoryLibrary, view: LoomView) {
            self.account = account
            self.history = history
            self.view = view
        }
    }

    /// The slot in a page: it takes the preview of the name its element has now.
    final class Slot: LoomNativeControl {
        final class Holder: LoomCoreView {
            override func layout() {
                super.layout()
                subviews.forEach { $0.frame = bounds }
                onWidth?(bounds.width)
            }
            var onWidth: ((CGFloat) -> Void)?
        }
        let holder = Holder(frame: .zero)
        var view: LoomPlatformView { holder }
        private let previews: ChatPreviews
        private weak var shown: LoomView?

        init(_ previews: ChatPreviews, _ name: String) {
            self.previews = previews
            show(name)
            holder.onWidth = { [weak self] in self?.fit($0) }
        }
        private weak var preview: Preview?
        var shownPreview: Preview? { preview }
        /// A page that sets the preview's height itself never measures it: the messages take the width it got.
        private func fit(_ width: CGFloat) {
            guard let preview, width > 0, preview.history.width != width else { return }
            preview.history.width = width
            preview.history.publish()
        }
        private func show(_ name: String) {
            preview = previews.preview(name)
            fit(holder.bounds.width)
            preview?.holder = holder
            guard let next = preview?.view, next !== shown || next.superview !== holder else { return }
            shown?.removeFromSuperview()
            next.removeFromSuperview()
            next.frame = holder.bounds
            holder.addSubview(next)
            shown = next
        }
        func update(_ element: Element, theme: LoomTheme, animated: Bool) { show(element.style.image) }
    }

    private let strings: Strings
    private let scale: Double
    /// The scene of a preview's name, and the updates (colours) its account must know.
    public var scene: (String) -> Scene? = { _ in nil }
    public var facts: () -> [TDObject] = { [] }
    private var previews: [String: Preview] = [:]
    private static let me: Int64 = 1, peer: Int64 = 2, chat: Int64 = -5

    public init(strings: Strings, scale: Double) {
        self.strings = strings
        self.scale = scale
    }

    public static func handles(_ name: String) -> Bool { name.hasPrefix("chatPreview:") || name.hasPrefix("appearance.preview:") || name.hasPrefix("themePreview:") || name.hasPrefix("editThemePreview:") || name.hasPrefix("wpPreview:") }

    /// For `LoomView.media`.
    public func control(_ element: Element) -> LoomNativeControl? {
        guard Self.handles(element.style.image) else { return nil }
        return Slot(self, element.style.image)
    }

    /// For `LoomView.mediaMeasure`: a preview is as high as its messages at the width it gets.
    public func measure(_ element: Element, _ width: CGFloat) -> CGSize? { measure(element.style.image, width) }
    func measure(_ name: String, _ width: CGFloat) -> CGSize? {
        guard Self.handles(name), width.isFinite, width > 0, let preview = preview(name) else { return nil }
        if let height = preview.heights[width] { return CGSize(width: width, height: height) }
        func lay(_ width: CGFloat) {
            guard preview.history.width != width else { return }
            preview.history.width = width
            preview.history.publish()
        }
        lay(width)
        let height = preview.height
        preview.heights[width] = height
        // A page also asks for widths it only considers: what is on screen keeps the width it has there.
        if let shown = preview.holder?.bounds.width, shown > 0 { lay(shown) }
        return CGSize(width: width, height: height)
    }

    /// The preview of a name's kind ("chatPreview:name"): the rest of the name is what changes it.
    private func preview(_ name: String) -> Preview? {
        let kind = name.split(separator: ":").prefix(2).joined(separator: ":")
        let slot = name.hasPrefix("appearance.preview:accent") ? "accent" : name.hasPrefix("appearance.preview:") ? "appearance" : kind
        guard let scene = scene(name) else { return nil }
        let key = name + "|" + scene.palette.name + scene.palette["accent"].hex + scene.palette["bubbleBackground_incoming"].hex + "|\(ChatFont.size)\(scene.palette.bubbled)\(scene.palette.outgoingBubble.map(\.hex).joined())|\(strings.language)|" + scene.messages.map(\.text).joined()
        if let old = previews[slot], old.key == key { return old }
        guard let made = make(scene) else { return nil }
        made.key = key
        if let width = previews[slot]?.history.width { made.history.width = width }
        made.history.publish()
        previews[slot] = made
        return made
    }

    private func make(_ scene: Scene) -> Preview? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-preview")
        let account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        let text: (String) -> [String: Any] = { ["@type": "messageText", "text": ["@type": "formattedText", "text": $0, "entities": [Any]()] as [String: Any]] }
        var updates = facts()
        updates.append(TDObject("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": String(Self.me)]]))
        updates.append(TDObject("updateUser", ["user": ["@type": "user", "id": Self.peer, "first_name": scene.sender ?? "", "last_name": "", "accent_color_id": scene.colorId,
                                                        "type": ["@type": "userTypeRegular"]] as [String: Any]]))
        if let me = scene.me {
            updates.append(TDObject("updateUser", ["user": ["@type": "user", "id": Self.me, "first_name": me, "last_name": "", "accent_color_id": 5,
                                                            "type": ["@type": "userTypeRegular"]] as [String: Any]]))
        }
        let type: [String: Any] = scene.sender == nil ? ["@type": "chatTypePrivate", "user_id": Self.peer] : ["@type": "chatTypeBasicGroup", "basic_group_id": 5]
        updates.append(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": Self.chat, "title": scene.sender ?? "", "type": type, "last_read_outbox_message_id": 1000,
                                                           "positions": [Any]()] as [String: Any]]))
        for update in updates { account.store.apply(update) }
        let evening = (Calendar.current.date(bySettingHour: 18, minute: 18, second: 0, of: Date()) ?? Date()).timeIntervalSince1970
        account.history.insert(scene.messages.enumerated().map { index, message in
            var fields: [String: Any] = ["@type": "message", "id": index + 1, "chat_id": Self.chat, "date": Int(evening) + index * 120, "is_outgoing": message.outgoing,
                                         "sender_id": ["@type": "messageSenderUser", "user_id": message.outgoing ? Self.me : Self.peer] as [String: Any], "content": text(message.text)]
            if let reply = message.repliesTo { fields["reply_to"] = ["@type": "messageReplyToMessage", "chat_id": Self.chat, "message_id": reply + 1] as [String: Any] }
            return TDObject(fields)
        })
        let theme = AppTheme(palette: scene.palette, scale: scale)
        let avatars = Avatars(account: account, palette: scene.palette, scale: scale)
        theme.avatars = { avatars.image($0) }
        let history = ChatHistoryLibrary(account: account, palette: scene.palette, avatars: avatars, strings: strings)
        history.scale = Int(scale)
        history.loadsFromServer = false
        history.topInset = 0
        history.bottomInset = 0
        history.showsDates = false
        for name in ["bubble", "photo", "media"] { theme.generated[name] = { [weak history] in history?.image($0) } }
        let libraries = Screens.declarations(["chatHistoryDrawn", "motion", "ui"])
        history.install(into: libraries)
        let strings = strings
        var context = LoomUIContext(theme: theme.loomTheme, localize: { strings($0) })
        context.libraries = libraries
        guard let document = try? Screens.compile("chat.history.list.drawn", libraries: libraries) else { return nil }
        let view = LoomView(document: document, theme: theme.loomTheme, environment: AppEnvironment(strings: strings), frame: .zero, native: context, trust: .app,
                            hostTextRegistry: history.texts.registry)
        view.install(libraries: libraries)
        view.backgroundToken = "clear"
        let preview = Preview(account: account, history: history, view: view)
        history.chatId = Self.chat
        history.onRows = { [weak preview, weak view] rows in
            preview?.height = (rows.asList ?? []).reduce(0) { sum, row in
                guard case let .record(fields) = row else { return sum }
                return sum + CGFloat(fields["h"]?.asDouble ?? 0)
            }
            view?.runtime.set("rows", rows)
        }
        return preview
    }
}

/// The chat's text size (Settings ▸ Appearance ▸ Text Size), as the Mac's `theme.fontSize`: the messages' text and names.
public enum ChatFont {
    public static let sizes: [Double] = [11, 12, 13, 14, 15, 16, 17, 18]
    public static var size: Double = 13 { didSet { if size != oldValue { fonts = make() } } }
    private static func make() -> (body: LoomShapedFont, service: LoomShapedFont, history: LoomShapedFont) {
        (.systemFont(ofSize: size), .systemFont(ofSize: size, weight: .medium), .systemFont(ofSize: max(11, floor(size * 0.88))))
    }
    private static var fonts = make()
    static var body: LoomShapedFont { fonts.body }
    static var service: LoomShapedFont { fonts.service }
    static var history: LoomShapedFont { fonts.history }
}
