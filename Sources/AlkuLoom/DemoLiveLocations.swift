import AlkuCore
import Foundation
import TDClient

/// Live locations in demo mode, as TDLib does them: the list of the active ones, moves and the end.
extension DemoServer {
    func installLiveLocations() {
        var active: [TDObject] = []
        let tell = { [server] in server.push(TDObject("updateActiveLiveLocationMessages", ["messages": active.map(\.fields)])) }
        let sent = onSent
        onSent = { message in
            sent?(message)
            guard message.object("content")?.type == "messageLiveLocation" else { return }
            active.append(message)
            DispatchQueue.main.async(execute: tell)
        }
        server.on("editMessageLiveLocation") { [server] request in
            guard let index = active.firstIndex(where: { $0.int("id") == request.int("message_id") }), var content = active[index].object("content")?.fields else {
                return TDObject("error", ["code": 400, "message": "MESSAGE_ID_INVALID"])
            }
            var message = active[index]
            if let location = request.object("location") { content["location"] = location.fields } else { content["expires_in"] = 0 }
            message["content"] = content
            let place: [String: Any] = ["chat_id": message.int("chat_id") ?? 0, "message_id": message.int("id") ?? 0]
            server.push(TDObject("updateMessageContent", place.merging(["new_content": content]) { $1 }))
            server.push(TDObject("updateMessageEdited", place.merging(["edit_date": Int(Date().timeIntervalSince1970)]) { $1 }))
            if request.object("location") == nil { active.remove(at: index); tell() } else { active[index] = message }
            return message
        }
    }
}
