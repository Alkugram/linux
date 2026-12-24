import AlkuCore
import Foundation
import TDClient

/// The chat header's status line, worded as Telegram for macOS's `PeerStatusText` / `userPresenceText`
/// (TelegramUtils/PeerStatusText.swift, PresenceStrings.swift).
enum PeerStatus {
    /// A person's presence: "online", "last seen 5 minutes ago", "last seen today at 9:41", "last seen 3.12.26"…
    static func presence(_ status: TDObject?, strings: Strings, now: Date = Date()) -> (String, Bool) {
        guard let status else { return (strings("Peer.Status.longTimeAgo"), false) }
        switch status.type {
        case "userStatusOnline": return (strings("Peer.Status.online"), true)
        case "userStatusRecently": return (strings("Peer.Status.recently"), false)
        case "userStatusLastWeek": return (strings("Peer.Status.lastWeek"), false)
        case "userStatusLastMonth": return (strings("Peer.Status.lastMonth"), false)
        case "userStatusOffline":
            let seen = Int(status.int("was_online") ?? 0)
            let difference = Int(now.timeIntervalSince1970) - seen
            if difference < 59 { return (strings("Peer.Status.justNow"), false) }
            if difference < 60 * 60 { return (strings.plural("Peer.Status.minAgo", max(difference / 60, 1)), false) }
            let calendar = Calendar.current
            let date = Date(timeIntervalSince1970: TimeInterval(seen))
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let year = calendar.component(.year, from: now)
            func dated() -> String {
                strings("Time.last_seen") + " " + String(format: "%d.%02d.%02d", parts.day ?? 1, parts.month ?? 1, (parts.year ?? 2000) % 100)
            }
            if parts.year != year { return (dated(), false) }
            if calendar.isDate(date, inSameDayAs: now) { return (strings.plural("LastSeen.HoursAgo", difference / 3600), false) }
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
                let time = String(format: "%d:%02d", parts.hour ?? 0, parts.minute ?? 0)
                return (strings("Peer.Status.LastSeenAt").replacingFirst("%@", with: strings("Peer.Status.Yesterday")).replacingFirst("%@", with: time), false)
            }
            return (dated(), false)
        default:
            return (strings("Peer.Status.longTimeAgo"), false)
        }
    }

    /// A group's or channel's members: "4,567 members", with ", 1461 online" for groups when more than one is online.
    static func members(_ count: Int, online: Int, channel: Bool, strings: Strings) -> String {
        guard count > 0 else { return channel ? strings("Peer.Status.channel") : strings("Peer.Status.group") }
        let members = strings.plural(channel ? "Peer.Status.Subscribers" : "Peer.Status.Member", count, separated: true)
        guard !channel, online > 1 else { return members }
        return members + ", " + strings.plural("Peer.Status.Member.Online", online)
    }
}
