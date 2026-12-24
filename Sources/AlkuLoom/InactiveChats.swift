import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The Mac's page for an account that is in too many groups and channels (channel.inactive.loom, InactiveChannelsUI): the
/// least active ones, from which some can be left. `reason` is "Join.ChannelsTooMuch" or another of the Mac's strings.
public final class InactiveChats {
    private let account: Account, avatars: Avatars, strings: Strings, modals: ModalHost
    public var onPremium: (() -> Void)?
    public var onLeft: ((Int64) -> Void)?

    public init(account: Account, avatars: Avatars, strings: Strings, modals: ModalHost) {
        (self.account, self.avatars, self.strings, self.modals) = (account, avatars, strings, modals)
    }

    /// inactiveChannelsActivity: whole weeks, months or years since `date`.
    static func activity(_ date: Date, now: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) -> (unit: String, count: Int) {
        let end = calendar.startOfDay(for: now), start = min(calendar.startOfDay(for: date), end)
        let passed = calendar.dateComponents([.year, .month, .day], from: start, to: end)
        let years = passed.year ?? 0, months = passed.month ?? 0
        if years > 0 { return ("year", years + (months > 6 ? 1 : 0)) }
        if months > 0 { return ("month", months) }
        return ("week", Int((Double(passed.day ?? 0) / 7).rounded()))
    }

    private func record(_ chats: [Int64]?, _ limit: TDObject?) -> Value {
        .record([
            "isPremium": .bool(account.store.options["is_premium"] as? Bool == true), "premiumIsBlocked": .bool(limit == nil),
            "freeLimit": .int(Int(limit?.int("default_value") ?? 0)), "premiumLimit": .int(Int(limit?.int("premium_value") ?? 0)),
            "channels": chats.map { ids in .list(ids.compactMap { account.store.chats[$0] }.map { chat in
                let activity = Self.activity(Date(timeIntervalSince1970: TimeInterval(chat.lastMessage?.int("date") ?? 0)))
                return .record(["id": .string("\(chat.id)"), "title": .string(chat.title), "compactTitle": .string(chat.title),
                                "activity": .record(["unit": .string(activity.unit), "count": .int(activity.count)]), "avatar": .string(avatars.name(for: chat, size: 30))])
            }) } ?? .null,
        ])
    }

    public func open(reason: String = "Join.ChannelsTooMuch") {
        var modal: Modal?
        modal = modals.open("channel.inactive", state: ["reason": .string(reason)], libraries: ["inactiveChannels"], implement: { [self] libraries in
            libraries.implementSource("inactiveChannels.state") { [self] _, _, emit in
                emit(record(nil, nil))
                Task { @MainActor [self] in
                    let limit = try? await account.client.request(TDObject("getPremiumLimit", ["limit_type": ["@type": "premiumLimitTypeSupergroupCount"]]))
                    let ids = (try? await account.client.request(TDObject("getInactiveSupergroupChats")))?.ints("chat_ids") ?? []
                    await account.loadChats(ids)
                    emit(record(ids, limit))
                    LoomTransaction.flush()
                }
                return {}
            }
            libraries.implementAction("inactiveChannels.upgrade") { [self] _, call in
                call.reply()
                if let modal { modals.cancel(modal) }
                onPremium?()
            }
            libraries.implementAction("inactiveChannels.leave") { [self] args, call in
                call.reply()
                guard case let .list(ids)? = args.first else { return }
                let chats = ids.compactMap { Int64($0.text) }, title = args[1].text, names = args[2].text, leave = args[3].text
                Task { @MainActor [self] in
                    guard await modals.confirm(title: title, text: names, ok: leave, destructive: true) else { return }
                    for chat in chats {
                        do { try await account.removeChat(chat); onLeft?(chat) } catch {
                            modals.toast((error as? TDError)?.message ?? "\(error)")
                            break
                        }
                    }
                    LoomTransaction.flush()
                }
            }
        }) { _ in modal = nil }
    }
}
