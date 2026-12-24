import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The weekly opening hours as business.hours.loom edits them (BusinessHoursLoom on the Mac): seven days, Monday first,
/// each closed, open round the clock (no hours) or open in sets of hours given in minutes from the day's start.
enum BusinessHours {
    static let day = 24 * 60, week = 7 * day

    /// TDLib's intervals split into days; a day covered whole is open without hours. An interval over midnight stays with
    /// the day it starts (the Mac's splitIntoWeekDays keeps it so while it ends before the next day's end).
    static func days(_ hours: TDObject?) -> [Value] {
        var sets = [[(from: Int, to: Int)]](repeating: [], count: 7)
        for (start, end) in intervals(hours) {
            var at = start
            while at < end {
                let index = at / day, dayEnd = (index + 1) * day
                // The last piece may run over midnight; anything longer is cut at the day's end.
                let stop = end - dayEnd > 0 && end - at <= day && at % day != 0 ? end : min(end, dayEnd)
                sets[index % 7].append((at % day, stop - index * day))
                at = stop
            }
        }
        return sets.map { list in
            let whole = list.count == 1 && list[0].from == 0 && list[0].to == day
            return .record(["open": .bool(!list.isEmpty), "hours": .list(whole ? [] : list.enumerated().map { id, set in
                .record(["id": .int(id), "from": .int(set.from), "to": .int(set.to)])
            })])
        }
    }

    static func intervals(_ hours: TDObject?) -> [(Int, Int)] {
        (hours?.objects("opening_hours") ?? []).compactMap {
            guard let start = $0.int("start_minute"), let end = $0.int("end_minute"), end > start else { return nil }
            return (Int(start), Int(end))
        }.sorted { $0.0 < $1.0 }
    }

    /// `business.schedule`: what saving would store; .null when off, "invalid" when two sets overlap, also from Sunday into
    /// Monday.
    static func schedule(enabled: Bool, zone: String, days: [Value]) -> Value {
        guard enabled, !zone.isEmpty else { return .null }
        var result: [(Int, Int)] = [], filled = IndexSet()
        for (index, value) in days.prefix(7).enumerated() {
            guard case let .record(fields) = value, fields["open"]?.isTruthy == true else { continue }
            let start = index * day
            let sets = (fields["hours"]?.asList ?? []).compactMap { set -> (Int, Int)? in
                guard case let .record(f) = set, let from = f["from"]?.asInt, let to = f["to"]?.asInt, from <= to else { return nil }
                return (start + from, start + to)
            }
            for (from, to) in sets.isEmpty ? [(start, start + day)] : sets where to > from {
                var minutes = IndexSet(integersIn: from..<min(to, week))
                if to > week { minutes.insert(integersIn: 0..<(to - week)) }
                guard filled.intersection(minutes).isEmpty else { return .string("invalid") }
                filled.formUnion(minutes)
                result.append((from, to))
            }
        }
        var merged: [(Int, Int)] = []
        for (from, to) in result.sorted(by: { $0.0 < $1.0 }) {
            if let last = merged.last, last.1 >= from { merged[merged.count - 1].1 = max(last.1, to) } else { merged.append((from, to)) }
        }
        return value(zone: zone, merged)
    }

    static func value(zone: String, _ intervals: [(Int, Int)]) -> Value {
        .record(["timezone": .string(zone), "intervals": .list(intervals.map { .list([.int($0.0), .int($0.1)]) })])
    }

    /// `business.hours` for the page.
    static func editable(_ hours: TDObject?) -> Value {
        .record([
            "ready": .bool(true), "enabled": .bool(hours != nil), "timezone": .string(hours?.string("time_zone_id") ?? ""), "days": .list(days(hours)),
            // As saving would write them, so that an untouched page has nothing to save.
            "saved": hours.map { schedule(enabled: true, zone: $0.string("time_zone_id") ?? "", days: days($0)) } ?? .null,
        ])
    }

    /// `setBusinessOpeningHours` for a schedule; .null takes the hours away.
    static func request(_ schedule: Value) -> TDObject {
        guard case let .record(fields) = schedule, let zone = fields["timezone"]?.asString else { return TDObject("setBusinessOpeningHours", ["opening_hours": NSNull()]) }
        let intervals = (fields["intervals"]?.asList ?? []).compactMap { value -> [String: Any]? in
            guard let pair = value.asList, pair.count == 2, let start = pair[0].asInt, let end = pair[1].asInt else { return nil }
            return ["@type": "businessOpeningHoursInterval", "start_minute": start, "end_minute": end]
        }
        return TDObject("setBusinessOpeningHours", ["opening_hours": ["@type": "businessOpeningHours", "time_zone_id": zone, "opening_hours": intervals] as [String: Any]])
    }

    /// `business.time`: 540 → "9:00", or "9:00 AM" where the clock has twelve hours.
    static func time(_ minutes: Int) -> String {
        let zone = TimeZone(identifier: "UTC")!
        return TimeFormat.time(Date(timeIntervalSince1970: Double(minutes % day) * 60), seconds: false, timeZone: zone)
    }
}
