import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    /// Demo mode's pinned messages: three in "Linux Porting", one with "Marina"; unpinning works.
    public func installPinned() {
        server.on("unpinChatMessage") { [weak self] request in
            self?.unpin(request.int("chat_id") ?? 0, request.int("message_id"))
            return TDObject("ok")
        }
        server.on("unpinAllChatMessages") { [weak self] request in
            self?.unpin(request.int("chat_id") ?? 0, nil)
            return TDObject("ok")
        }
    }

    func pinned(_ request: TDObject) -> TDObject {
        let chat = request.int("chat_id") ?? 0
        let ids = (demoPins[chat] ?? []).sorted(by: >)
        let found = (attached?.history.messages(chat) ?? []).isEmpty ? [] : Demo.messages().filter { $0.int("chat_id") == chat && ids.contains($0.int("id") ?? 0) }
        let messages = found.sorted { ($0.int("id") ?? 0) > ($1.int("id") ?? 0) }.map { message -> [String: Any] in
            var fields = message.fields
            fields["is_pinned"] = true
            return fields
        }
        return TDObject("foundChatMessages", ["total_count": messages.count, "messages": messages, "next_from_message_id": 0])
    }

    private func unpin(_ chat: Int64, _ message: Int64?) {
        let ids = message.map { [$0] } ?? demoPins[chat] ?? []
        demoPins[chat]?.removeAll { ids.contains($0) }
        for id in ids { server.push(TDObject("updateMessageIsPinned", ["chat_id": chat, "message_id": id, "is_pinned": false])) }
    }
}
