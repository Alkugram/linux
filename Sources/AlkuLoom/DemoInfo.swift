import AlkuCore
import Foundation
import TDClient

extension Demo {
    /// Invented full info for the demo chats' profiles: (full info, the user or supergroup with its usernames).
    public static func info(_ chatId: Int64) -> (TDObject?, TDObject?) {
        switch chatId {
        case 2001:
            return (TDObject("userFullInfo", ["bio": ["@type": "formattedText", "text": "Designer. Trying every Linux build the day it comes out."],
                                              "birthdate": ["@type": "birthdate", "day": 14, "month": 3, "year": 1994],
                                              "can_be_called": true, "supports_video_calls": true, "group_in_common_count": 2, "gift_count": 7,
                                              "personal_chat_id": 4001, "first_profile_audio": profileSongs(chatId)[0], "business_info": business]),
                    TDObject("user", ["usernames": ["@type": "usernames", "active_usernames": ["marina_demo"]]]))
        case 2005:
            return (TDObject("userFullInfo", ["bio": ["@type": "formattedText", "text": "Contracts, invoices and the occasional release party."],
                                              "can_be_called": true, "supports_video_calls": false]),
                    TDObject("user", ["usernames": ["@type": "usernames", "active_usernames": ["igor_belov"]]]))
        case 2050:
            return (TDObject("userFullInfo", ["business_info": repairs]), TDObject("user", ["usernames": ["@type": "usernames", "active_usernames": ["loom_repairs_demo"]]]))
        case 3001:
            return (TDObject("supergroupFullInfo", ["description": "Porting AlkuGram to Linux: TDLib, GTK4 and the Mac's Loom documents.\nNightly builds at https://example.org/nightly, questions to @marina_demo.\n\nPlease search before you ask: most build errors have been here already.\nLogs go into a file, not into the chat.\nBe kind.", "member_count": 246, "can_get_members": true,
                                                    "sticker_set_id": "9004", "custom_emoji_sticker_set_id": "9015"]),
                    TDObject("supergroup", ["id": 1, "member_count": 246, "status": ["@type": "chatMemberStatusCreator"],
                                            "usernames": ["@type": "usernames", "active_usernames": ["linux_porting_demo"]]]))
        case 4001:
            return (TDObject("supergroupFullInfo", ["description": "News about AlkuGram for every platform. Builds, changelogs and previews."]),
                    TDObject("supergroup", ["id": 2, "member_count": 1240, "is_channel": true, "status": ["@type": "chatMemberStatusMember"],
                                            "usernames": ["@type": "usernames", "active_usernames": ["alkugram_news_demo"]]]))
        default:
            return (nil, nil)
        }
    }

    /// Open on weekdays, in another time zone, with an address.
    static var business: [String: Any] {
        func hours(_ shift: Int) -> [String: Any] {
            ["@type": "businessOpeningHours", "time_zone_id": "Europe/London",
             "opening_hours": (0..<5).map { ["@type": "businessOpeningHoursInterval", "start_minute": $0 * 1440 + 540 + shift, "end_minute": $0 * 1440 + 1080 + shift] }]
        }
        return ["@type": "businessInfo", "opening_hours": hours(0), "local_opening_hours": hours(180),
                "location": ["@type": "businessLocation", "address": "Demo Studio, 1 Example Street, Sampletown", "location": ["@type": "location", "latitude": 51.5, "longitude": -0.12]]]
    }

    /// The demo group's members: the user (its owner), then everyone who wrote there, one admin among them.
    public static func members(_ chatId: Int64, history: [HistoryMessage], me: Int64) -> [(id: Int64, role: String, rank: String)] {
        var ids: [Int64] = [me]
        for message in history.reversed() where message.senderUserId != nil {
            let id = message.senderUserId!
            if !ids.contains(id) { ids.append(id) }
        }
        if chatId == 3001 { for id in [2001, 2003, 2005] as [Int64] where !ids.contains(id) { ids.append(id) } }
        return ids.map { id in (id, id == me ? "owner" : id == 2002 ? "admin" : "member", id == 2002 ? "TDLib" : "") }
    }
}
