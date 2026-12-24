import AlkuCore
import Foundation
import LoomUI
import TDClient

/// Small pictures of stories for lists: `storyTile:<chat>:<story>:<0|1>` (1: the picture itself, 0: the blurred one that
/// comes with it). Files are downloaded when first asked for; `onChange` tells that one came.
public final class StoryTiles {
    private let account: Account
    private var paths: [Int64: String] = [:]
    private var asked: Set<Int64> = []
    private var images: [String: LoomCGImage] = [:]
    /// Pictures that are no story's but look like one (a bot's previews), by "chat:id".
    private var others: [String: TDObject] = [:]
    public var onChange: [ObjectIdentifier: () -> Void] = [:]

    public init(account: Account) { self.account = account }

    private static func file(_ story: TDObject) -> TDObject? {
        let content = story.object("content")
        if let video = content?.object("video") { return video.object("thumbnail")?.object("file") }
        let sizes = content?.object("photo")?.objects("sizes") ?? []
        return (sizes.first { ($0.int("width") ?? 0) >= 160 } ?? sizes.last)?.object("photo")
    }

    private func path(_ file: TDObject?) -> String? {
        guard let file else { return nil }
        if let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty { return path }
        return file.int("id").flatMap { paths[$0] }
    }

    /// The image name for a story's tile; "" when it has no picture.
    public func name(_ story: TDObject) -> String {
        let key = "storyTile:\(story.int("poster_chat_id") ?? 0):\(story.int("id") ?? 0)"
        let file = Self.file(story)
        if path(file) != nil { return key + ":1" }
        if let id = file?.int("id"), id != 0, asked.insert(id).inserted {
            account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 1, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
                guard let self, let path = self.path(file) else { return }
                self.paths[id] = path
                for body in self.onChange.values { body() }
                LoomTransaction.flush()
            }
        }
        return Self.mini(story) != nil || file != nil ? key + ":0" : ""
    }

    /// The same for a picture that only looks like a story: `poster_chat_id`, `id` and `content` are enough.
    public func picture(like: TDObject) -> String {
        others["\(like.int("poster_chat_id") ?? 0):\(like.int("id") ?? 0)"] = like
        return name(like)
    }

    private static func mini(_ story: TDObject) -> String? {
        let content = story.object("content")
        return (content?.object("video") ?? content?.object("photo"))?.object("minithumbnail")?.string("data")
    }

    public func image(_ name: String) -> LoomCGImage? {
        if let image = images[name] { return image }
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count == 4, let chat = Int64(parts[1]), let id = Int(parts[2]), let story = others[parts[1] + ":" + parts[2]] ?? account.stories.story(chat, id) else { return nil }
        var image: LoomCGImage?
        if parts[3] == "0" {
            image = Self.mini(story).flatMap { Data(base64Encoded: $0) }.flatMap { ChatHistoryLibrary.decodePicture([UInt8]($0)) }
        } else if let path = path(Self.file(story)) {
            image = path.hasPrefix("demo:") ? DemoStories.picture(path) : FileManager.default.contents(atPath: path).flatMap { ChatHistoryLibrary.decodePicture([UInt8]($0)) }
        }
        if images.count > 200 { images.removeAll() }
        // The documents draw it as given: a tile's proportions.
        image = image?.middle(1 / 1.36)
        images[name] = image
        return image
    }
}
