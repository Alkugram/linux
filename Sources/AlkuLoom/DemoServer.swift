import AlkuCore
import Foundation
import TDClient

/// Demo mode's TDLib: a FakeTDServer that prints every request ("alkugram: demo request: {…}") with what the schema
/// says is wrong with it, and answers sends as TDLib would, so a text or a file sent in demo mode shows in the chat
/// through the same code a real account uses. Features script more of it with `server.on(…)`.
public final class DemoServer {
    public let server = FakeTDServer()
    public var log: (String) -> Void = { print("alkugram: demo \($0)") }
    /// Told each message a send made, before it shows (DemoTopics keeps the topics' ones).
    public var onSent: ((TDObject) -> Void)?
    /// Its threads and topics.
    public internal(set) var topics: DemoTopics?
    /// Telegram Business (DemoBusiness).
    var business: DemoBusiness?
    /// A video in several qualities that comes in parts.
    public let videos = DemoVideos()
    private weak var account: Account?
    var attached: Account? { account }
    private var nextMessage: Int64 = 900_000 // above every invented message

    /// The pinned messages by chat (DemoPinned.swift).
    var demoPins: [Int64: [Int64]] = [3001: [10_013, 10_014, 10_016], 2001: [10_003], Demo.lookChat: [60_001, 60_002, 60_004]]
    /// Scheduled messages.
    private var waiting: [TDObject] = []

    public init() {
        server.onRequest = { [weak self] request in
            self?.log("request: \(request)") // secrets are hidden (Redaction.swift)
            for problem in TDSchema.shared?.problems(request) ?? [] { self?.log("request does not fit TDLib: \(problem)") }
        }
        server.on("sendMessage") { [weak self] request in self?.sent(request, request.object("input_message_content")) ?? TDObject("ok") }
        installScheduled()
        installMaps()
        installLiveLocations()
        server.on("getContacts") { [weak self] _ in
            // Invented numbers, so that a contact can be sent.
            let users = (self?.account?.store.users ?? [:]).filter { $0.key != self?.account?.store.myId && $0.value.type == "userTypeRegular" }
            for (id, user) in users {
                var fields = user.raw.fields
                fields["phone_number"] = "8880000\(id)"
                self?.server.push(TDObject("updateUser", ["user": fields]))
            }
            return TDObject("users", ["total_count": users.count, "user_ids": users.keys.sorted()])
        }
        server.on("getCountries") { _ in
            TDObject("countries", ["countries": [("DE", "Germany", "49"), ("FI", "Finland", "358"), ("KZ", "Kazakhstan", "7"), ("RU", "Russia", "7")].map {
                ["@type": "countryInfo", "country_code": $0.0, "name": $0.1, "english_name": $0.1, "is_hidden": false, "calling_codes": [$0.2]] as [String: Any]
            }])
        }
        server.on("recognizeSpeech") { [weak self] in self?.recognize($0); return TDObject("ok") }
        server.on("sendMessageAlbum") { [weak self] request in
            TDObject("messages", ["messages": request.objects("input_message_contents").compactMap { self?.sent(request, $0).fields }])
        }
    }

    /// An id for a message a script makes.
    func newMessageId() -> Int64 { nextMessage += 1; return nextMessage }
    private func installScheduled() {
        server.on("getChatScheduledMessages") { [weak self] request in
            TDObject("messages", ["messages": (self?.waiting ?? []).filter { $0.int("chat_id") == request.int("chat_id") }.map(\.fields)])
        }
        server.on("editMessageSchedulingState") { [weak self] request in
            guard let self, let index = self.waiting.firstIndex(where: { $0.int("id") == request.int("message_id") }) else { return TDObject("error", ["code": 400, "message": "MESSAGE_ID_INVALID"]) }
            var message = self.waiting[index]
            if let state = request.object("scheduling_state") {
                message["scheduling_state"] = state.fields
                self.waiting[index] = message
            } else {
                self.waiting.remove(at: index)
                self.server.push(TDObject("updateDeleteMessages", ["chat_id": message.int("chat_id") ?? 0, "message_ids": [message.int("id") ?? 0], "is_permanent": true, "from_cache": false]))
                self.nextMessage += 1
                message["scheduling_state"] = nil
                message["id"] = self.nextMessage
                message["date"] = Int(Date().timeIntervalSince1970)
                self.server.push(TDObject("updateNewMessage", ["message": message.fields]))
            }
            return TDObject("ok")
        }
        server.on("deleteMessages") { [weak self] request in
            let ids = request["message_ids"] as? [Any] ?? []
            let set = Set(ids.compactMap { ($0 as? NSNumber)?.int64Value })
            self?.waiting.removeAll { set.contains($0.int("id") ?? 0) }
            self?.server.push(TDObject("updateDeleteMessages", ["chat_id": request.int("chat_id") ?? 0, "message_ids": ids, "is_permanent": true, "from_cache": false]))
            return TDObject("ok")
        }
    }

    /// Recognized speech, as TDLib sends it: a part, then the whole; every third voice has none.
    private func recognize(_ request: TDObject) {
        guard let chat = request.int("chat_id"), let id = request.int("message_id"), let content = account?.history.messages(chat).first(where: { $0.id == id })?.content else { return }
        let field = content.object("voice_note") == nil ? "video_note" : "voice_note"
        func push(_ result: TDObject, _ delay: Double) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [server] in
                guard var note = content.object(field)?.fields else { return }
                note["speech_recognition_result"] = result.fields
                var fields = content.fields
                fields[field] = note
                server.push(TDObject("updateMessageContent", ["chat_id": chat, "message_id": id, "new_content": fields]))
            }
        }
        push(TDObject("speechRecognitionResultPending", ["partial_text": ""]), 0)
        push(TDObject("speechRecognitionResultPending", ["partial_text": "The build is green again,"]), 1)
        push(TDObject("speechRecognitionResultText", ["text": id % 3 == 0 ? "" : "The build is green again, so I am going to try the new recorder on the train tonight."]), 2)
    }

    /// The account whose client talks to this server.
    public func attach(_ account: Account) { self.account = account }

    /// An id newer than every message so far.
    func newId() -> Int64 { nextMessage += 1; return nextMessage }

    /// The message a send makes; shown in its chat, unless it is scheduled.
    func sent(_ request: TDObject, _ input: TDObject?) -> TDObject {
        nextMessage += 1
        let chatId = request.int("chat_id") ?? 0
        var fields: [String: Any] = [
            "@type": "message", "id": nextMessage, "chat_id": chatId, "date": Int(Date().timeIntervalSince1970), "is_outgoing": true,
            "sender_id": ["@type": "messageSenderUser", "user_id": account?.store.myId ?? 0] as [String: Any],
            "content": Self.content(input),
        ]
        if let info = request.object("options")?.object("suggested_post_info") {
            fields["suggested_post_info"] = info.fields.merging(["@type": "suggestedPostInfo", "state": ["@type": "suggestedPostStatePending"]]) { $1 }
        }
        if let topic = request.object("topic_id") { fields["topic_id"] = topic.fields }
        if let reply = request.object("reply_to"), let id = reply.int("message_id") {
            fields["reply_to"] = ["@type": "messageReplyToMessage", "chat_id": reply.int("chat_id") ?? chatId, "message_id": id] as [String: Any]
            if let quote = reply.object("quote") {
                let part: [String: Any] = ["@type": "textQuote", "text": quote.object("text")?.fields ?? [:], "position": quote.int("position") ?? 0, "is_manual": true]
                fields["reply_to"] = ["@type": "messageReplyToMessage", "chat_id": reply.int("chat_id") ?? chatId, "message_id": id, "quote": part] as [String: Any]
            }
        }
        let scheduled = request.object("options")?.object("scheduling_state")
        if let scheduled { fields["scheduling_state"] = scheduled.fields }
        let message = TDObject(fields)
        if scheduled == nil { onSent?(message) }
        server.push(TDObject("updateNewMessage", ["message": fields]))
        if scheduled != nil {
            waiting.append(message)
            server.push(TDObject("updateChatHasScheduledMessages", ["chat_id": chatId, "has_scheduled_messages": true]))
        }
        if input?.type == "inputMessageVoiceNote" || input?.type == "inputMessageVideoNote" {
            // As the server does once it has the file.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [server, nextMessage] in
                server.push(TDObject("updateMessageSendSucceeded", ["message": fields, "old_message_id": nextMessage]))
            }
        }
        return message
    }

    /// What a sent InputMessageContent becomes: a text as it is, a local file as a document with its name; anything
    /// else (a sticker by its file id, a poll) as a text naming it.
    /// A sent voice or round message, with a copy of its file: the recording itself is deleted once it is sent.
    private static func recorded(_ input: TDObject) -> [String: Any] {
        let voice = input.type == "inputMessageVoiceNote", note = input.object(voice ? "voice_note" : "video_note")
        func file(_ path: String?) -> [String: Any]? {
            guard let path else { return nil }
            let copy = NSTemporaryDirectory() + "alkugram-demo-" + (path as NSString).lastPathComponent
            try? FileManager.default.copyItem(atPath: path, toPath: copy)
            let size = ((try? FileManager.default.attributesOfItem(atPath: copy))?[.size] as? NSNumber)?.intValue ?? 0
            nextFile += 1
            return ["@type": "file", "id": nextFile, "size": size, "expected_size": size,
                    "local": ["@type": "localFile", "is_downloading_completed": true, "path": copy] as [String: Any]]
        }
        let path = note?.object(voice ? "voice_note" : "video_note")?.string("path")
        if voice {
            return ["@type": "messageVoiceNote", "is_listened": false, "caption": ["@type": "formattedText", "text": ""] as [String: Any],
                    "voice_note": ["@type": "voiceNote", "duration": note?.int("duration") ?? 0, "waveform": note?.string("waveform") ?? "",
                                   "mime_type": "audio/ogg", "voice": file(path) ?? [:]] as [String: Any]]
        }
        var video: [String: Any] = ["@type": "videoNote", "duration": note?.int("duration") ?? 0, "length": note?.int("length") ?? 384, "video": file(path) ?? [:]]
        if let small = file(note?.object("thumbnail")?.object("thumbnail")?.string("path")) {
            video["thumbnail"] = ["@type": "thumbnail", "width": 320, "height": 320, "format": ["@type": "thumbnailFormatJpeg"], "file": small] as [String: Any]
        }
        return ["@type": "messageVideoNote", "is_viewed": false, "video_note": video]
    }
    nonisolated(unsafe) private static var nextFile = 41_000

    static func content(_ input: TDObject?) -> [String: Any] {
        guard let input else { return ["@type": "messageUnsupported"] }
        if input.type == "inputMessageText", let text = input.object("text") { return ["@type": "messageText", "text": text.fields] }
        switch input.type {
        case "inputMessagePoll":
            let quiz = input.object("type")?.type == "inputPollTypeQuiz"
            let options = input.objects("options").enumerated().map { index, option -> [String: Any] in
                ["@type": "pollOption", "id": "\(index)", "text": option.object("text")?.fields ?? [:], "voter_count": 0, "vote_percentage": 0, "is_chosen": false, "is_being_chosen": false]
            }
            return ["@type": "messagePoll", "poll": [
                "@type": "poll", "id": "\(Int64.random(in: 1...Int64.max))", "question": input.object("question")?.fields ?? [:], "options": options, "total_voter_count": 0, "recent_voter_ids": [Any](),
                "is_anonymous": input.bool("is_anonymous"), "allows_multiple_answers": input.bool("allows_multiple_answers"), "is_closed": false,
                "type": quiz ? ["@type": "pollTypeQuiz", "correct_option_ids": [Any]()] : ["@type": "pollTypeRegular"] as [String: Any],
                "open_period": input.int("open_period") ?? 0, "close_date": input.int("close_date") ?? 0,
            ] as [String: Any], "can_add_option": input.object("type")?.bool("allow_adding_options") ?? false]
        case "inputMessageDice": return ["@type": "messageDice", "emoji": input.string("emoji") ?? "🎲", "value": 3, "success_animation_frame_number": 0]
        case "inputMessageLocation": return ["@type": "messageLocation", "location": input.object("location")?.fields ?? [:], "live_period": 0, "expires_in": 0]
        case "inputMessageLiveLocation":
            let live = input.object("location")
            return ["@type": "messageLiveLocation", "location": live?.fields ?? [:], "expires_in": live?.int("live_period") ?? 0]
        case "inputMessageVenue": return ["@type": "messageVenue", "venue": input.object("venue")?.fields ?? [:]]
        case "inputMessageContact": return ["@type": "messageContact", "contact": input.object("contact")?.fields ?? [:]]
        case "inputMessagePaidMedia":
            // The channel's own: open to it.
            let media = input.objects("paid_media").map { item -> [String: Any] in
                nextFile += 1
                let path = item.object("media")?.string("path") ?? "", size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue ?? 0
                let file: [String: Any] = ["@type": "file", "id": nextFile, "size": size, "expected_size": size, "local": ["@type": "localFile", "is_downloading_completed": true, "path": path] as [String: Any]]
                return ["@type": "paidMediaPhoto", "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": item.int("width") ?? 0, "height": item.int("height") ?? 0, "photo": file] as [String: Any]]] as [String: Any]]
            }
            return ["@type": "messagePaidMedia", "star_count": input.int("star_count") ?? 0, "media": media, "caption": input.object("caption")?.fields ?? ["@type": "formattedText", "text": ""], "show_caption_above_media": input.bool("show_caption_above_media")]
        case "inputMessageChecklist":
            var list = input.object("checklist")?.fields ?? [:]
            list["@type"] = "checklist"
            list["can_add_tasks"] = true
            list["can_mark_tasks_as_done"] = true
            return ["@type": "messageChecklist", "list": list]
        default: break
        }
        let caption = input.object("caption")?.fields ?? ["@type": "formattedText", "text": ""]
        for key in ["document", "photo", "video", "animation", "audio"] {
            guard let path = input.object(key)?.object(key)?.string("path") else { continue }
            let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue ?? 0
            return ["@type": "messageDocument", "caption": caption, "document": [
                "@type": "document", "file_name": (path as NSString).lastPathComponent, "mime_type": "application/octet-stream",
                "document": ["@type": "file", "id": 0, "size": size, "expected_size": size,
                             "local": ["@type": "localFile", "is_downloading_completed": true, "path": path] as [String: Any]] as [String: Any],
            ] as [String: Any]]
        }
        if input.type == "inputMessageVoiceNote" || input.type == "inputMessageVideoNote" { return recorded(input) }
        return ["@type": "messageText", "text": ["@type": "formattedText", "text": "[\(input.type)]"] as [String: Any]]
    }
}
