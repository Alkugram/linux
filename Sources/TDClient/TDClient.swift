import CTDLib
import Foundation

/// A TDLib object as JSON: a dictionary with an `@type`. Only the fields the client reads get accessors elsewhere;
/// the rest stays as decoded JSON.
public struct TDObject: @unchecked Sendable, CustomStringConvertible, CustomReflectable {
    public var fields: [String: Any]

    public init(_ fields: [String: Any]) { self.fields = fields }

    public init(_ type: String, _ fields: [String: Any] = [:]) {
        var all = fields
        all["@type"] = type
        self.fields = all
    }

    public var type: String { fields["@type"] as? String ?? "" }

    public subscript(key: String) -> Any? {
        get { fields[key] }
        set { fields[key] = newValue }
    }

    public func object(_ key: String) -> TDObject? { (fields[key] as? [String: Any]).map(TDObject.init) }
    public func objects(_ key: String) -> [TDObject] { (fields[key] as? [[String: Any]] ?? []).map(TDObject.init) }
    public func string(_ key: String) -> String? { fields[key] as? String }
    /// A list of numbers; TDLib writes int64 ones as strings.
    public func ints(_ key: String) -> [Int64] { (fields[key] as? [Any] ?? []).compactMap { TDObject(["v": $0]).int("v") } }
    /// A `double` field; TDLib writes whole ones without a point.
    public func double(_ key: String) -> Double? {
        if let value = fields[key] as? Double { return value }
        return (fields[key] as? NSNumber)?.doubleValue ?? (fields[key] as? Int).map(Double.init)
    }
    public func bool(_ key: String) -> Bool { fields[key] as? Bool ?? false }

    /// TDLib sends 53-bit integers as JSON numbers and 64-bit ones (`int64`) as strings.
    public func int(_ key: String) -> Int64? {
        switch fields[key] {
        case let value as Int: return Int64(value)
        case let value as Int64: return value
        case let value as Double: return Int64(value)
        case let value as NSNumber: return value.int64Value
        case let value as String: return Int64(value)
        default: return nil
        }
    }

    /// The object as TDLib reads it, secrets included: never print this, print the object itself (Redaction.swift).
    public func json() -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    public static func parse(_ text: String) -> TDObject? {
        var text = text
        return text.withUTF8 { bytes in
            parsing.lock()
            defer { parsing.unlock() }
            return parse(bytes, with: parser)
        }
    }
    private static let parsing = NSLock()
    nonisolated(unsafe) private static let parser = TDParser()

    /// What `TDParser` does not take, Foundation judges.
    static func parse(_ bytes: UnsafeBufferPointer<UInt8>, with parser: TDParser) -> TDObject? {
        if let object = parser.parse(bytes) { return TDObject(object) }
        return (try? JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any]).map { TDObject($0) }
    }

    public var description: String { redacted.json() }
    /// `dump` and failed assertions look at the fields themselves.
    public var customMirror: Mirror { Mirror(self, children: ["json": description]) }
}

public struct TDError: Error, CustomStringConvertible {
    public let code: Int64
    public let message: String
    public init(code: Int64, message: String) {
        self.code = code
        self.message = message
    }

    public var description: String { "TDLib error \(code): \(message)" }
}

/// Rooms: chats that exist only in this program, like the one a quick reply is written in. Their ids (a user's too) are
/// numbers Telegram never gives, so whatever forgets that it is in one can reach no chat of anybody's: `TDClient.send`
/// lets no request through that names a room. The one who made it turns requests into others (`TDClient.route`).
public enum TDRooms {
    /// Real chats end above -5·10¹² (TDLib's own chat identifiers).
    static let base: Int64 = -9_000_000_000_000
    static let last: Int64 = 1 << 20

    public static func id(_ number: Int64) -> Int64 { base - max(1, min(number, last)) }
    public static func contains(_ id: Int64) -> Bool { id < base && id >= base - last }

    /// Whether a request names a room anywhere, in any field that holds ids.
    public static func names(_ request: TDObject) -> Bool { named(request.fields) }

    private static func named(_ fields: [String: Any]) -> Bool {
        fields.contains { key, value in named(value, isId: key.hasSuffix("id") || key.hasSuffix("ids")) }
    }

    private static func named(_ value: Any, isId: Bool) -> Bool {
        if let fields = value as? [String: Any] { return named(fields) }
        if let list = value as? [Any] { return list.contains { named($0, isId: isId) } }
        guard isId else { return false }
        return TDObject(["v": value]).int("v").map(contains) ?? false
    }

    static func refusal(_ request: TDObject) -> TDObject {
        let asks = ["get", "search", "load"].contains { request.type.hasPrefix($0) }
        return TDObject("error", ["code": asks ? 404 : 400, "message": "\(request.type) is not for this chat"])
    }
}

/// One TDLib client instance. Requests carry an `@extra` id and complete through a callback or `async`; updates go
/// to `onUpdate`. Both are delivered through `deliver`, which by default runs them on the main queue.
public final class TDClient: @unchecked Sendable {
    public let id: Int32
    public var onUpdate: ((TDObject) -> Void)?
    public var deliver: (@escaping () -> Void) -> Void = { work in DispatchQueue.main.async(execute: work) }

    /// The one switch over everything that tells other people (or the user's other devices) what this client's user is
    /// doing: `telling` requests are refused unless it is on. Off until the app says it runs for the user
    /// (`Account.setRunMode`), so shots, demo mode and tests can never send one, whoever asks.
    public var tellsOthers = false
    /// Read receipts, "listened" marks, typing, drafts, being in a chat, seeing a story, and sending a failed message again.
    public static let telling: Set<String> = [
        "viewMessages", "openMessageContent", "readAllChatMentions", "readAllChatReactions", "sendChatAction",
        "setChatDraftMessage", "openChat", "closeChat", "resendMessages", "openStory", "closeStory", "clickAnimatedEmojiMessage",
        "clickChatSponsoredMessage", "viewSponsoredChat", "openSponsoredChat", "viewVideoMessageAdvertisement", "clickVideoMessageAdvertisement",
        "readNewsfeed", "sendNewsfeedEvent", "sendMessageViewMetrics", "viewNewsfeedSponsoredMessage", "clickNewsfeedSponsoredMessage",
    ]
    static func tells(_ request: TDObject) -> Bool { telling.contains(request.type) || (request.type == "setOption" && request.string("name") == "online") }
    /// What the user's own settings forbid of those (Spy Mode and the like): such a request is refused. On the main thread.
    public var holdsBack: ((TDObject) -> Bool)?
    /// Whether `send` would let this request out now, for a caller that shows what it told. On the main thread.
    public func lets(_ request: TDObject) -> Bool { !Self.tells(request) || (tellsOthers && holdsBack?(request) != true) }
    /// Lets `pay` reach Telegram: like `tellsOthers`, only in a window the user runs (`Account.setRunMode`).
    public var spendsForReal = false
    /// Asked before a request goes to TDLib, on the main thread: true takes it. What it takes it answers itself, with `pay` or
    /// an error (messages to chats that charge for them, `PaidMessages`).
    public var toll: ((TDObject, ((TDObject) -> Void)?) -> Bool)?
    /// Tests record requests here instead of sending them: called with each request that would reach TDLib, and
    /// what it returns (if anything) is the answer.
    public var recorder: ((TDObject) -> TDObject?)?

    private let lock = NSLock()
    private var pending: [Int: (TDObject) -> Void] = [:]
    /// Threads that wait in `answer`.
    private var waiting: [Int: (TDObject) -> Void] = [:]
    private var nextExtra = 1
    /// What answers in TDLib's place, for demo mode and tests.
    public let fake: FakeTDServer?

    /// Takes the hidden chats out of everything this client says (TDVeil.swift).
    public let veil = TDVeil()

    /// Sends a request past the veil: for hidden chats themselves (their unread counts, taking them off the pinned ones,
    /// declining their calls), never for something that shows. On the main thread.
    public func sendUnveiled(_ request: TDObject, completion: ((TDObject) -> Void)? = nil) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !TDRooms.names(request), !TDSpending.spends(request) else { return }
        pass(request, veiled: false, completion: completion)
    }

    public init() {
        fake = nil
        id = td_create_client_id()
        TDReceiver.shared.register(self)
    }

    /// A client without TDLib: `fake` records its requests and answers them.
    public init(fake: FakeTDServer) {
        id = -1
        self.fake = fake
        fake.client = self
    }

    /// Runs a request TDLib can answer synchronously (logging, parsing), on any thread.
    @discardableResult
    public static func execute(_ request: TDObject) -> TDObject? {
        guard let result = td_execute(request.json()) else { return nil }
        return TDObject.parse(String(cString: result))
    }

    /// What becomes of a request that names a room (`TDRooms`).
    public enum Route {
        case answer(TDObject)
        /// Another request goes to TDLib; its answer comes back changed.
        case replace(TDObject, (TDObject) -> TDObject)
    }
    /// Decides about requests that name a room, on the main thread. Without it they are refused.
    public var route: ((TDObject) -> Route)?

    /// Asked before a request that deletes something (Lockdown Mode), on the main thread: true when it waits for the user, who answers
    /// with `go`. A refused request ends with error 406, which is not for the user to see.
    public var hold: ((_ request: TDObject, _ go: @escaping (Bool) -> Void) -> Bool)?
    static let deleting: Set<String> = ["deleteMessages", "deleteChatHistory", "deleteChat", "leaveChat", "deleteChatMessagesByDate", "deleteChatMessagesBySender", "deleteAllCallMessages"]

    /// `go(true)` when nothing holds the request back, at once or once the user agreed. What was cleared goes out with `sendCleared`.
    public func clear(_ request: TDObject, go: @escaping (Bool) -> Void) {
        if hold?(request, go) != true { go(true) }
    }

    /// Told, on the main thread, when the server refuses something the user did and nobody waits for the answer: without it
    /// the button would seem dead.
    public var onRefused: ((_ error: TDObject) -> Void)?
    static let userActions = ["send", "forward", "edit", "delete", "set", "toggle", "add", "remove", "pin", "unpin", "join", "leave", "create", "report", "stop", "revoke", "reorder", "resend",
                              "clear", "approve", "decline", "ban", "invite", "start", "end", "terminate", "disconnect", "import", "transfer", "upgrade", "discard", "post", "share", "markChecklist"]
    /// These go out by themselves, or their failure is no news to the user.
    static let quiet: Set<String> = ["setOption", "setChatDraftMessage", "setTdlibParameters", "setDatabaseEncryptionKey", "setLogVerbosityLevel", "setNetworkType", "setAlarm", "sendChatAction",
                                     "sendCallSignalingData", "sendNewsfeedEvent", "sendCallRating", "setGroupCallParticipantIsSpeaking", "addRecentlyFoundChat", "removeFileFromDownloads", "addFileToDownloads",
                                     "removeTopChat", "editMessageLiveLocation", "reportWebProxyCarrierError", "discardCall", "setNewsfeedMessageInterest", "sendWebAppCustomRequest", "deleteChatReplyMarkup", "setPaidMessageReactionType"]
    /// Whether a refusal of this request, which nobody waits for, is told to the user.
    static func isUserAction(_ type: String) -> Bool { !quiet.contains(type) && userActions.contains { type.hasPrefix($0) } }
    /// 406 is not for the user to see (TDLib's words); an unchanged message is no failure.
    public static func isTold(_ error: TDObject) -> Bool {
        error.type == "error" && error.int("code") != 406 && (error.int("code") ?? 0) >= 400 && error.string("message")?.isEmpty == false && error.string("message")?.contains("NOT_MODIFIED") != true
            && error.string("message")?.contains("is not modified") != true
    }

    /// Tells the user of a refusal that whoever sent the request only caught.
    public func tell(_ answer: TDObject) { if Self.isTold(answer) { onRefused?(answer) } }
    public func tell(_ error: Error) {
        if let error = error as? TDError { tell(TDObject("error", ["code": error.code, "message": error.message])) }
    }

    public func send(_ request: TDObject, completion given: ((TDObject) -> Void)? = nil) {
        let untold = given == nil && onRefused != nil && Self.isUserAction(request.type) && !TDRooms.names(request)
        let completion = !untold ? given : { [weak self] answer in if Self.isTold(answer) { self?.onRefused?(answer) } }
        guard Self.deleting.contains(request.type), hold != nil else { return sendCleared(request, completion: completion) }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.send(request, completion: completion) }
            return
        }
        clear(request) { goes in
            if goes { self.sendCleared(request, completion: completion) } else { completion?(TDObject("error", ["code": 406, "message": "LOCKDOWN_REFUSED"])) }
        }
    }

    /// `send` for a request that `clear` let go.
    public func sendCleared(_ request: TDObject, completion: ((TDObject) -> Void)? = nil) {
        if toll != nil, !TDRooms.names(request) {
            guard Thread.isMainThread else {
                DispatchQueue.main.async { self.send(request, completion: completion) }
                return
            }
            if toll?(request, completion) == true { return }
        }
        sendFree(request, completion: completion)
    }

    /// `send` without asking the toll: what it let go for nothing. A request that pays is refused here too.
    public func sendFree(_ request: TDObject, completion: ((TDObject) -> Void)? = nil) {
        if TDSpending.spends(request) {
            if let completion { deliver { completion(TDSpending.refusal(request, "pays, and nobody agreed to it")) } }
            return
        }
        pass(request, completion: completion)
    }

    /// Sends a request that takes Stars or money (`TDSpending`), once: for the payment card alone, on the user's click. On the
    /// main thread. Shots, demo mode and tests reach no more than their FakeTDServer.
    public func pay(_ request: TDObject, completion: @escaping (TDObject) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard fake != nil || recorder != nil || spendsForReal else {
            deliver { completion(TDSpending.refusal(request, "is off in this run")) }
            return
        }
        guard !TDRooms.names(request) else { deliver { completion(TDRooms.refusal(request)) }; return }
        pass(request, completion: completion)
    }

    private func pass(_ asked: TDObject, veiled: Bool = true, completion plain: ((TDObject) -> Void)?) {
        var request = asked, completion = plain
        if veiled {
            if let refusal = veil.refusal(request) {
                if let completion { deliver { completion(refusal) } }
                return
            }
            request = veil.restored(request)
            if let plain { completion = { [veil] in plain(veil.veiled($0, to: asked)) } }
        }
        if TDRooms.names(request) {
            guard Thread.isMainThread else {
                DispatchQueue.main.async { self.pass(asked, veiled: veiled, completion: plain) }
                return
            }
            var answer = TDRooms.refusal(request)
            switch route?(request) {
            case .answer(let given)?: answer = given
            case let .replace(other, change)? where !TDRooms.names(other): send(other) { completion?(change($0)) }; return
            default: break
            }
            if let completion { deliver { completion(answer) } }
            return
        }
        if Self.tells(request) {
            if holdsBack != nil, !Thread.isMainThread {
                DispatchQueue.main.async { self.pass(asked, veiled: veiled, completion: plain) }
                return
            }
            if !tellsOthers || holdsBack?(request) == true {
                if let completion {
                    deliver { completion(TDObject("error", ["code": 0, "message": "\(request.type) is off in this run"])) }
                }
                return
            }
        }
        if let recorder {
            let answer = recorder(request)
            if let completion, let answer { deliver { completion(answer) } }
            return
        }
        if let fake {
            // The script and its state belong to the main thread; `request` sends from any.
            guard Thread.isMainThread else {
                DispatchQueue.main.async { self.pass(asked, veiled: veiled, completion: plain) }
                return
            }
            guard let answer = fake.receive(request, then: completion) else { return }
            if let completion { deliver { completion(answer) } }
            return
        }
        if let completion {
            lock.lock()
            let extra = nextExtra
            nextExtra += 1
            pending[extra] = completion
            lock.unlock()
            request["@extra"] = extra
        }
        td_send(id, request.json())
    }

    /// Sends a request and waits for its answer, which does not go through the main thread: for the call engine's threads,
    /// which have TDLib encrypt every frame. Nil when there was none in time.
    public func answer(_ request: TDObject, timeout: TimeInterval) -> TDObject? {
        let done = DispatchSemaphore(value: 0)
        var result: TDObject?
        if fake != nil || recorder != nil {
            guard !Thread.isMainThread else { return fake?.receive(request) }
            send(request) { result = $0; done.signal() }
            return done.wait(timeout: .now() + timeout) == .success ? result : nil
        }
        var request = request
        lock.lock()
        let extra = nextExtra
        nextExtra += 1
        waiting[extra] = { result = $0; done.signal() }
        lock.unlock()
        request["@extra"] = extra
        TDReceiver.shared.backlog.hurry(true)
        defer { TDReceiver.shared.backlog.hurry(false) }
        td_send(id, request.json())
        if done.wait(timeout: .now() + timeout) == .success { return result }
        lock.lock()
        let late = waiting.removeValue(forKey: extra) == nil
        lock.unlock()
        // It came just now: `result` is being written.
        if late { done.wait(); return result }
        return nil
    }

    /// Sends a request and returns its answer, throwing TDLib's `error` objects.
    public func request(_ request: TDObject) async throws -> TDObject {
        let result: TDObject = await withCheckedContinuation { continuation in
            send(request) { continuation.resume(returning: $0) }
        }
        if result.type == "error" {
            throw TDError(code: result.int("code") ?? 0, message: result.string("message") ?? "")
        }
        return result
    }

    fileprivate func receive(_ object: TDObject) {
        var completion: ((TDObject) -> Void)?
        if let extra = object.int("@extra") {
            lock.lock()
            completion = pending.removeValue(forKey: Int(extra))
            let waiter = waiting.removeValue(forKey: Int(extra))
            lock.unlock()
            if let waiter { waiter(object); return }
        }
        var object = object
        object.fields.removeValue(forKey: "@extra")
        object.fields.removeValue(forKey: "@client_id")
        // The ticket lives as long as the closure: until the object was handled, or thrown away.
        if let completion {
            let ticket = TDReceiver.shared.backlog.ticket()
            deliver { withExtendedLifetime(ticket) { completion(object) } }
        } else if let onUpdate {
            let ticket = TDReceiver.shared.backlog.ticket()
            deliver { withExtendedLifetime(ticket) { onUpdate(object) } }
        }
    }
}

/// How many of TDLib's objects wait for the main thread. A decoded object takes many times the memory it has inside TDLib, and
/// after days offline TDLib has them by the hundred thousand, faster than they are handled: the receiving thread stops reading
/// at `limit` and goes on when there is room.
final class TDBacklog: @unchecked Sendable {
    final class Ticket: @unchecked Sendable {
        private let backlog: TDBacklog
        fileprivate init(_ backlog: TDBacklog) { self.backlog = backlog }
        deinit { backlog.change { $0.count -= 1 } }
    }

    private let limit: Int
    private let condition = NSCondition()
    private var count = 0
    /// Threads that wait in `TDClient.answer`, the main one perhaps: what they wait for may be behind the rest.
    private var urgent = 0

    init(limit: Int) { self.limit = limit }

    func ticket() -> Ticket {
        change { $0.count += 1 }
        return Ticket(self)
    }

    func hurry(_ on: Bool) { change { $0.urgent += on ? 1 : -1 } }

    /// Returns once there is room, or somebody is in a hurry.
    func waitForRoom() {
        condition.lock()
        while count >= limit, urgent == 0 { condition.wait() }
        condition.unlock()
    }

    private func change(_ body: (TDBacklog) -> Void) {
        condition.lock()
        body(self)
        condition.broadcast()
        condition.unlock()
    }
}

/// `td_receive` serves every client of the process, so one thread reads it and hands each object to its client.
final class TDReceiver: @unchecked Sendable {
    static let shared = TDReceiver()

    private let lock = NSLock()
    private var clients: [Int32: TDClient] = [:]
    private var thread: Thread?
    let backlog = TDBacklog(limit: 1000)
    /// This thread's own, so it never waits for another one's parsing.
    private let parser = TDParser()

    func register(_ client: TDClient) {
        lock.lock()
        clients[client.id] = client
        if thread == nil {
            // This thread never leaves td_receive for good, and exit() would take TDLib's statics away under it. So the
            // process ends before them: what was registered later (WebKit, plugins) has run by then, and TDLib's files
            // are made to survive this.
            on_exit({ status, _ in fflush(nil); _exit(status) }, nil)
            let thread = Thread { [unowned self] in self.loop() }
            thread.name = "td_receive"
            self.thread = thread
            thread.start()
        }
        lock.unlock()
    }

    private func loop() {
        while true {
            backlog.waitForRoom()
            guard let raw = td_receive(10) else { continue }
            let text = UnsafeRawPointer(raw).assumingMemoryBound(to: UInt8.self)
            guard let object = TDObject.parse(UnsafeBufferPointer(start: text, count: strlen(raw)), with: parser) else { continue }
            let clientId = object.int("@client_id").map(Int32.init)
            lock.lock()
            let client = clientId.flatMap { clients[$0] }
            lock.unlock()
            client?.receive(object)
        }
    }
}
