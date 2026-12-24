import Foundation

/// AlkuGram's views gain (the Mac's AlkuGramViewsTracker): remembers view counts of posts in the user's own channels
/// to show how many views they gained today, since local midnight. Telegram has no such API, so a sample is taken
/// whenever a post is drawn (at most every ten minutes) and two days of them are kept, in the account's
/// `alkugram/views.json`.
public final class ViewsTracker {
    public struct Sample: Codable, Equatable {
        public var t: Int
        public var v: Int
        public init(t: Int, v: Int) { self.t = t; self.v = v }
    }

    static let day = 24 * 60 * 60
    static let sampleInterval = 10 * 60
    static let maxKeys = 5000

    let url: URL?
    public private(set) var samples: [String: [Sample]] = [:]
    private var loaded = false
    private var saveScheduled = false

    public init(url: URL?) {
        self.url = url
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        if let url, let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode([String: [Sample]].self, from: data) {
            samples = value
        }
    }

    private func scheduleSave() {
        guard let url, !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            guard let data = try? JSONEncoder().encode(self.samples) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Records the current count of a post and returns its gain since local midnight (nil when unknown or none).
    public func gain(chat: Int64, message: Int64, posted: Int, views: Int, now: Int = Int(Date().timeIntervalSince1970),
                     startOfDay: Int? = nil) -> Int? {
        loadIfNeeded()
        let key = "\(chat):\(message)"
        var list = samples[key] ?? []
        var changed = false
        if let last = list.last {
            if now - last.t >= Self.sampleInterval {
                list.append(Sample(t: now, v: views))
                changed = true
            }
        } else {
            list.append(Sample(t: now, v: views))
            changed = true
        }
        // Two days of samples plus the newest one older than that (the baseline).
        if let index = list.lastIndex(where: { $0.t <= now - 2 * Self.day }), index > 0 {
            list.removeFirst(index)
            changed = true
        }
        if changed {
            samples[key] = list
            if samples.count > Self.maxKeys {
                for stale in samples.filter({ ($0.value.last?.t ?? 0) < now - 2 * Self.day }).map(\.key) { samples.removeValue(forKey: stale) }
            }
            scheduleSave()
        }
        // "Today" starts at local midnight, not 24 hours ago.
        let midnight = startOfDay ?? Int(Calendar.current.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(now))).timeIntervalSince1970)
        let result: Int
        if posted >= midnight {
            // Posted today: every view is today's.
            result = views
        } else if let before = list.last(where: { $0.t <= midnight }) {
            if let after = list.first(where: { $0.t > midnight }), after.t > before.t {
                // Samples come only while the post is on screen: the count at midnight between the last sample before
                // it and the first after it.
                let fraction = Double(midnight - before.t) / Double(after.t - before.t)
                let atMidnight = Double(before.v) + Double(after.v - before.v) * fraction
                result = views - Int(atMidnight.rounded())
            } else {
                result = views - before.v
            }
        } else if let first = list.first, first.t <= now - 10 * 60 {
            // No sample from before midnight: the gain since the post was first seen today.
            result = views - first.v
        } else {
            return nil
        }
        return result > 0 ? result : nil
    }
}
