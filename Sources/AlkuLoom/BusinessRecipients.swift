import AlkuCore
import Foundation
import TDClient

/// Which private chats an automatic message or a business bot is for (TDLib's `businessRecipients`), as the pages hold it:
/// ids of chats and of four kinds of chats, and whether these are the chosen or the left out.
struct BusinessRecipients: Equatable {
    struct Category {
        let id: Int64, field: String, glyph: String, key: String, title: String
    }
    /// Their ids are no chat's.
    static let categories = [
        Category(id: Int64.min + 1, field: "select_existing_chats", glyph: "existingChats", key: "ChatList.Filter.ExistingChats", title: "Existing Chats"),
        Category(id: Int64.min + 2, field: "select_new_chats", glyph: "newChats", key: "ChatList.Filter.NewChats", title: "New Chats"),
        Category(id: Int64.min + 3, field: "select_contacts", glyph: "contacts", key: "ChatList.Filter.Contacts", title: "Contacts"),
        Category(id: Int64.min + 4, field: "select_non_contacts", glyph: "nonContacts", key: "ChatList.Filter.NonContacts", title: "Non-Contacts"),
    ]
    static func category(_ id: Int64) -> Category? { categories.first { $0.id == id } }

    /// Everyone but `ids`; else only `ids`.
    var excludes = true
    var ids: [Int64] = []
    /// Never, though a chosen kind has them (bots only).
    var never: [Int64] = []

    init(excludes: Bool = true, ids: [Int64] = [], never: [Int64] = []) {
        self.excludes = excludes
        self.ids = ids
        self.never = never
    }

    init(_ object: TDObject?) {
        guard let object else { return }
        excludes = object.bool("exclude_selected")
        ids = Self.categories.filter { object.bool($0.field) }.map(\.id) + object.ints("chat_ids").sorted()
        never = object.ints("excluded_chat_ids").sorted()
    }

    var td: [String: Any] {
        var fields: [String: Any] = ["@type": "businessRecipients", "exclude_selected": excludes, "chat_ids": ids.filter { Self.category($0) == nil }, "excluded_chat_ids": never]
        for category in Self.categories { fields[category.field] = ids.contains(category.id) }
        return fields
    }
}
