import AlkuCore
import Foundation
import TDClient

/// Demo mode's chat header data: "Linux Porting" (3001) is a big group with people online, a video chat with
/// one participant, so the header's video chat bar can be drawn without a server.
public enum DemoHeader {
    public static func install(store: Store, pane: ChatPaneLibrary) {
        let porting: Int64 = 3001
        store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 1, "member_count": 4567, "is_channel": false]]))
        store.apply(TDObject("updateChatOnlineMemberCount", ["chat_id": porting, "online_member_count": 1461]))
        store.apply(TDObject("updateChatVideoChat", ["chat_id": porting, "video_chat": ["@type": "videoChat", "group_call_id": 7, "has_participants": true]]))
        pane.panels.demo = { chatId in
            guard chatId == porting else { return (nil, 0, nil) }
            let call = TDObject("groupCall", [
                "id": 7, "title": "", "participant_count": 1, "is_rtmp_stream": false, "is_active": true,
                "recent_speakers": [["@type": "groupCallRecentSpeaker", "participant_id": ["@type": "messageSenderUser", "user_id": 2002], "is_speaking": false]],
            ])
            return (nil, 0, call)
        }
    }
}
