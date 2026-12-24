import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    static let long = (1...6).map { "Part \($0). The team met on Monday to look at the new build, went through the open questions one by one and wrote down what each of them needs before it can be closed." }.joined(separator: "\n\n")

    /// Two seconds of thought, then a short text.
    public func installSummaries() {
        let before = server.onRequest, text = TDObject("formattedText", ["text": "The team reviewed the build and listed what is left.", "entities": [[String: Any]]()])
        server.hold("summarizeMessage")
        server.onRequest = { [weak self] request in
            before?(request)
            guard request.type == "summarizeMessage" else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self?.server.release("summarizeMessage", text)
                self?.server.hold("summarizeMessage")
            }
        }
    }

    public func pushLong(to chat: Int64, after last: Int64) {
        let text: [String: Any] = ["@type": "formattedText", "text": Self.long, "entities": [[String: Any]]()]
        server.push(TDObject("updateNewMessage", ["message": [
            "@type": "message", "id": last + 1, "chat_id": chat, "date": Int(Date().timeIntervalSince1970), "is_outgoing": false, "summary_language_code": "en",
            "sender_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any], "content": ["@type": "messageText", "text": text] as [String: Any]] as [String: Any]]))
    }
}
