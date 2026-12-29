import Foundation

/// Remembers view counts of posts in the user's own channels to tell how many views they gained since local midnight.
/// Telegram has no such API: a sample is taken whenever a post is shown and kept for two days.
public final class AlkuGramViewsTracker {
    public static let shared = AlkuGramViewsTracker()

    private struct Sample: Codable {
        var t: Int32
        var v: Int32
    }

    private static let day: Int32 = 24 * 60 * 60
    private static let sampleInterval: Int32 = 10 * 60
    private static let maxKeys = 5000

    private let lock = NSLock()
    private let calendar: Calendar
    private var file: URL?
    private var samples: [String: [Sample]] = [:]
    private var saveScheduled = false

    public init(calendar: Calendar = .current) { self.calendar = calendar }

    /// Reads what an earlier run remembered in `folder` and keeps the new samples there.
    public func open(_ folder: URL) {
        let file = folder.appendingPathComponent("alkugram-views.json")
        let stored = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: [Sample]].self, from: $0) } ?? [:]
        lock.lock()
        defer { lock.unlock() }
        self.file = file
        samples = stored.merging(samples) { ($0 + $1).sorted { $0.t < $1.t } }
    }

    private func scheduleSave() {
        guard file != nil, !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [weak self] in self?.save() }
    }

    func save() {
        lock.lock()
        saveScheduled = false
        let snapshot = samples, file = self.file
        lock.unlock()
        if let file, let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) }
    }

    /// Records the current view count and returns the gain since local midnight, nil when it is unknown or zero.
    public func gain(peerId: Int64, messageId: Int32, messageTimestamp: Int32, views: Int, at date: Date = Date()) -> Int? {
        let now = Int32(date.timeIntervalSince1970), value = Int32(clamping: views), key = "\(peerId):\(messageId)"
        lock.lock()
        defer { lock.unlock() }

        var list = samples[key] ?? [], changed = false
        if list.last.map({ now - $0.t >= Self.sampleInterval }) ?? true {
            list.append(Sample(t: now, v: value))
            changed = true
        }
        if let index = list.lastIndex(where: { $0.t <= now - 2 * Self.day }), index > 0 {
            list.removeFirst(index)
            changed = true
        }
        if changed {
            samples[key] = list
            if samples.count > Self.maxKeys { samples = samples.filter { ($0.value.last?.t ?? 0) >= now - 2 * Self.day } }
            scheduleSave()
        }

        let midnight = Int32(calendar.startOfDay(for: date).timeIntervalSince1970)
        let gained: Int32
        if messageTimestamp >= midnight {
            gained = value
        } else if let before = list.last(where: { $0.t <= midnight }) {
            if let after = list.first(where: { $0.t > midnight }), after.t > before.t {
                let fraction = Double(midnight - before.t) / Double(after.t - before.t)
                gained = value - Int32((Double(before.v) + Double(after.v - before.v) * fraction).rounded())
            } else {
                gained = value - before.v
            }
        } else if let first = list.first, first.t <= now - Self.sampleInterval {
            gained = value - first.v
        } else {
            return nil
        }
        return gained > 0 ? Int(gained) : nil
    }
}
