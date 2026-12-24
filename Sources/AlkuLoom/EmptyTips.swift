import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The Chats widget of the empty chat (WidgetRecentPeersLoomLibrary): the people written to most and the chats opened
/// last, behind the button at the chat's top right.
public final class EmptyTips {
    /// `emptyTips`, for alkugram.chat.empty.loom.
    public static let declaration = LoomLibrary(name: "emptyTips", summary: "The empty chat's widget.", functions: [
        LoomFunction("emptyTips.shown", [], kind: .source, returnType: "bool", summary: "Whether the widget is open."),
        LoomFunction("emptyTips.toggle", [], kind: .action, summary: "Opens or closes the widget."),
    ])

    private let account: Account
    private let avatars: Avatars
    public var monochrome = false
    /// Settings ▸ Appearance ▸ Bubbles.
    public var bubbled: () -> Bool = { true }
    /// Demo mode shows the store's own chats.
    public var loadsFromServer = true
    public private(set) var shown = false
    public var onSearch: (() -> Void)?
    private var shownEmit: ((Value) -> Void)?
    private var dataEmit: ((Value) -> Void)?
    private var favorite: [Int64] = []
    private var recent: [Int64] = []

    public init(account: Account, avatars: Avatars) {
        self.account = account
        self.avatars = avatars
    }

    public func install(into libraries: LoomLibraries) {
        if libraries.function("emptyTips.shown", kind: .source) != nil {
            libraries.implementSource("emptyTips.shown") { [weak self] _, _, emit in
                self?.shownEmit = emit
                emit(.bool(self?.shown ?? false))
                return {}
            }
            libraries.implementAction("emptyTips.toggle") { [weak self] _, call in
                self?.toggle()
                call.reply()
            }
        }
        if libraries.function("widgetRecentPeers.data", kind: .source) != nil {
            libraries.implementSource("widgetRecentPeers.data") { [weak self] _, _, emit in
                self?.dataEmit = emit
                if let self { emit(self.data()) }
                return {}
            }
            libraries.implementAction("widgetRecentPeers.openSearch") { [weak self] _, call in
                self?.onSearch?()
                call.reply()
            }
        }
    }

    public func toggle() {
        shown.toggle()
        shownEmit?(.bool(shown))
        if shown { load() }
    }

    public func update() { dataEmit?(data()) }

    /// Both lists are reads.
    private func load() {
        guard loadsFromServer else {
            let ids = account.store.list(.main)
            recent = Array(ids.prefix(8))
            favorite = ids.filter { account.store.chats[$0]?.userId != nil && $0 != account.store.myId }
            return update()
        }
        account.client.send(TDObject("getTopChats", ["category": ["@type": "topChatCategoryUsers"], "limit": 8])) { [weak self] chats in
            self?.favorite = Self.ids(chats)
            self?.update()
        }
        account.client.send(TDObject("getRecentlyOpenedChats", ["limit": 8])) { [weak self] chats in
            self?.recent = Self.ids(chats)
            self?.update()
        }
    }

    private static func ids(_ chats: TDObject) -> [Int64] {
        ((chats["chat_ids"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.int64Value }
    }

    func data() -> Value {
        func peers(_ ids: [Int64]) -> Value {
            .list(ids.compactMap { account.store.chats[$0] }.prefix(8).map { chat in
                var fields: [String: Value] = ["id": .string(String(chat.id)), "title": .string(chat.title)]
                if let user = chat.userId.flatMap({ account.store.users[$0] }) {
                    fields["kind"] = .string("user")
                    fields["anonymous"] = .bool(false)
                    fields["firstName"] = .string(user.firstName.isEmpty ? chat.title : user.firstName)
                }
                return .record(fields)
            })
        }
        return .record(["favorite": peers(favorite), "recent": peers(recent), "monochrome": .bool(monochrome), "bubbled": .bool(bubbled())])
    }

    /// `peer:<chat id>`: a 56-point avatar.
    public func image(_ name: String) -> LoomCGImage? {
        // An advertiser over a video (VideoAds): its picture's file, else its name.
        if name.hasPrefix("peer:ad:") {
            let who = String(name.dropFirst("peer:ad:".count))
            return avatars.image(who.hasPrefix("/") ? "avatar:photo:36:" + who : avatars.name(letters: who))
        }
        guard let id = Int64(name.dropFirst("peer:".count)), let chat = account.store.chats[id] else { return nil }
        return avatars.image(avatars.name(for: chat, size: 56))
    }
}
