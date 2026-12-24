import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUICore
import TDClient

// AlkuGram's chat features that need no window: what goes into the history's rows, and what is sent.

// MARK: Folders

extension Account {
    /// The chat lists in tab order. "Hide All Chats": without All Chats while there is a folder of the user's own.
    public var shownFolders: [ChatListKind] {
        var kinds = store.folders.map { ChatListKind.folder($0.id) }
        if hidesAllChats { return kinds }
        kinds.insert(.main, at: min(max(0, store.mainListPosition), kinds.count))
        return kinds
    }

    public var hidesAllChats: Bool { AlkuGramSwitch.hideAllChatsFolder.isOn && !store.folders.isEmpty }

    /// A place among the shown tabs as one among all of them (ChatFolderService.move).
    public func folderPlace(_ shown: Int) -> Int { hidesAllChats && shown >= min(max(0, store.mainListPosition), store.folders.count) ? shown + 1 : shown }
}

// MARK: Unread count on avatars

/// AlkuGramAvatarUnreadBadge: in a group, a sender's avatar shows how many unread messages the private chat with them has.
public enum AvatarUnread {
    static let height: CGFloat = 16

    static func text(_ count: Int) -> String { count > 999 ? "999+" : "\(count)" }

    /// The badge on a 36-point avatar, from its corner.
    static func frame(_ count: Int, side: CGFloat = 36) -> CGRect {
        let width = max(height, ceil(ChatPaneLibrary.width(text(count), LoomShapedFont.boldSystemFont(ofSize: 10))) + 8)
        return CGRect(x: min(side - 4 - height / 2, side + 4 - width), y: side - height + 2, width: width, height: height)
    }

    /// "alkuUnread:<text>:<width>:<fill>:<border>"
    public static func image(_ name: String, scale: Double) -> LoomCGImage? {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count == 5, let width = Double(parts[2]), let fill = RGBA(parts[3]), let border = RGBA(parts[4]) else { return nil }
        let w = Int((width * scale).rounded()), h = Int((Double(height) * scale).rounded())
        guard w > 0, let canvas = Canvas(width: w, height: h), let layout = try? FontSystem.createTextLayout(parts[1]) else { return nil }
        func pill(_ inset: Double, _ color: RGBA) {
            let x = inset, y = inset, width = Double(w) - 2 * inset, height = Double(h) - 2 * inset, r = height / 2, k = r * 0.4477
            let path = PathBuilder()
            path.moveTo(x + r, y); path.lineTo(x + width - r, y); path.cubicTo(x + width - k, y, x + width, y + k, x + width, y + r)
            path.cubicTo(x + width, y + height - k, x + width - k, y + height, x + width - r, y + height)
            path.lineTo(x + r, y + height); path.cubicTo(x + k, y + height, x, y + height - k, x, y + r)
            path.cubicTo(x, y + k, x + k, y, x + r, y); path.close()
            canvas.fillPath(path, false, Color(r: color.r, g: color.g, b: color.b, a: color.a))
        }
        pill(0, border)
        pill(1.5 * scale, fill)
        let size = 10 * scale
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(size), 700, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return nil }
        // White on the Mac; on a light accent (black and white) that could not be read.
        let ink: Double = 0.2126 * fill.r + 0.7152 * fill.g + 0.0722 * fill.b > 0.7 ? 0 : 1
        let base = (Double(h) + size * 0.727) / 2
        for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, (Double(w) - Double(line.width)) / 2, base), Color(r: ink, g: ink, b: ink, a: 1)) }
        return LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
    }
}

extension ChatHistoryLibrary {
    func privateUnread(_ sender: Int64) -> Int {
        guard sender > 0, sender != account.store.myId, AlkuGramSwitch.unreadCountOnAvatars.isOn else { return 0 }
        return account.store.chats[sender]?.unreadCount ?? 0
    }

    /// Lays the badge over the sender's avatar of a row of a group or a channel.
    func placeUnread(_ row: inout LoomRecord) {
        guard thread?.log != true, let chatId, account.store.chats[chatId]?.type.hasSuffix("Group") == true || account.store.chats[chatId]?.type == "chatTypeSupergroup",
              case let .record(own)? = row["chrome"], case let .list(faces)? = own["av"],
              let face = faces.compactMap({ value -> LoomRecord? in
                  if case let .record(face) = value, face["w"]?.asDouble == 36, face["x"]?.asDouble == avatarX { return face }
                  return nil
              }).first, let sender = face["p"]?.asDouble.map({ Int64($0) }), sender > 0, let y = face["y"]?.asDouble else { return }
        avatarCounts[sender] = privateUnread(sender)
        guard let count = avatarCounts[sender], count > 0 else { return }
        let frame = AvatarUnread.frame(count)
        let name = "alkuUnread:\(AvatarUnread.text(count)):\(Double(frame.width)):\(palette["accent"].hex):\(palette["chatBackground"].withAlpha(1).hex)"
        var chrome = own
        // Its peer is the sender's too: a click on it opens the profile.
        chrome["av"] = .list(faces + [.record(["n": .string(name), "p": .num(Double(sender)), "x": .num(avatarX + frame.minX), "y": .num(y + Double(frame.minY)), "w": .num(frame.width),
                                               "h": .num(frame.height), "bw": .num(0), "bc": .null])])
        row["chrome"] = .record(chrome)
    }

    /// Draws the group again when the count on one of its avatars is another now.
    public func updateAvatarUnread() {
        guard avatarCounts.contains(where: { privateUnread($0.key) != $0.value }) else { return }
        setNeedsUpdate()
    }
}

// MARK: Bot buttons

extension ReplyMarkup.Button {
    /// What the button's menu copies: a title and the text (alkuGramBotButtonMenu).
    public var copies: [(title: String, text: String)] {
        var result = [(alkuL("Скопировать текст кнопки", "Copy Button Text"), text)]
        switch action {
        case let .url(url), let .login(url, _), let .webApp(url): result.append((alkuL("Скопировать ссылку", "Copy Link"), url))
        // TDLib gives the bytes in base64.
        case let .callback(data), let .callbackWithPassword(data):
            let bytes = Data(base64Encoded: data) ?? Data(data.utf8)
            result.append((alkuL("Скопировать данные кнопки", "Copy Callback Data"), String(data: bytes, encoding: .utf8) ?? bytes.map { String(format: "%02x", $0) }.joined()))
        case let .switchInline(query, _): result.append((alkuL("Скопировать inline-запрос", "Copy Inline Query"), query))
        case let .copy(value): result.append((alkuL("Скопировать текст", "Copy Text"), value))
        default: break
        }
        return result.filter { !$0.1.isEmpty }
    }
}

// MARK: Triple click

extension ChatActions {
    /// The reactions of a triple click ("b:<emoji>", "c:<custom emoji id>"). An account without Premium may put one.
    /// False when it is off or the message takes none.
    @discardableResult
    public func tripleClicked(_ id: Int64) -> Bool {
        guard AlkuGramSwitch.tripleTapEnabled.isOn, selected == nil, pane.editing == nil, let chatId = history.chatId, history.thread?.scheduled != true,
              let message = account.history.messages(chatId).first(where: { $0.id == id }), !message.isService, message.deletedAt == nil, message.delivery == .sent else { return false }
        let premium = account.store.myId.flatMap { account.store.users[$0]?.isPremium } ?? false
        let keys = (LocalSettings.shared.value("alkugram.tripleTapReactions") as? [String] ?? []).prefix(premium ? 3 : 1).compactMap { item -> String? in
            item.hasPrefix("b:") ? String(item.dropFirst(2)) : item.hasPrefix("c:") ? "custom:" + item.dropFirst(2) : nil
        }
        guard !keys.isEmpty else { return false }
        // The double click before it began a reply.
        if pane.replyTo == id { pane.setReply(nil) }
        func plain(_ key: String?) -> String { (key ?? "").replacingOccurrences(of: "\u{FE0F}", with: "") }
        let chosen = message.reactions.filter(\.chosen).compactMap(\.key)
        for key in chosen where !keys.contains(where: { plain($0) == plain(key) }) { react(key, big: false, chosen: true, message: message) }
        for key in keys where !chosen.contains(where: { plain($0) == plain(key) }) { react(key, big: false, chosen: false, message: message) }
        return true
    }
}

// MARK: Sending

public enum LongText: Int { case ask, file, split }

extension ChatPaneLibrary {
    /// Whether the text in the field can go several times (alkuGramRepeatSendItem): words only, now, to a chat without slow mode or a price.
    public var mayRepeat: Bool {
        guard room == nil, !isHidden, place != .scheduled, editing == nil, !isSlowMode, !field.isBlank else { return false }
        return !isPaidChat
    }

    private var isPaidChat: Bool {
        guard let chat = writeChatId.flatMap({ account.store.chats[$0] }), let type = chat.raw.object("type") else { return false }
        if type.type == "chatTypeSupergroup" { return (account.store.supergroups[type.int("supergroup_id") ?? 0]?.int("paid_message_star_count") ?? 0) > 0 }
        return (chat.userId.flatMap { account.store.users[$0]?.raw.int("paid_message_star_count") } ?? 0) > 0
    }

    /// "Send Several Times": the text `count` times with a pause; each with the reply. `later` runs something after seconds.
    public func submitRepeatedly(_ count: Int, pause: Double, later: @escaping (Double, @escaping () -> Void) -> Void) {
        let content = field.content.readingMarkdown.trimmed
        guard mayRepeat, let chatId = writeChatId, !content.isEmpty, count > 0 else { return }
        let written = LocalSettings.shared.bool("general.emojiReplacements") ? EmojiReplacements.apply(content) : content
        func parts(_ text: FormattedText) -> [[String: Any]] { text.parts(limit: textLimit).map { ["@type": "inputMessageText", "text": $0.td] } }
        let account = account
        func repeats(_ text: FormattedText, _ options: SendOptions) {
            let parts = parts(text)
            for index in 0..<count {
                later(pause * Double(index)) {
                    for part in parts { account.send(content: part, to: chatId, options: options) }
                }
            }
        }
        // Plugins see the text once, not every copy.
        if submitThroughHook(written, nil, deliver: { repeats($0, $1); return true }) != nil { return }
        let batches = parts(written).map { [$0] }
        if let refusal = refusal(sendDefaults, batches) { onNotice?(refusal); return }
        guard mayWrite?(sendDefaults, batches) ?? true else { return }
        let options = optionsForSending()
        field.clear()
        repeats(written, options)
        onSent?(options)
    }

    /// Text over the limit, by the setting: true when it is dealt with here (asked about, or sent as a file).
    func handlesLongText(_ text: FormattedText, _ change: ((inout SendOptions) -> Void)?) -> Bool {
        guard text.length > textLimit, room == nil, onLongText != nil || longText != nil else { return false }
        let choice = longText ?? LongText(rawValue: AlkuGramNumber.longTextMode.value) ?? .ask
        longText = nil
        switch choice {
        case .split: return false
        case .ask:
            onLongText?(text.length, Int((Double(text.length) / Double(textLimit)).rounded(.up))) { [weak self] answer in
                self?.longText = answer
                self?.submit(change)
            }
            return true
        case .file:
            guard let chatId = writeChatId else { return false }
            let account = account
            // Plugins see the text, and what they make of it is the file.
            if submitThroughHook(text, change, as: [[["@type": "inputMessageDocument"]]], deliver: { text, options in
                guard let content = Self.textFile(text) else { return false }
                account.send(content: content, to: chatId, options: options)
                return true
            }) != nil { return true }
            guard let content = Self.textFile(text) else { return false }
            if send([[content]], change) { field.clear() }
            return true
        }
    }

    /// "message.txt" in a folder of its own: TDLib sends the file's name.
    private static func textFile(_ text: FormattedText) -> [String: Any]? {
        let folder = OutgoingFile.folder.appendingPathComponent(UUID().uuidString), file = folder.appendingPathComponent("message.txt")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              (try? Data(text.text.utf8).write(to: file)) != nil else { return nil }
        return OutgoingFile(path: file.path)?.content(asMedia: false, large: false)
    }
}
