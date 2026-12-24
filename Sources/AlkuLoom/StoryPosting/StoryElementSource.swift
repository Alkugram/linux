import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Makes what goes on a story's canvas out of what was picked: reads stickers' files, asks for the weather and for what a
/// link leads to, and knows how many of each a story takes.
public final class StoryElementSource {
    private let account: Account, emoji: CustomEmoji, strings: Strings

    public init(account: Account, customEmoji: CustomEmoji, strings: Strings) {
        self.account = account
        emoji = customEmoji
        self.strings = strings
    }

    private var isPremium: Bool { account.store.myId.flatMap { account.store.users[$0]?.isPremium } == true }

    private func option(_ name: String, _ usual: Int) -> Int { account.store.options[name].flatMap { TDObject(["v": $0]).int("v") }.map(Int.init) ?? usual }

    /// Why the story cannot take one more; nil when it can.
    public func refusal(_ content: StoryElement.Content, among elements: [StoryElement]) -> String? {
        let kind = StoryElement(id: 0, content).kind, count = elements.filter { $0.kind == kind }.count
        switch kind {
        case .picture: return nil
        case .link: return count < option("story_link_area_count_max", 3) ? nil : strings("EditImage.CanvasController.LinkStickerLimit")
        case .reaction: return count < option("story_suggested_reaction_area_count_max", isPremium ? 5 : 1) ? nil : strings("EditImage.CanvasController.ReactionStickerLimit")
        case .weather: return count < 1 ? nil : strings("EditImage.CanvasController.WeatherStickerLimit")
        case .place: return count < 10 ? nil : strings("AlkuGram.Story.ElementLimit")
        case .message, .gift: return count < 1 ? nil : strings("AlkuGram.Story.ElementLimit")
        }
    }

    /// Link stickers are for Premium; links to a post or a gift are not.
    public func needsPremium(_ content: StoryElement.Content) -> Bool { if case .link = content { return !isPremium } else { return false } }

    // MARK: Pictures

    /// A `sticker` object; nil when its file does not come.
    public func sticker(_ sticker: TDObject, done: @escaping (StoryElement.Content?) -> Void) { file(sticker) { done($0.map { .sticker($0) }) } }

    private func file(_ sticker: TDObject, done: @escaping (StoryElement.Sticker?) -> Void) {
        let file = sticker.object("sticker"), id = file?.int("id").map(Int.init), mask = sticker.object("full_type")?.bool("needs_repainting") == true
        func look() -> StoryElement.Sticker? { emoji.path(file, then: { again() }).map { .init(path: $0, file: id, isMask: mask) } }
        var answered = false
        func again() {
            guard !answered, let made = look() else { return }
            answered = true
            done(made)
        }
        again()
    }

    /// An emoji, or a custom one with its id.
    public func emoji(_ text: String, _ custom: Int64?, done: @escaping (StoryElement.Content?) -> Void) {
        guard let custom else { done(.emoji(text)); return }
        find(custom) { [weak self] sticker in
            guard let self, let sticker else { done(nil); return }
            self.sticker(sticker, done: done)
        }
    }

    public func reaction(_ key: String, done: @escaping (StoryElement.Content?) -> Void) {
        guard let custom = MessageReactions.customId(key) else { done(.reaction(key: key, nil)); return }
        find(custom) { [weak self] sticker in
            guard let self, let sticker else { done(nil); return }
            self.file(sticker) { done(.reaction(key: key, $0)) }
        }
    }

    private func find(_ id: Int64, done: @escaping (TDObject?) -> Void) {
        if let sticker = emoji.sticker(id) { done(sticker); return }
        account.client.send(TDObject("getCustomEmojiStickers", ["custom_emoji_ids": [String(id)]])) { done($0.objects("stickers").first) }
    }

    private var stills: [Int64: LoomCGImage] = [:], asked: Set<Int64> = []
    /// A custom emoji's first frame; `then` runs once it has come.
    public func still(_ id: Int64, then: @escaping () -> Void) -> LoomCGImage? {
        if let known = stills[id] { return known }
        guard asked.insert(id).inserted else { return nil }
        find(id) { [weak self] sticker in
            guard let self, let sticker else { return }
            self.file(sticker) { file in
                guard let file, let picture = StickerStill.picture(file) else { return }
                self.stills[id] = .bgra(file.isMask ? StickerPixels.repaint(picture.pixels, RGBA(1, 1, 1)) : picture.pixels, width: picture.width, height: picture.height)
                then()
            }
        }
        return stills[id]
    }

    // MARK: Areas

    public func place(_ place: PickedPlace) -> StoryElement.Content {
        let title = place.venue?.string("title") ?? ""
        return .place(latitude: place.latitude, longitude: place.longitude, title: title.isEmpty ? LocationPicker.text(place.latitude, place.longitude) : title)
    }

    /// The weather there now, as Telegram's server knows it.
    @MainActor public func weather(_ place: PickedPlace) async -> StoryElement.Content? {
        guard let now = try? await account.client.request(TDObject("getCurrentWeather", ["location": place.location])), let sign = now.string("emoji"), !sign.isEmpty,
              let temperature = now.double("temperature"), temperature.isFinite else { return nil }
        return .weather(temperature: temperature, emoji: sign)
    }

    /// A link sticker, or the post or gift the link leads to when a story may show it.
    @MainActor public func link(_ url: String, title: String) async -> StoryElement.Content {
        let link = StoryElement.Content.link(url: url, title: title)
        guard let parts = URLComponents(string: url), ["t.me", "telegram.me"].contains(parts.host?.lowercased() ?? "") else { return link }
        let path = parts.path.split(separator: "/").map(String.init)
        if path.count == 2, path[0].lowercased() == "nft" {
            guard let gift = try? await account.client.request(TDObject("getUpgradedGift", ["name": path[1]])) else { return link }
            let made = StoryElement.Content.gift(name: gift.string("name") ?? path[1], title: gift.string("title") ?? path[1],
                                                 detail: "#\(gift.int("number") ?? 0)",
                                                 color: Int(gift.object("backdrop")?.object("colors")?.int("center_color") ?? 0x4A5080), nil)
            guard let sticker = gift.object("model")?.object("sticker") else { return made }
            return await withCheckedContinuation { go in
                var answered = false
                func answer(_ picture: StoryElement.Sticker?) {
                    guard !answered else { return }
                    answered = true
                    guard case let .gift(name, title, detail, color, _) = made else { return }
                    go.resume(returning: .gift(name: name, title: title, detail: detail, color: color, picture))
                }
                file(sticker) { answer($0) }
                // Without its picture then.
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { answer(nil) }
            }
        }
        guard path.count >= 2, path.dropFirst().contains(where: { Int64($0) != nil }), let info = try? await account.client.request(TDObject("getMessageLinkInfo", ["url": url])),
              let message = info.object("message"), let id = message.int("id"), let chat = message.int("chat_id"),
              let may = try? await account.client.request(TDObject("getMessageProperties", ["chat_id": chat, "message_id": id])), may.bool("can_be_shared_in_story") else { return link }
        let content = message.object("content"), text = (content?.object("text") ?? content?.object("caption"))?.string("text") ?? ""
        return .message(chat: chat, message: id, title: account.store.chats[chat]?.title ?? parts.path, text: String(text.prefix(400)))
    }

    // MARK: The window for a link (media.story_link.loom)

    /// Asks for an address and a label; the page's card of the Mac is left out.
    public func askLink(_ modals: ModalHost, address: String = "", title: String = "", done: @escaping (_ url: String, _ title: String) -> Void) {
        modals.open("media.story_link", state: ["address": .string(address), "label": .string(title)], libraries: ["storyLink"], implement: { libraries in
            libraries.implement("storyLink.url") { .string(StoryElement.url($0.first?.text ?? "")) }
            libraries.implementSource("storyLink.preview") { args, _, update in
                update(.record(["url": .string(args.first?.text ?? ""), "page": .null, "revision": .int(1)]))
                return {}
            }
            libraries.implement("storyLink.image") { _ in .null }
            libraries.implementAction("storyLink.done") { args, _ in
                guard args.count > 1 else { return }
                let url = StoryElement.url(args[0].text)
                if !url.isEmpty { done(url, String(args[1].text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))) }
            }
        }) { _ in }
    }
}
