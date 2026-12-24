import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The birthday banners above the chat list, as the Mac's ChatListBirthdayItem and ChatListAddBirthdayItem: contacts
/// whose birthday is today (updateContactCloseBirthdays) and "Add your birthday!" when Telegram suggests it
/// (suggestedActionSetBirthdate). Drawn by ChatListBirthdayBanner of chatlist.list.loom.
public final class Birthdays {
    public static let key = "birthdays"
    let account: Account
    let avatars: Avatars
    let strings: Strings
    public var palette: Palette
    public var now: () -> Date = Date.init
    public var onChange: (() -> Void)?
    public private(set) var suggestsOwn = false
    private var close: [(user: Int64, day: Int, month: Int)] = []

    public init(account: Account, avatars: Avatars, strings: Strings, palette: Palette) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        self.palette = palette
    }

    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateContactCloseBirthdays":
            // Also yesterday's and tomorrow's.
            close = update.objects("close_birthday_users").compactMap { item in
                guard let user = item.int("user_id"), let date = item.object("birthdate"), let day = date.int("day"), let month = date.int("month") else { return nil }
                return (user, Int(day), Int(month))
            }
        case "updateSuggestedActions":
            func has(_ key: String) -> Bool { update.objects(key).contains { $0.type == "suggestedActionSetBirthdate" } }
            if has("added_actions") { suggestsOwn = true } else if has("removed_actions") { suggestsOwn = false } else { return }
        default: return
        }
        onChange?()
    }

    /// The contacts to congratulate today.
    public var today: [Int64] {
        let parts = Calendar(identifier: .gregorian).dateComponents([.day, .month, .year], from: now())
        // On the 28th of a year without the 29th of February, those born on it too.
        let leap = (parts.year! % 4 == 0 && parts.year! % 100 != 0) || parts.year! % 400 == 0
        return close.filter { item in
            (item.day == parts.day && item.month == parts.month) || (!leap && item.day == 29 && item.month == 2 && parts.day == 28 && parts.month == 2)
        }.map(\.user).filter { account.store.users[$0] != nil }
    }

    private var words: (title: String, info: String)? {
        if suggestsOwn { return (strings("ChatList.Birthday.Add.Title"), strings("ChatList.Birthday.Add.Info")) }
        let people = today
        guard let first = people.first else { return nil }
        let title = people.count == 1 ? strings("ChatList.BirthdaySingleTitle").replacingOccurrences(of: "%@", with: account.store.users[first]?.firstName ?? "")
            : strings.plural("ChatList.BirthdayMultipleTitle", people.count)
        return (title, strings.plural("ChatList.BirthdayInfoNew", people.count))
    }

    private var shownAvatars: [String] {
        suggestsOwn ? [] : today.prefix(2).map { avatars.name(forUser: account.store.users[$0], id: $0, size: 30) }
    }

    private var shownBanner: ListBanner? { words.map { ListBanner(title: $0.title, info: $0.info, avatars: shownAvatars) } }

    /// The row for `chatList.rows`; nil when there is nothing to say.
    public func row(width: CGFloat = 380) -> Value? { shownBanner?.row(id: Self.key, width: width, palette: palette) }

    /// `birthdayBanner`: the texts and their sizes at the list's width.
    public func layout(width: CGFloat) -> Value { shownBanner?.layout(width: width) ?? .null }

    /// Hides the banner that is shown, on all the user's devices.
    public func dismiss() {
        if suggestsOwn {
            suggestsOwn = false
            account.client.send(TDObject("hideSuggestedAction", ["action": ["@type": "suggestedActionSetBirthdate"]]))
        } else {
            close = []
            account.client.send(TDObject("hideContactCloseBirthdays"))
        }
        onChange?()
    }

    /// Puts the birthday on the user's profile; the year only when they want it known. nil, or what went wrong.
    public func set(_ date: Date, withYear: Bool) async -> String? {
        let parts = Calendar(identifier: .gregorian).dateComponents([.day, .month, .year], from: date)
        do {
            _ = try await account.client.request(TDObject("setBirthdate", ["birthdate": ["@type": "birthdate", "day": parts.day!, "month": parts.month!, "year": withYear ? parts.year! : 0]]))
            if suggestsOwn { dismiss() }
            return nil
        } catch { return (error as? TDError)?.message ?? error.localizedDescription }
    }
}
