import Foundation
import TDClient

extension Demo {
    /// Demo messages of every other kind, in the Family group (3002); ids from 50_000: albums, spoilers, calls, stories,
    /// payments, giveaways, service messages…
    static let contentChat: Int64 = 3002

    static func contentMessages(now t: Int) -> [TDObject] {
        var result: [TDObject] = []
        var next: Int64 = 50_000
        var ago = 20_000
        func message(_ content: [String: Any], from sender: Int64? = nil, _ more: [String: Any] = [:]) {
            next += 1
            ago -= 100
            var fields: [String: Any] = [
                "@type": "message", "id": next, "chat_id": contentChat, "date": t - ago, "is_outgoing": sender == nil,
                "sender_id": ["@type": "messageSenderUser", "user_id": sender ?? 1000] as [String: Any], "content": content, "edit_date": 0,
            ]
            for (key, value) in more { fields[key] = value }
            result.append(TDObject(fields))
        }
        func text(_ value: String, _ entities: [[String: Any]] = []) -> [String: Any] { ["@type": "formattedText", "text": value, "entities": entities] }
        func file(_ id: Int64, _ path: String, size: Int = 300_000) -> [String: Any] {
            ["@type": "file", "id": id, "size": size, "expected_size": size,
             "local": ["@type": "localFile", "is_downloading_completed": !path.isEmpty, "path": path] as [String: Any],
             "remote": ["@type": "remoteFile"] as [String: Any]]
        }
        func photoObject(_ width: Int, _ height: Int) -> [String: Any] {
            ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": width, "height": height, "photo": file(next + 1_000, "demo")] as [String: Any]]]
        }
        func photo(_ width: Int, _ height: Int, caption: String = "", _ more: [String: Any] = [:]) -> [String: Any] {
            ["@type": "messagePhoto", "caption": text(caption), "photo": photoObject(width, height)].merging(more) { $1 }
        }
        func videoObject(_ duration: Int) -> [String: Any] {
            ["@type": "video", "duration": duration, "width": 1280, "height": 720, "file_name": "clip.mp4", "mime_type": "video/mp4",
             "thumbnail": ["@type": "thumbnail", "format": ["@type": "thumbnailFormatJpeg"] as [String: Any], "width": 320, "height": 180,
                           "file": file(next + 2_000, "demo:video")] as [String: Any],
             "video": file(next + 3_000, "", size: 8_400_000)]
        }
        func video(_ duration: Int, caption: String = "", _ more: [String: Any] = [:]) -> [String: Any] {
            ["@type": "messageVideo", "caption": text(caption), "video": videoObject(duration)].merging(more) { $1 }
        }
        func document(_ name: String, size: Int, caption: String = "") -> [String: Any] {
            ["@type": "messageDocument", "caption": text(caption),
             "document": ["@type": "document", "file_name": name, "mime_type": "application/pdf", "document": file(next + 4_000, "", size: size)] as [String: Any]]
        }
        let hearts: [String: Any] = ["@type": "messageInteractionInfo", "reactions": ["@type": "messageReactions", "reactions": [
            ["@type": "messageReaction", "type": ["@type": "reactionTypeEmoji", "emoji": "❤"] as [String: Any], "total_count": 4, "is_chosen": false] as [String: Any],
            ["@type": "messageReaction", "type": ["@type": "reactionTypeEmoji", "emoji": "👍"] as [String: Any], "total_count": 2, "is_chosen": true] as [String: Any],
        ]] as [String: Any]]

        // 50_001…: albums.
        message(photo(1280, 960), from: 2001, ["media_album_id": 71, "interaction_info": hearts])
        message(photo(960, 1280), from: 2001, ["media_album_id": 71])
        message(video(64), from: 2001, ["media_album_id": 71])
        message(photo(1280, 720, caption: "Three pictures and a caption"), from: nil, ["media_album_id": 72])
        message(photo(1280, 800), from: nil, ["media_album_id": 72])
        message(photo(1000, 1000), from: nil, ["media_album_id": 72])
        for index in 0..<7 { message(photo(index % 3 == 0 ? 800 : 1280, index % 2 == 0 ? 1100 : 853), from: 2006, ["media_album_id": 73]) }
        message(document("report-november.pdf", size: 1_204_000), from: 2006, ["media_album_id": 74])
        message(document("report-december.pdf", size: 2_410_000, caption: "Both reports"), from: 2006, ["media_album_id": 74])

        // 50_016…: polls (DemoServer answers votes).
        func poll(_ question: String, _ options: [(text: String, votes: Int, percent: Int, chosen: Bool)], anonymous: Bool = false, multiple: Bool = false,
                  quiz: [Int]? = nil, explanation: String = "", closed: Bool = false, order: [Int] = [], _ more: [String: Any] = [:]) -> [String: Any] {
            let voted = closed || options.contains { $0.chosen }
            func senders(_ count: Int) -> [[String: Any]] {
                anonymous || !voted ? [] : [Int64(2001), 2006, 2003].prefix(count).map { ["@type": "messageSenderUser", "user_id": $0] }
            }
            let total = options.reduce(0) { $0 + $1.votes }
            let kind: [String: Any] = quiz.map { ["@type": "pollTypeQuiz", "correct_option_ids": voted ? $0 : [], "explanation": text(voted ? explanation : "")] } ?? ["@type": "pollTypeRegular"]
            let list: [[String: Any]] = options.enumerated().map { index, option in
                ["@type": "pollOption", "id": "\(index)", "text": text(option.text), "voter_count": voted ? option.votes : 0, "vote_percentage": voted ? option.percent : 0,
                 "recent_voter_ids": senders(option.votes), "is_chosen": option.chosen, "is_being_chosen": false, "addition_date": 0]
            }
            let fields: [String: Any] = [
                "@type": "poll", "id": "\(7100 + next)", "question": text(question), "options": list, "total_voter_count": total, "recent_voter_ids": senders(total),
                "can_get_voters": !anonymous && voted, "can_see_results": voted, "is_anonymous": anonymous, "allows_multiple_answers": multiple,
                "allows_revoting": quiz == nil, "members_only": false, "country_codes": [String](), "option_order": order, "type": kind,
                "open_period": 0, "close_date": 0, "is_closed": closed,
            ]
            return ["@type": "messagePoll", "poll": fields.merging(more) { $1 }, "description": text(""), "can_add_option": multiple && !anonymous && !closed]
        }
        message(poll("Which days suit you?", [("Friday", 2, 40, false), ("Saturday", 3, 60, false), ("Sunday, but only after lunch and if it does not rain", 0, 0, false)], multiple: true), from: 2001)
        message(poll("How many moons does Mars have?", [("One", 1, 20, false), ("Two", 4, 80, false), ("None", 0, 0, false)], anonymous: true, quiz: [1],
                     explanation: "Phobos and Deimos, found in 1877."), from: 2006)
        message(poll("Where do we meet?", [("At the station", 4, 57, true), ("At the café", 2, 29, false), ("Later online", 1, 14, false)], order: [2, 0, 1]))
        message(poll("Best season", [("Spring", 3, 60, false), ("Autumn", 2, 40, false)], closed: true), from: 2003)
        message(poll("Only for old members", [("Yes", 0, 0, false), ("No", 0, 0, false)],
                     ["vote_restriction_reason": ["@type": "pollVoteRestrictionReasonMembershipRequired", "chat_id": 0] as [String: Any]]), from: 2003)

        // 50_021…: cards.
        message(["@type": "messageCall", "is_video": false, "duration": 754, "discard_reason": ["@type": "callDiscardReasonHungUp"] as [String: Any]], from: 2001)
        message(["@type": "messageCall", "is_video": true, "duration": 0, "discard_reason": ["@type": "callDiscardReasonMissed"] as [String: Any]], from: 2001)
        message(["@type": "messageCall", "is_video": false, "duration": 0, "discard_reason": ["@type": "callDiscardReasonDeclined"] as [String: Any]])
        message(["@type": "messageInvoice", "currency": "USD", "total_amount": 1299, "is_test": true, "receipt_message_id": 0,
                 "product_info": ["@type": "productInfo", "title": "Winter jacket", "description": text("Warm, light and dry. Sizes from S to XXL."), "photo": photoObject(1280, 720)] as [String: Any]], from: 2006)
        func giveaway(_ prize: [String: Any], _ more: [String: Any]) -> [String: Any] {
            ["@type": "messageGiveaway", "winner_count": 10, "prize": prize,
             "parameters": (["@type": "giveawayParameters", "boosted_chat_id": 3003, "additional_chat_ids": [3004], "winners_selection_date": t + 500_000, "only_new_members": false,
                             "has_public_winners": true, "country_codes": ["DE", "FR"], "prize_description": ""] as [String: Any]).merging(more) { $1 }]
        }
        message(giveaway(["@type": "giveawayPrizePremium", "month_count": 6], [:]), from: 2006)
        message(["@type": "messageGiveawayWinners", "boosted_chat_id": 3002, "giveaway_message_id": next, "winner_count": 3, "winner_user_ids": [2001, 2003, 2006],
                 "prize": ["@type": "giveawayPrizeStars", "star_count": 5000] as [String: Any]], from: 2006)
        // 50_027…: paid media, stories, a game, something new.
        message(["@type": "messagePaidMedia", "star_count": 50, "caption": text("Behind the scenes"),
                 "media": [["@type": "paidMediaPreview", "width": 1280, "height": 900, "duration": 0], ["@type": "paidMediaPreview", "width": 1280, "height": 900, "duration": 42]]], from: 2006)
        message(["@type": "messagePaidMedia", "star_count": 50, "caption": text(""),
                 "media": [["@type": "paidMediaPhoto", "photo": photoObject(1280, 853)] as [String: Any], ["@type": "paidMediaPhoto", "photo": photoObject(1000, 1000)] as [String: Any]]])
        message(["@type": "messageStory", "story_poster_chat_id": 2001, "story_id": 11, "via_mention": false], from: 2003)
        message(["@type": "messageStory", "story_poster_chat_id": 2001, "story_id": 11, "via_mention": true], from: 2003)
        message(["@type": "messageStory", "story_poster_chat_id": 2003, "story_id": 9, "via_mention": false], from: 2003)
        message(["@type": "messageGame", "game": ["@type": "game", "title": "Lumberjack", "description": "Chop wood and avoid the branches.", "photo": photoObject(640, 360)] as [String: Any]], from: 2001)
        message(["@type": "messageHologram", "beam": 3], from: 2001)

        // 50_034…: contacts and places.
        message(["@type": "messageContact", "contact": ["@type": "contact", "phone_number": "79001234567", "first_name": "Mira", "last_name": "Holt", "user_id": 0,
                 "vcard": "BEGIN:VCARD\nVERSION:3.0\nN:Holt;Mira;;;\nORG:North Bakery;\nTITLE:Baker\nTEL;TYPE=CELL:+7 900 123-45-67\nTEL;TYPE=WORK:+7 900 765-43-21\nEMAIL:mira@example.com\nBDAY:1990-05-14\nEND:VCARD"] as [String: Any]], from: 2001)
        message(["@type": "messageContact", "contact": ["@type": "contact", "phone_number": "79001112233", "first_name": "Leo", "last_name": "", "user_id": 2006, "vcard": ""] as [String: Any]])
        let place: [String: Any] = ["@type": "location", "latitude": 48.8584, "longitude": 2.2945]
        message(["@type": "messageVenue", "venue": ["@type": "venue", "location": place, "title": "Tower Café", "address": "5 Avenue Anatole"] as [String: Any]], from: 2006)
        message(["@type": "messageLocation", "location": place], from: 2006)
        message(["@type": "messageLiveLocation", "location": ["@type": "liveLocation", "location": place, "live_period": 3600, "heading": 0] as [String: Any], "expires_in": 1800], from: 2006)

        // 50_039…: covered pictures.
        message(photo(1280, 853, caption: "Do not look", ["has_spoiler": true]), from: 2001)
        message(photo(900, 900, ["has_spoiler": true]), from: 2006, ["media_album_id": 75])
        message(video(31, caption: "One of them is hidden"), from: 2006, ["media_album_id": 75])
        message(photo(1000, 1200, ["is_secret": true]), from: 2001, ["self_destruct_type": ["@type": "messageSelfDestructTypeImmediately"] as [String: Any]])
        message(photo(1200, 900, ["is_secret": true]), from: nil, ["self_destruct_type": ["@type": "messageSelfDestructTypeTimer", "self_destruct_time": 30] as [String: Any]])
        message(photo(1280, 720, caption: "The words come first, then the picture they are about.", ["show_caption_above_media": true]), from: 2003)

        // 50_045…: service messages.
        func by(_ user: Int64) -> [String: Any] { ["@type": "messageSenderUser", "user_id": user] }
        message(["@type": "messageChatAddMembers", "member_user_ids": [2003, 2006]], from: 2001)
        message(["@type": "messagePinMessage", "message_id": 50_037], from: 2001)
        message(["@type": "messageChatSetMessageAutoDeleteTime", "message_auto_delete_time": 86400 * 7, "from_user_id": 0])
        message(["@type": "messageVideoChatStarted", "group_call_id": 5], from: 2006)
        message(["@type": "messageVideoChatEnded", "duration": 3720], from: 2006)
        message(["@type": "messageGameScore", "game_message_id": 50_032, "score": 128], from: 2001)
        message(["@type": "messageChatBoost", "boost_count": 4], from: 2003)
        message(["@type": "messageGiveawayCompleted", "winner_count": 3, "is_star_giveaway": true, "unclaimed_prize_count": 1], from: 2006)
        message(["@type": "messageExpiredPhoto"], from: 2001)
        message(["@type": "messageProximityAlertTriggered", "traveler_id": by(2001), "watcher_id": by(1000), "distance": 1500], from: 2001)

        // 50_055…: checklists: everyone may mark, only its author may, the user's own.
        func task(_ id: Int, _ title: String, by user: Int64? = nil) -> [String: Any] {
            var task: [String: Any] = ["@type": "checklistTask", "id": id, "text": text(title), "completion_date": user == nil ? 0 : 1_700_000_000]
            if let user { task["completed_by"] = by(user) }
            return task
        }
        func list(_ title: String, _ tasks: [[String: Any]], group: Bool, own: Bool = false) -> [String: Any] {
            ["@type": "messageChecklist", "list": ["@type": "checklist", "title": text(title), "tasks": tasks, "others_can_add_tasks": group, "can_add_tasks": group || own,
                                                   "others_can_mark_tasks_as_done": group, "can_mark_tasks_as_done": group || own] as [String: Any]]
        }
        message(list("Before the trip", [task(1, "Book the tickets", by: 2003), task(2, "Find someone to water the plants while everyone is away"), task(3, "Pack")], group: true), from: 2001)
        message(list("My week", [task(1, "Call the plumber", by: 2003), task(2, "Send the report")], group: false), from: 2003)
        message(list("Shopping", [task(1, "Milk", by: 1000), task(2, "Bread")], group: false, own: true))
        // 50_058…: by way of an inline bot; pictures of the user's own.
        message(["@type": "messageText", "text": text("The weather for the whole week")], from: 2003, ["via_bot_user_id": 2004])
        message(photo(1280, 853), from: 2006, ["via_bot_user_id": 2004])
        message(photo(1280, 720))
        message(["@type": "messageLocation", "location": place], from: nil, ["via_bot_user_id": 2004])
        // 50_062…: an effect, dice.
        message(["@type": "messageText", "text": text("We did it!")], from: 2003, ["effect_id": "5104841245755180586"])
        func dice(_ emoji: String, _ value: Int) -> [String: Any] {
            ["@type": "messageDice", "emoji": emoji, "value": value, "success_animation_frame_number": 0]
        }
        message(dice("🎲", 4), from: 2003)
        message(dice("🎯", 6))
        return result
    }
}
