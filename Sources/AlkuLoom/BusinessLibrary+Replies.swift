import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Quick replies (business.quickreplies.loom, business.quickreplyname.loom): the list, a reply's name, and its room.
extension BusinessLibrary {
    var replies: QuickReplies { account.replies }

    func installReplies(_ libraries: LoomLibraries) {
        source(libraries, "quickReplies.list") { me, _ in
            me.replies.load()
            guard me.replies.isLoaded else { return .record(["ready": .bool(false), "limit": .int(18), "avatar": .string(""), "items": .list([])]) }
            let list = me.replies.shortcuts
            return .record(["ready": .bool(true), "limit": .int(Self.limit(list, max: me.option("quick_reply_shortcut_count_max", 20))), "avatar": .string(me.ownAvatar(30)),
                            "items": .list(list.map(Self.row))])
        }
        action(libraries, "quickReplies.open") { me, args, _ in me.openReply(Self.text(args, 0)) }
        action(libraries, "quickReplies.add") { me, _, _ in me.askName(nil) }
        action(libraries, "quickReplies.editName") { me, args, _ in me.askName(Self.text(args, 0)) }
        action(libraries, "quickReplies.remove") { me, args, _ in
            guard let shortcut = me.replies.shortcut(named: Self.text(args, 0)) else { return }
            me.change(TDObject("deleteQuickReplyShortcut", ["shortcut_id": shortcut.id]))
        }
        action(libraries, "quickReplies.reorder") { me, args, _ in
            let ids = Self.texts(args.first).compactMap { me.replies.shortcut(named: $0)?.id }
            // A refused order: the page shows the kept one again.
            me.change(TDObject("reorderQuickReplyShortcuts", ["shortcut_ids": ids])) { if $0 == nil { me.setNeedsUpdate() } }
        }
        Self.implementCleanName(libraries)
    }

    static func implementCleanName(_ libraries: LoomLibraries) {
        libraries.implement("quickReplies.cleanName") { args in .string(cleanName(args.first?.text ?? "")) }
    }

    static func cleanName(_ text: String) -> String { text.trimmingCharacters(in: CharacterSet.alphanumerics.inverted) }

    /// The automatic messages have places of their own among the shortcuts.
    static func limit(_ list: [QuickReplies.Shortcut], max: Int) -> Int {
        max - 2 + (list.contains { $0.kind == .greeting } ? 1 : 0) + (list.contains { $0.kind == .away } ? 1 : 0)
    }

    static func row(_ shortcut: QuickReplies.Shortcut) -> Value {
        .record(["id": .string(shortcut.name), "spans": .list(spans(shortcut)), "more": .int(max(0, shortcut.count - 1))])
    }

    /// "/name " and its first message as the chat list shows one.
    static func spans(_ shortcut: QuickReplies.Shortcut) -> [Value] {
        [.record(["text": .string("/\(shortcut.name) "), "color": .string("text")])] + preview(shortcut)
    }

    static func preview(_ shortcut: QuickReplies.Shortcut) -> [Value] {
        guard let first = shortcut.first else { return [] }
        var message = first
        message["@type"] = "message"
        message["is_outgoing"] = true
        return CustomEmoji.previewSpans(MessagePreview.text(message).replacingOccurrences(of: "\n", with: " "), message)
    }

    func ownAvatar(_ size: Int) -> String {
        let me = account.store.myId ?? 0
        return avatars.name(forUser: account.store.users[me], id: me, size: size)
    }

    public func openReply(_ name: String) {
        guard !name.isEmpty else { return }
        openRoom(replies.room(named: name))
    }

    /// Asks for a new reply's name and opens its room, or renames one.
    public func askName(_ old: String?) {
        let names = replies.shortcuts.map { Value.string($0.name) }
        modals.open("business.quickreplyname", title: strings(old == nil ? "Business.QuickReply.Add.Title" : "Business.QuickReply.Edit.Title", fallback: "New Quick Reply"),
                    state: ["name": .string(old ?? ""), "initial": .string(old ?? ""), "names": .list(names)], libraries: ["quickReplies"], implement: Self.implementCleanName) { [weak self] value in
            guard let self, let name = value?.asString, !name.isEmpty else { return }
            guard let old else { self.openReply(name); return }
            guard name != old, let id = self.replies.shortcut(named: old)?.id else { return }
            self.change(TDObject("setQuickReplyShortcutName", ["shortcut_id": id, "name": name]))
        }
    }

    // MARK: "/" in the composer

    /// The rows for what is typed ("/he" → "he"), as InputContextLoomLibrary makes them; empty: nothing to offer. `choose`
    /// gets the shortcut; `edit` opens the list of them.
    public func suggestions(_ query: String, choose: @escaping (QuickReplies.Shortcut) -> Void, edit: @escaping () -> Void) -> [InputContext.Row] {
        replies.load()
        let found = replies.shortcuts.filter { $0.name.lowercased().hasPrefix(query.lowercased()) }
        guard !found.isEmpty else { return [] }
        let title = strings("Chat.InputContext.EditQuickReply", fallback: "Edit Quick Replies"), avatar = ownAvatar(30), palette = palette()
        let settings = InputContext.Row("quickReplySettings", kind: "quickReplySettings", height: 40, title: title) { if $0.hasSuffix(":open") { edit() } }
        return [settings] + found.map { shortcut in
            let more = shortcut.count > 1 ? strings("Business.QuickReply.More1_other", fallback: "+%d MORE").replacingOccurrences(of: "%d", with: "\(shortcut.count - 1)") : ""
            let spans = [Value.record(["text": .string("/\(shortcut.name) ")])] + Self.preview(shortcut)
            let under = palette.underSelectedColor.hex
            let selected = spans.map { span -> Value in
                guard case var .record(fields) = span else { return span }
                fields["color"] = .string(under)
                return .record(fields)
            }
            return InputContext.Row("shortcut.\(shortcut.id)", kind: "shortcut", height: 42, title: "/" + shortcut.name, fields: [
                "avatar": .string(avatar), "spans": .list(spans), "selectedSpans": .list(selected), "shortcutBadge": .string(more),
                "shortcutBadgeWidth": .double(more.isEmpty ? 0 : Double(ChatPaneLibrary.width(more, Self.badgeFont)) + 6), "shortcutBadgeHeight": .double(more.isEmpty ? 0 : 17),
                "shortcutSelection": .string("accentSelect"), "badgeBackground": .string(palette["grayText"].withAlpha(0.2).hex), "selectedBadgeBackground": .string(under),
                "accessibilityValue": .string(more),
            ]) { _ in choose(shortcut) }
        }
    }

    private static let badgeFont = LoomShapedFont.systemFont(ofSize: 11, weight: .medium)
}
