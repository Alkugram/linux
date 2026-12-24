import AlkuCore
import Foundation

/// What of News this device alone keeps, since TDLib has nothing for it: the channels hidden from For You, the posts
/// liked and read here, and the Feed Settings. One JSON file in the account's folder.
public final class NewsLocal {
    struct Channel: Codable, Equatable { var id: Int64, title: String }
    struct State: Codable, Equatable {
        var hidden: [Channel] = []
        /// Identities of posts, oldest first.
        var liked: [String] = [], viewed: [String] = []
        var tab = 0, mode = 0, readerMode = 1
        var excludesArchive = false, folder: Int64 = 0
        var translateTo: String?, doNotTranslate: [String] = []
    }
    static let likedLimit = 500, viewedLimit = 5000
    let url: URL?
    private var saving = false
    var later: (Double, @escaping () -> Void) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }

    private(set) var viewed: Set<String> = []
    var state = State() { didSet { if state != oldValue { save() } } }

    /// `url` nil keeps nothing (demo mode, shots).
    public init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url), let kept = try? JSONDecoder().decode(State.self, from: data) { state = kept }
        viewed = Set(state.viewed)
    }

    public var readerMode: Int { state.readerMode }
    /// For shots.
    public func set(mode: Int) { state.mode = mode; state.readerMode = mode }

    private func save() {
        guard let url, !saving else { return }
        saving = true
        later(1) { [weak self] in
            guard let self else { return }
            self.saving = false
            if let data = try? JSONEncoder().encode(self.state) { try? SafeFile.write(data, to: url) }
        }
    }

    func hides(_ chat: Int64) -> Bool { state.hidden.contains { $0.id == chat } }
    func setHidden(_ chat: Int64, title: String, _ hidden: Bool) {
        state.hidden.removeAll { $0.id == chat }
        if hidden { state.hidden.insert(Channel(id: chat, title: title), at: 0) }
    }
    func likes(_ identity: String) -> Bool { state.liked.contains(identity) }
    func setLiked(_ identity: String, _ liked: Bool) {
        state.liked.removeAll { $0 == identity }
        if liked { state.liked = (state.liked + [identity]).suffix(Self.likedLimit) }
    }
    /// True when the post was not known as read.
    func view(_ identity: String) -> Bool {
        guard viewed.insert(identity).inserted else { return false }
        state.viewed.append(identity)
        if state.viewed.count > Self.viewedLimit {
            state.viewed.removeFirst(state.viewed.count - Self.viewedLimit)
            viewed = Set(state.viewed)
        }
        return true
    }
}
