import Foundation

/// What the Mac's confirmations for the message actions ask, decided from TDLib's message properties
/// (ChatController+DeletionActions.swift, ChatMessageMenuItems.swift's pin item, ChatController+PinnedActions.swift).
public enum MessageActions {
    /// How a deletion is confirmed.
    public struct DeletePlan: Equatable {
        /// A checkbox "Delete for Me and <name>" / "Delete for Everyone", checked at first: both kinds are possible.
        public var offersForEveryone: Bool
        /// Only a deletion for everyone is possible (supergroups and channels).
        public var mustForEveryone: Bool
        /// Every message is one AlkuGram kept after it was deleted: only the local copy goes.
        public var localOnly: Bool

        public init(offersForEveryone: Bool, mustForEveryone: Bool, localOnly: Bool) {
            self.offersForEveryone = offersForEveryone
            self.mustForEveryone = mustForEveryone
            self.localOnly = localOnly
        }

        /// `revoke` for deleteMessages: the checkbox's state, or always where only that is possible.
        public func revoke(checked: Bool) -> Bool { mustForEveryone || (offersForEveryone && checked) }
    }

    /// One message's deletion rights: getMessageProperties' can_be_deleted_only_for_self / can_be_deleted_for_all_users,
    /// and whether it is a message kept after deletion.
    public struct DeleteRights: Equatable {
        public var forSelf: Bool
        public var forAll: Bool
        public var kept: Bool

        public init(forSelf: Bool, forAll: Bool, kept: Bool = false) {
            self.forSelf = forSelf
            self.forAll = forAll
            self.kept = kept
        }
    }

    /// The plan for messages: Saved Messages never offers "for everyone" (the Mac: peer.id == context.peerId).
    public static func deletePlan(_ rights: [DeleteRights], savedMessages: Bool) -> DeletePlan? {
        let live = rights.filter { !$0.kept }
        if live.isEmpty { return rights.isEmpty ? nil : DeletePlan(offersForEveryone: false, mustForEveryone: false, localOnly: true) }
        guard live.allSatisfy({ $0.forSelf || $0.forAll }) else { return nil }
        let must = live.allSatisfy { !$0.forSelf && $0.forAll }
        let offers = !savedMessages && !must && live.allSatisfy { $0.forAll }
        return DeletePlan(offersForEveryone: offers, mustForEveryone: must, localOnly: false)
    }

    /// How pinning is confirmed (ChatMessageMenuItems.swift): Saved Messages and channels pin at once; groups ask
    /// with "Notify all members" (checked); a private chat asks with "Pin for me and <name>" (not checked).
    public enum PinPlan: Equatable {
        case direct
        case notifyMembers
        case pinForPeer(String)
    }

    public static func pinPlan(chatType: String, isChannel: Bool, savedMessages: Bool, peerName: String) -> PinPlan {
        if savedMessages || isChannel { return .direct }
        switch chatType {
        case "chatTypePrivate", "chatTypeSecret": return .pinForPeer(peerName)
        default: return .notifyMembers
        }
    }

    /// pinChatMessage's `disable_notification` and `only_for_self` for the dialog's answer.
    public static func pinFlags(_ plan: PinPlan, checked: Bool) -> (silent: Bool, onlyForSelf: Bool) {
        switch plan {
        case .direct: return (false, false)
        case .notifyMembers: return (!checked, false)
        case .pinForPeer: return (false, !checked)
        }
    }

    /// The messages from `anchor` to `target` in `ordered` (the history's order), for a shift-click range.
    public static func range(_ ordered: [Int64], from anchor: Int64, to target: Int64) -> [Int64] {
        guard let a = ordered.firstIndex(of: anchor), let b = ordered.firstIndex(of: target) else { return [target] }
        return Array(ordered[min(a, b)...max(a, b)])
    }

    /// "Name, [date]", over each message of a copy (copiedMessageHeader).
    public static func header(_ name: String, date: Int, timeZone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.timeZone = timeZone
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "dd.MM.yyyy HH:mm"
        return "\(name), [\(format.string(from: Date(timeIntervalSince1970: TimeInterval(date))))]"
    }

    /// What Ctrl+C copies from a selection, as the Mac's ChatSelectText.copy: in the history's order, each message
    /// under "> Name, [date]:" (copiedMessageHeader), messages apart by a blank line.
    public static func copyText(_ messages: [(name: String, date: Int, text: String)], timeZone: TimeZone = .current) -> String {
        messages.map { "> \(header($0.name, date: $0.date, timeZone: timeZone)):\n\($0.text)" }.joined(separator: "\n\n")
    }
}
