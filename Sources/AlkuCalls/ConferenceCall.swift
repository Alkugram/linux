import Foundation
import TDClient

/// Where a conference call (a group call of its own, not a chat's) comes from.
public enum ConferenceSource: Equatable {
    /// t.me/call/…
    case link(String)
    /// An invitation: a message of the type messageGroupCall, with the call's `unique_id`.
    case message(chatId: Int64, messageId: Int64, call: Int64)
    /// A new one.
    case new

    public var input: [String: Any]? {
        switch self {
        case let .link(link): return ["@type": "inputGroupCallLink", "link": link]
        case let .message(chat, message, _): return ["@type": "inputGroupCallMessage", "chat_id": chat, "message_id": message]
        case .new: return nil
        }
    }
}

/// Has TDLib, which agrees on the key with everyone in the call, encrypt and decrypt each frame. Called on the engine's
/// threads; a frame that TDLib refuses or answers too late is dropped, never sent as it is.
public final class ConferenceCipher {
    private let answer: (TDObject) -> TDObject?
    private let lock = NSLock()
    private var id: Int64 = 0

    public init(_ answer: @escaping (TDObject) -> TDObject?) { self.answer = answer }

    /// Known once the call is joined; nothing passes before.
    public var groupCallId: Int64 {
        get { lock.lock(); defer { lock.unlock() }; return id }
        set { lock.lock(); id = newValue; lock.unlock() }
    }

    public func crypt(_ frame: GroupCallFrame) -> Data? {
        let id = groupCallId
        guard id != 0 else { return nil }
        let channel = ["@type": "groupCallDataChannelMain"], data = frame.data.base64EncodedString()
        let request: TDObject
        if frame.encrypts {
            request = TDObject("encryptGroupCallData", ["group_call_id": id, "data_channel": channel, "data": data, "unencrypted_prefix_size": frame.prefix])
        } else {
            guard frame.userId != 0 else { return nil }
            request = TDObject("decryptGroupCallData", ["group_call_id": id, "participant_id": GroupParticipant.sender(frame.userId), "data_channel": NSNull(), "data": data])
        }
        guard let result = answer(request), result.type == "data" else { return nil }
        return result.string("data").flatMap { Data(base64Encoded: $0) }
    }
}
