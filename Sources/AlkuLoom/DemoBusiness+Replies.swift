import AlkuCore
import Foundation
import TDClient

/// A quick reply shortcut of the demo's account.
struct DemoReply {
    var id: Int64
    var name: String
    /// `quickReplyMessage`s.
    var messages: [[String: Any]]

    static func message(_ id: Int64, _ content: [String: Any], answers: Int64 = 0) -> [String: Any] {
        ["@type": "quickReplyMessage", "id": id, "can_be_edited": true, "reply_to_message_id": answers, "via_bot_user_id": 0, "media_album_id": "0", "content": content]
    }
    private static func text(_ id: Int64, _ text: String) -> [String: Any] {
        message(id, ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": [Any]()] as [String: Any]])
    }

    static let samples: [DemoReply] = [
        DemoReply(id: 1, name: "hello", messages: [text(101, "Hello! Thanks for writing to us. How can we help?")]),
        DemoReply(id: 3, name: "address", messages: [text(301, "We are at 12 Harbour Street, second floor."), text(302, "Ring the bell with the blue sign."), text(303, "Parking is behind the building.")]),
        DemoReply(id: 4, name: "prices", messages: [text(401, "A repair starts at $40. We look at it for free.")]),
        DemoReply(id: 5, name: "thanks", messages: [text(501, "Thank you! Come again 🙌")]),
    ]
}

extension DemoBusiness {
    private func push(_ update: TDObject) { server.push(update) }

    private func object(_ reply: DemoReply) -> [String: Any] {
        ["@type": "quickReplyShortcut", "id": reply.id, "name": reply.name, "first_message": reply.messages.first ?? [:], "message_count": reply.messages.count]
    }

    private func tell(_ reply: DemoReply) {
        push(TDObject("updateQuickReplyShortcut", ["shortcut": object(reply)]))
        push(TDObject("updateQuickReplyShortcutMessages", ["shortcut_id": reply.id, "messages": reply.messages]))
    }
    private func tellOrder() { push(TDObject("updateQuickReplyShortcuts", ["shortcut_ids": replies.map(\.id)])) }

    private static let ok = TDObject("ok")
    private static func error(_ text: String) -> TDObject { TDObject("error", ["code": 400, "message": text]) }

    /// Adds messages to the shortcut of a name, which the first one makes.
    private func add(_ name: String, _ contents: [TDObject], answers: Int64) -> [[String: Any]] {
        let isNew = !replies.contains { $0.name == name }
        if isNew { nextReply += 1; replies.append(DemoReply(id: nextReply, name: name, messages: [])) }
        guard let index = replies.firstIndex(where: { $0.name == name }) else { return [] }
        let made = contents.map { DemoReply.message(demo.newId(), DemoServer.content($0), answers: answers) }
        replies[index].messages += made
        tell(replies[index])
        if isNew { tellOrder() }
        return made
    }

    func installReplies() {
        server.on("loadQuickReplyShortcuts") { [weak self] _ in
            guard let self else { return Self.ok }
            for reply in self.replies { self.push(TDObject("updateQuickReplyShortcut", ["shortcut": self.object(reply)])) }
            self.tellOrder()
            return Self.ok
        }
        server.on("loadQuickReplyShortcutMessages") { [weak self] request in
            guard let self, let reply = self.replies.first(where: { $0.id == request.int("shortcut_id") }) else { return Self.error("Shortcut not found") }
            self.tell(reply)
            return Self.ok
        }
        server.on("addQuickReplyShortcutMessage") { [weak self] request in
            guard let self, let content = request.object("input_message_content"),
                  let made = self.add(request.string("shortcut_name") ?? "", [content], answers: request.int("reply_to_message_id") ?? 0).first else { return Self.error("No content") }
            return TDObject(made)
        }
        server.on("addQuickReplyShortcutMessageAlbum") { [weak self] request in
            let made = self?.add(request.string("shortcut_name") ?? "", request.objects("input_message_contents"), answers: request.int("reply_to_message_id") ?? 0) ?? []
            return TDObject("quickReplyMessages", ["messages": made])
        }
        server.on("editQuickReplyMessage") { [weak self] request in
            guard let self, let content = request.object("input_message_content"), let index = self.replies.firstIndex(where: { $0.id == request.int("shortcut_id") }),
                  let message = self.replies[index].messages.firstIndex(where: { TDObject($0).int("id") == request.int("message_id") }) else { return Self.error("Message not found") }
            self.replies[index].messages[message]["content"] = DemoServer.content(content)
            self.tell(self.replies[index])
            return Self.ok
        }
        server.on("deleteQuickReplyShortcutMessages") { [weak self] request in
            guard let self, let index = self.replies.firstIndex(where: { $0.id == request.int("shortcut_id") }) else { return Self.error("Shortcut not found") }
            let gone = Set(request.ints("message_ids"))
            self.replies[index].messages.removeAll { gone.contains(TDObject($0).int("id") ?? 0) }
            if self.replies[index].messages.isEmpty { self.remove(self.replies[index].id) } else { self.tell(self.replies[index]) }
            return Self.ok
        }
        server.on("deleteQuickReplyShortcut") { [weak self] in self?.remove($0.int("shortcut_id") ?? 0); return Self.ok }
        server.on("setQuickReplyShortcutName") { [weak self] request in
            guard let self, let index = self.replies.firstIndex(where: { $0.id == request.int("shortcut_id") }) else { return Self.error("Shortcut not found") }
            self.replies[index].name = request.string("name") ?? ""
            self.tell(self.replies[index])
            return Self.ok
        }
        server.on("reorderQuickReplyShortcuts") { [weak self] request in
            guard let self else { return Self.ok }
            let order = request.ints("shortcut_ids")
            let place = { (id: Int64) in order.firstIndex(of: id) ?? order.count }
            self.replies = self.replies.enumerated().sorted { (place($0.element.id), $0.offset) < (place($1.element.id), $1.offset) }.map(\.element)
            self.tellOrder()
            return Self.ok
        }
    }

    private func remove(_ id: Int64) {
        replies.removeAll { $0.id == id }
        push(TDObject("updateQuickReplyShortcutDeleted", ["shortcut_id": id]))
        tellOrder()
    }
}
