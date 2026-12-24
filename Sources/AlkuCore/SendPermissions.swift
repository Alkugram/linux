import Foundation
import TDClient

/// What the user may send to a chat (the Mac's GroupPermissions): the group's permissions for everyone and the user's
/// own restrictions; administrators, and members who boosted enough, are free of the former.
public struct SendPermissions {
    /// A kind of content with TDLib's `chatPermissions` field and the Mac's texts for it.
    public enum Kind: String, CaseIterable {
        case text = "can_send_basic_messages", photo = "can_send_photos", video = "can_send_videos", music = "can_send_audios"
        case file = "can_send_documents", voice = "can_send_voice_notes", round = "can_send_video_notes", poll = "can_send_polls"
        case other = "can_send_other_messages"

        /// The kind an InputMessageContent needs.
        public init(content type: String) {
            switch type {
            case "inputMessagePhoto": self = .photo
            case "inputMessageVideo", "inputMessagePaidMedia": self = .video
            case "inputMessageAudio": self = .music
            case "inputMessageDocument": self = .file
            case "inputMessageVoiceNote": self = .voice
            case "inputMessageVideoNote": self = .round
            case "inputMessagePoll", "inputMessageChecklist": self = .poll
            case "inputMessageSticker", "inputMessageAnimation", "inputMessageDice", "inputMessageGame": self = .other
            default: self = .text
            }
        }

        /// `Channel.Persmission.Denied.<name>.…` (the Mac's spelling).
        var name: String {
            switch self {
            case .text: return "SendMessages"
            case .photo: return "SendPhoto"
            case .video: return "SendVideo"
            case .music: return "SendMusic"
            case .file: return "SendFile"
            case .voice: return "SendVoice"
            case .round: return "SendInstantVideo"
            case .poll: return "SendPoll"
            case .other: return "SendStickers"
            }
        }
    }

    /// Why something may not be sent: the user is restricted (until a date, or for good), or everyone is.
    public enum Denial: Equatable {
        case until(Date), forever, everyone
        public func key(_ kind: Kind) -> String {
            switch self {
            case .until: return "Channel.Persmission.Denied.\(kind.name).Until"
            case .forever: return "Channel.Persmission.Denied.\(kind.name).Forever"
            case .everyone: return "Channel.Persmission.Denied.\(kind.name).DefaultRestrictedText"
            }
        }
    }

    private let chat: TDObject?
    private let own: TDObject?
    private let until: Int64
    private let isFree: Bool

    /// `status`: the user's member status; `full`: supergroupFullInfo, for boosts.
    public init(chat: TDObject?, status: TDObject?, full: TDObject? = nil) {
        self.chat = chat
        isFree = status?.type == "chatMemberStatusCreator" || status?.type == "chatMemberStatusAdministrator"
            || { ($0 ?? 0) > 0 && (full?.int("my_boost_count") ?? 0) >= ($0 ?? 0) }(full?.int("unrestrict_boost_count"))
        own = status?.type == "chatMemberStatusRestricted" ? status?.object("permissions") : nil
        until = status?.int("restricted_until_date") ?? 0
    }

    public func denial(_ kind: Kind) -> Denial? {
        if let own, !own.bool(kind.rawValue) { return until > 0 ? .until(Date(timeIntervalSince1970: TimeInterval(until))) : .forever }
        if !isFree, let chat, !chat.bool(kind.rawValue) { return .everyone }
        return nil
    }

    public var canSendSomething: Bool { Kind.allCases.contains { denial($0) == nil } }
}
