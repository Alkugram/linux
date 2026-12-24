import AlkuCore
import Foundation
import TDClient

extension Demo {
    /// Demo messages for the cards media rows, in the Linux Porting group (3001); ids from 40_000.
    static func cardsMessages(now t: Int) -> [TDObject] {
        var result: [TDObject] = []
        var next: Int64 = 40_000
        let chat: Int64 = 3001
        func message(_ content: [String: Any], ago: Int, from sender: Int64? = nil, outgoing: Bool = false) {
            next += 1
            result.append(TDObject([
                "@type": "message", "id": next, "chat_id": chat, "date": t - ago, "is_outgoing": outgoing,
                "sender_id": ["@type": "messageSenderUser", "user_id": outgoing ? 1000 : (sender ?? 2002)],
                "content": content, "edit_date": 0,
            ]))
        }
        func demoPhoto(_ id: Int) -> [String: Any] {
            ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": 320, "height": 240,
                                          "photo": ["@type": "file", "id": id, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"]]]]]
        }
        func text(_ s: String) -> [String: Any] { ["@type": "formattedText", "text": s, "entities": []] }
        func option(_ s: String, _ votes: Int, _ percent: Int, chosen: Bool = false) -> [String: Any] {
            ["@type": "pollOption", "text": text(s), "voter_count": votes, "vote_percentage": percent, "is_chosen": chosen, "is_being_chosen": false]
        }

        message(["@type": "messageLocation", "location": ["@type": "location", "latitude": 59.9343, "longitude": 30.3351, "horizontal_accuracy": 0],
                 "live_period": 0, "expires_in": 0, "heading": 0, "proximity_alert_radius": 0], ago: 240, from: 2006)
        message(["@type": "messageVenue", "venue": [
            "@type": "venue", "location": ["@type": "location", "latitude": 59.9356, "longitude": 30.3260],
            "title": "Loom Coffee", "address": "12 Nevsky Prospekt, St Petersburg", "provider": "foursquare", "id": "demo", "type": "",
        ]], ago: 230, outgoing: true)

        message(["@type": "messageContact", "contact": [
            "@type": "contact", "phone_number": "79001234567", "first_name": "Igor", "last_name": "Belov", "vcard": "", "user_id": 2005,
        ]], ago: 200, from: 2002)
        message(["@type": "messageContact", "contact": [
            "@type": "contact", "phone_number": "4915112345678", "first_name": "Build", "last_name": "Server", "vcard": "BEGIN:VCARD\nEND:VCARD", "user_id": 0,
        ]], ago: 190, outgoing: true)

        message(["@type": "messageGift", "gift": [
            "@type": "gift", "id": "5170145012310081615", "star_count": 50, "default_sell_star_count": 40, "upgrade_star_count": 0,
            "sticker": ["@type": "sticker", "emoji": "🧸"],
        ], "sender_id": ["@type": "messageSenderUser", "user_id": 2005], "receiver_id": ["@type": "messageSenderUser", "user_id": 1000],
           "received_gift_id": "", "text": text(""), "sell_star_count": 40, "prepaid_upgrade_star_count": 0,
           "is_private": false, "is_saved": false, "can_be_upgraded": false, "was_converted": false, "was_upgraded": false, "was_refunded": false],
                ago: 140, from: 2005)

        message(["@type": "messageGift", "gift": DemoServer.gift(4), "sender_id": Account.sender(1000), "receiver_id": Account.sender(2002), "received_gift_id": "", "text": text(""), "sell_star_count": 170, "prepaid_upgrade_star_count": 0,
                 "is_private": false, "is_saved": true, "can_be_upgraded": true, "was_converted": false, "was_upgraded": false, "was_refunded": false], ago: 136, outgoing: true)
        message(["@type": "messageUpgradedGift", "gift": DemoServer.collectible(1), "sender_id": Account.sender(2005), "receiver_id": Account.sender(1000), "origin": ["@type": "upgradedGiftOriginTransfer"],
                 "received_gift_id": "gift2", "is_saved": true, "can_be_transferred": true, "was_transferred": false], ago: 132, from: 2005)

        message(["@type": "messageDice", "emoji": "🎲", "value": 5, "success_animation_frame_number": 0], ago: 120, from: 2002)
        message(["@type": "messageDice", "emoji": "🎯", "value": 6, "success_animation_frame_number": 0], ago: 110, outgoing: true)
        // A poll you voted in: results with bars.
        message(["@type": "messagePoll", "poll": [
            "@type": "poll", "id": "7001", "question": text("Which desktop should the first Linux build target?"),
            "options": [option("GNOME", 7, 58, chosen: true), option("KDE Plasma", 4, 33), option("Something else", 1, 9)],
            "total_voter_count": 12, "recent_voter_ids": [], "is_anonymous": true,
            "can_see_results": true, "allows_revoting": true,
            "type": ["@type": "pollTypeRegular"], "open_period": 0, "close_date": 0, "is_closed": false,
        ]], ago: 80, from: 2002)
        // A quiz nobody here has answered yet: empty rings.
        message(["@type": "messagePoll", "poll": [
            "@type": "poll", "id": "7002", "question": text("What draws AlkuGram's windows on Linux?"),
            "options": [option("GTK widgets", 0, 0), option("Loom documents", 0, 0), option("Electron", 0, 0)],
            "total_voter_count": 0, "recent_voter_ids": [], "is_anonymous": false,
            "type": ["@type": "pollTypeQuiz", "correct_option_ids": [Int]()], "open_period": 0, "close_date": 0, "is_closed": false,
        ]], ago: 70, from: 2006)

        // A text with a link preview.
        message(["@type": "messageText", "text": text("Loom docs for the Linux host: https://loom.example.org/linux"), "link_preview": [
            "@type": "linkPreview", "instant_view_version": 2, "url": "https://loom.example.org/linux", "display_url": "loom.example.org/linux",
            "site_name": "Loom", "title": "Running Loom documents on Linux",
            "description": text("The Linux host draws the same documents as macOS with Cairo and HarfBuzz, so screens match pixel for pixel."),
            "author": "", "show_large_media": false, "show_media_above_description": false, "skip_confirmation": false, "show_above_text": false,
            "type": ["@type": "linkPreviewTypeArticle", "photo": demoPhoto(41_901)],
        ]], ago: 60, outgoing: true)
        message(["@type": "messageText", "text": text("https://photos.example.org/sunset"), "link_preview": [
            "@type": "linkPreview", "url": "https://photos.example.org/sunset", "display_url": "photos.example.org/sunset",
            "site_name": "Photos", "title": "Sunset over the bay", "description": text(""),
            "author": "", "show_large_media": true, "show_media_above_description": false, "skip_confirmation": false, "show_above_text": false,
            "type": ["@type": "linkPreviewTypePhoto", "photo": demoPhoto(41_902)],
        ]], ago: 55, from: 2003)
        return result
    }
}
