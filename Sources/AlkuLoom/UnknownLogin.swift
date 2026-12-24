import AlkuCore
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// "Someone just got access to your messages!": the first login TDLib reports as unconfirmed (`updateUnconfirmedSession`), as
/// the card above the chats (chatlist.list.loom's "session" row). "Yes, it's me" confirms it; "No, it's not me!" ends that
/// session (or disconnects that business bot) and shows the Mac's warning about login codes. The card is the question, so
/// neither asks again, as on the Mac.
public final class UnknownLogin {
    private let account: Account
    private let strings: Strings
    private let modals: ModalHost
    /// The chat list's width.
    public var width: () -> Double = { 320 }
    public var onChange: (() -> Void)?
    private(set) var session: TDObject?
    /// Answered here; TDLib's next update brings the next login, or none.
    private var answered: Set<String> = []
    private let texts = HostTexts()

    public init(account: Account, strings: Strings, modals: ModalHost) {
        self.account = account
        self.strings = strings
        self.modals = modals
    }

    public func apply(_ update: TDObject) {
        guard update.type == "updateUnconfirmedSession" else { return }
        session = update.object("session")
        onChange?()
    }

    /// The card's row id: the session's, or the bot's. It is text: a session's id does not fit a Loom number.
    private static func id(_ session: TDObject?) -> String? {
        guard let type = session?.object("type") else { return nil }
        switch type.type {
        case "sessionTypeDevice": return type.int("session_id").map { "session\($0)" }
        case "sessionTypeConnectedBot": return type.int("bot_user_id").map { "bot\($0)" }
        default: return nil
        }
    }

    public func rows() -> [Value] {
        guard let session, let id = Self.id(session), !answered.contains(id) else { return [] }
        let device = session.string("device_model") ?? "", location = session.string("location") ?? ""
        // The Mac measures both texts 40 narrower than the list; its card adds 64 for the buttons and the margins.
        func height(_ part: String, _ text: String, _ size: CGFloat, _ weight: LoomShapedFont.Weight) -> Double {
            let piece = TextPiece(text, .systemFont(ofSize: size, weight: weight), .black)
            return Double(texts.shape("login." + part, [piece], maxWidth: max(1, CGFloat(width()) - 40), centered: true).size.height)
        }
        let info = strings("NewSessionReview.Item.Text").replacingOccurrences(of: "%1$@", with: device).replacingOccurrences(of: "%2$@", with: location)
        let total = height("title", strings("NewSessionReview.Item.Title"), 14, .medium) + height("info", info, 13, .regular) + 64
        return [.record(["id": .string(id), "kind": .string("session"), "next": .string(""), "device": .string(device), "location": .string(location),
                         "height": .double(total), "acceptColor": .string("accent"), "revokeColor": .string("red"), "fill": .string("card"),
                         "stroke": .string("separator"), "label": .string(strings("NewSessionReview.Item.Title"))])]
    }

    public func answer(_ id: String, mine: Bool) {
        guard let session, let type = session.object("type"), Self.id(session) == id, !answered.contains(id) else { return }
        let request: TDObject
        if type.type == "sessionTypeConnectedBot" {
            request = TDObject(mine ? "confirmBusinessConnectedBot" : "deleteBusinessConnectedBot", ["bot_user_id": type.int("bot_user_id") ?? 0])
        } else {
            request = TDObject(mine ? "confirmSession" : "terminateSession", ["session_id": String(type.int("session_id") ?? 0)])
        }
        answered.insert(id)
        onChange?()
        account.client.send(request) { [weak self] result in
            guard let self else { return }
            if result.type == "error" {
                // Not done: the card comes back, and nothing claims that the login was stopped.
                FileHandle.standardError.write(Data("alkugram: \(request.type): \(result.string("message") ?? "")\n".utf8))
                self.answered.remove(id)
                self.onChange?()
                self.modals.toast(self.strings("UnknownError"))
            } else if mine {
                let text = self.strings("NewSessionReview.Accept.Text").replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]()", with: "")
                self.modals.toast(text, title: self.strings("NewSessionReview.Accept.Title"), seconds: 5)
            } else {
                self.modals.open("passkeys.suspiciousrevoke", state: ["location": .string(session.string("location") ?? ""), "device": .string(session.string("device_model") ?? "")]) { _ in }
            }
        }
    }

    /// An invented login, for demo mode and tests.
    public static func demoUpdate() -> TDObject {
        TDObject("updateUnconfirmedSession", ["unconfirmed_session_count": 1, "session": [
            "@type": "unconfirmedSession", "type": ["@type": "sessionTypeDevice", "session_id": "7205759403792793601"], "date": 1_766_390_000,
            "device_model": "Telegram Desktop, ThinkPad X1", "location": "Lisbon, Portugal"]])
    }
}
