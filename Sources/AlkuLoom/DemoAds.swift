import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    /// Invented advertisements: three for a channel, two posts apart, one for a bot's chat.
    public func installAds() {
        func ad(_ id: Int, _ title: String, _ text: String, _ button: String, _ url: String, photo: [String: Any]? = nil, large: Bool = false, recommended: Bool = false) -> [String: Any] {
            let words: [String: Any] = ["@type": "formattedText", "text": text, "entities": [Any]()]
            var sponsor: [String: Any] = ["@type": "advertisementSponsor", "url": url, "info": "Loom Books Ltd, Riga"]
            var content: [String: Any] = ["@type": "messageText", "text": words]
            if let photo { if large { content = ["@type": "messagePhoto", "photo": photo, "caption": words] } else { sponsor["photo"] = photo } }
            return ["@type": "sponsoredMessage", "message_id": id, "is_recommended": recommended, "can_be_reported": !recommended, "content": content, "sponsor": sponsor,
                    "title": title, "button_text": button, "accent_color_id": 3, "background_custom_emoji_id": 0, "additional_info": "Reg. no. 40001"]
        }
        server.on("getChatSponsoredMessages") { request in
            let bot = request.int("chat_id") != 4001
            let photo = ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": 320, "height": 240, "photo":
                ["@type": "file", "id": 41_901, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"] as [String: Any]] as [String: Any]] as [String: Any]]] as [String: Any]
            let list = bot ? [ad(900_000_001, "Loom Books", "Every book you own, sorted and searchable. Add them with the camera, lend them to friends.", "OPEN BOT", "https://t.me/loombooks")]
                : [ad(900_000_001, "Loom Books", "Every book you own, sorted and searchable.", "VIEW CHANNEL", "https://t.me/loombooks", photo: photo),
                   ad(900_000_002, "Harbour Maps", "Tide tables and charts for the whole coast, offline.", "VISIT SITE", "https://maps.example.org/tides?from=ad", photo: photo, large: true),
                   ad(900_000_003, "Slow Radio", "Field recordings, a new one every evening.", "VIEW CHANNEL", "https://t.me/slowradio", recommended: true)]
            return TDObject("sponsoredMessages", ["messages": list, "messages_between": bot ? 0 : 2])
        }
        server.on("reportChatSponsoredMessage") { request in
            guard request.string("option_id")?.isEmpty != false else { return TDObject("reportSponsoredResultOk") }
            return TDObject("reportSponsoredResultOptionRequired", ["title": "What is wrong with this ad?", "options": ["Scam or fraud", "Adult content", "I don't like it"].enumerated().map {
                ["@type": "reportOption", "id": "b\($0.offset)", "text": $0.element] as [String: Any]
            }])
        }
        server.on("toggleHasSponsoredMessagesEnabled") { _ in TDObject("ok") }
    }
    /// A paid chat in the search's results, and a channel's video with two advertisements over it.
    public func installPaidPlaces(_ account: Account) {
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": Self.paidChat, "title": "Harbour Maps", "type": ["@type": "chatTypeSupergroup", "supergroup_id": 8801, "is_channel": true] as [String: Any]] as [String: Any]]))
        server.on("getSearchSponsoredChats") { _ in
            TDObject("sponsoredChats", ["chats": [["@type": "sponsoredChat", "unique_id": 71, "chat_id": Self.paidChat, "sponsor_info": "Harbour Maps Ltd, Riga", "additional_info": "Reg. no. 40002"] as [String: Any]]])
        }
        server.push(TDObject("updateNewMessage", ["message": Self.paidVideo]))
        server.on("getMessageProperties", when: { $0.int("chat_id") == 4001 }) { request in
            TDObject("messageProperties", ["can_get_video_advertisements": request.int("message_id") == Self.paidVideoId, "can_be_forwarded": true])
        }
        server.on("getVideoMessageAdvertisements") { _ in
            func ad(_ id: Int, _ title: String, _ text: String) -> [String: Any] {
                ["@type": "videoMessageAdvertisement", "unique_id": id, "title": title, "text": text, "min_display_duration": 5, "max_display_duration": 12, "can_be_reported": true,
                 "sponsor": ["@type": "advertisementSponsor", "url": "https://t.me/loombooks", "info": "Loom Books Ltd, Riga"] as [String: Any], "additional_info": "Reg. no. 40001"]
            }
            return TDObject("videoMessageAdvertisements", ["advertisements": [ad(81, "Loom Books", "Every book you own, sorted and searchable. Lend them to friends."), ad(82, "Slow Radio", "Field recordings, a new one every evening.")],
                                                           "start_delay": 1, "between_delay": 2])
        }
        for method in ["reportSponsoredChat", "reportVideoMessageAdvertisement"] {
            server.on(method) { request in
                guard request.string("option_id")?.isEmpty != false else { return TDObject("reportSponsoredResultOk") }
                return TDObject("reportSponsoredResultOptionRequired", ["title": "What is wrong with this ad?", "options": [["@type": "reportOption", "id": "b0", "text": "Scam or fraud"]]])
            }
        }
    }
    static let paidChat: Int64 = 8801
    public static let paidVideoId: Int64 = 40_900
    static let paidVideo: [String: Any] = ["@type": "message", "id": paidVideoId, "chat_id": 4001, "date": Int(Date().timeIntervalSince1970) - 60, "is_channel_post": true,
        "sender_id": ["@type": "messageSenderChat", "chat_id": 4001] as [String: Any],
        "content": ["@type": "messageVideo", "caption": ["@type": "formattedText", "text": "The harbour at dawn"], "video": [
            "@type": "video", "duration": 40, "width": 1280, "height": 720, "file_name": "harbour.mp4", "mime_type": "video/mp4", "supports_streaming": true,
            "video": ["@type": "file", "id": 40_901, "size": 8_400_000] as [String: Any]] as [String: Any]] as [String: Any]]
}
