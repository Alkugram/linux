import Foundation
import TDClient

/// Where the user's own forwards came from (the Mac's AlkuGramForwardSourceStore): the server names the source only in
/// Saved Messages, in the Replies chat and under a channel's posts in its group, so a forward made here is written down when
/// it is sent, in the account's `alkugram/forward-sources.json`.
public final class ForwardSources {
    public struct Source: Codable, Equatable {
        public var chat: Int64
        public var message: Int64
        /// When it was forwarded: the oldest go first.
        var t: Int
    }

    static let maxCount = 5000

    private let url: URL?
    private var loaded = false
    private var sources: [String: Source] = [:]
    /// Messages still being sent, under their temporary ids.
    private var pending: [String: Source] = [:]

    public init(url: URL?) { self.url = url }

    private static func key(_ chat: Int64, _ message: Int64) -> String { "\(chat):\(message)" }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let url, let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode([String: Source].self, from: data) { sources = value }
    }

    /// The answer of a `forwardMessages`: the new messages in the order of the forwarded ones, null where one was not.
    func sent(_ request: TDObject, _ answer: TDObject) {
        guard request.type == "forwardMessages", !request.bool("send_copy"), answer.type == "messages", let from = request.int("from_chat_id"),
              let messages = answer["messages"] as? [Any] else { return }
        let ids = request.ints("message_ids")
        guard ids.count == messages.count else { return }
        for (id, message) in zip(ids, messages) {
            guard let fields = message as? [String: Any] else { continue }
            let message = TDObject("message", fields)
            guard let chat = message.int("chat_id"), let new = message.int("id") else { continue }
            pending[Self.key(chat, new)] = Source(chat: from, message: id, t: Int(Date().timeIntervalSince1970))
        }
    }

    func apply(_ update: TDObject) {
        guard !pending.isEmpty, ["updateMessageSendSucceeded", "updateMessageSendFailed"].contains(update.type),
              let message = update.object("message"), let chat = message.int("chat_id"), let old = update.int("old_message_id"),
              let source = pending.removeValue(forKey: Self.key(chat, old)), update.type == "updateMessageSendSucceeded", let id = message.int("id") else { return }
        load()
        sources[Self.key(chat, id)] = source
        if sources.count > Self.maxCount {
            for (key, _) in sources.sorted(by: { $0.value.t < $1.value.t }).prefix(sources.count - Self.maxCount) { sources[key] = nil }
        }
        guard let url, let data = try? JSONEncoder().encode(sources) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    public func source(chat: Int64, message: Int64) -> Source? {
        load()
        return sources[Self.key(chat, message)]
    }
}
