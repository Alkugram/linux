import Foundation

/// Hidden chats, kept out of everything the client says. The whole program reads TDLib through `TDClient`, so what the
/// veil takes out here is absent in every list, search, picker and tool, also in those written later:
///
/// - a request that names a hidden chat is answered "Chat not found", as for a chat that does not exist;
/// - an answer loses the hidden chats, their messages, stories and files, and its counts are lowered;
/// - an update about one is told to the stores only (`Account.handle`), which keep it apart.
///
/// Lists that are read, changed and sent back whole (a folder, a privacy rule, close friends) get back what was taken out.
/// `TDClient.sendUnveiled` is the one way past it, for the hidden chats themselves.
public final class TDVeil: @unchecked Sendable {
    private let lock = NSLock()
    private var all: Set<Int64> = []
    private var open: Set<Int64>?
    /// What was taken out of an answer that will be sent back, by the list it was taken from.
    private var taken: [String: [Int64]] = [:]

    /// Bytes of the hidden chats' files by type, in the last storage statistics: they are in "other" there.
    private var folded: [String: Int64] = [:]
    public func foldedSize(_ types: [String]) -> Int64 { lock.withLock { types.reduce(0) { $0 + (folded[$1] ?? 0) } } }

    public init() {}

    /// `hidden`: every hidden chat, with those that belong to them. `open`: the chats of the space that is open; nil when none is.
    public func set(hidden: Set<Int64>, open: Set<Int64>?) { lock.withLock { all = hidden; self.open = open; folded = [:]; changes += 1 } }
    private var changes = 0
    /// Grows with every `set`, for whoever keeps something made with the hidden chats taken out.
    public var version: Int { lock.withLock { changes } }

    /// Whether there is anything to take out now.
    public var isEmpty: Bool { lock.withLock { concealed.isEmpty } }
    private var concealed: Set<Int64> { open.map { all.subtracting($0) } ?? all }

    /// The chats of the space that is open: the lists show only these. Nil when none is.
    public var space: Set<Int64>? { lock.withLock { open } }
    /// The chats that must not show now.
    public var hiddenNow: Set<Int64> { lock.withLock { concealed } }
    /// Every hidden chat, whether its space is open or not.
    public var everyone: Set<Int64> { lock.withLock { all } }
    /// Whether the chat is hidden, also while its space is open: AI tools and plugins never see it.
    public func isHidden(_ chat: Int64) -> Bool { lock.withLock { all.contains(chat) } }
    /// Whether the chat must not show now.
    public func conceals(_ chat: Int64) -> Bool { lock.withLock { all.contains(chat) && open?.contains(chat) != true } }

    /// TDLib's chat ids: a user's own, a basic group's with a minus, a supergroup's or channel's after -100, a secret chat's
    /// from -2·10¹².
    private static func chat(_ key: String, _ id: Int64) -> Int64? {
        if key.hasSuffix("secret_chat_id") { return -2_000_000_000_000 + id }
        if key.hasSuffix("chat_id") { return id }
        switch key {
        case "supergroup_id": return -1_000_000_000_000 - id
        case "basic_group_id": return -id
        default: return nil
        }
    }

    // MARK: Requests

    /// Requests that make or open a chat with a person: their user is the chat.
    private static let persons: Set<String> = ["createPrivateChat", "createNewSecretChat", "createCall"]

    /// The answer to a request that names a hidden chat; nil when it names none.
    func refusal(_ request: TDObject) -> TDObject? {
        guard !isEmpty else { return nil }
        let person = Self.persons.contains(request.type) ? request.int("user_id").map(conceals) == true : false
        return person || names(request.fields) ? Self.notFound : nil
    }

    private static let notFound = TDObject("error", ["code": 404, "message": "Chat not found"])

    private func names(_ fields: [String: Any]) -> Bool {
        fields.contains { key, value in
            if let inner = value as? [String: Any] { return names(inner) }
            if let list = value as? [[String: Any]] { return list.contains(where: names) }
            guard key.hasSuffix("_id"), let id = TDObject(["v": value]).int("v"), id != 0, let chat = Self.chat(key, id) else { return false }
            return conceals(chat)
        }
    }

    /// The request with what the veil took from the list it saves.
    func restored(_ request: TDObject) -> TDObject {
        var request = request
        func back(_ key: String, _ field: String, in fields: inout [String: Any]) {
            guard let ids = lock.withLock({ taken[key + "." + field] }), !ids.isEmpty else { return }
            let now = TDObject(fields).ints(field)
            fields[field] = now + ids.filter { !now.contains($0) }
        }
        switch request.type {
        case "editChatFolder":
            guard var folder = request.object("folder") else { break }
            for field in Self.folderLists { back("folder \(request.int("chat_folder_id") ?? 0)", field, in: &folder.fields) }
            request["folder"] = folder.fields
        case "setCloseFriends": back("friends", "user_ids", in: &request.fields)
        case "setUserPrivacySettingRules":
            guard var holder = request.object("rules") else { break }
            let setting = request.object("setting")?.type ?? ""
            var rules = holder.objects("rules")
            for (type, field) in Self.privacyLists {
                let key = "privacy \(setting) \(type)"
                guard lock.withLock({ taken[key + "." + field]?.isEmpty == false }) else { continue }
                // The first rule that fits a person counts, so exceptions stand before the rest.
                let at = rules.firstIndex { $0.type == type } ?? { rules.insert(TDObject(type, [field: [Int64]()]), at: 0); return 0 }()
                back(key, field, in: &rules[at].fields)
            }
            holder["rules"] = rules.map(\.fields)
            request["rules"] = holder.fields
        default: break
        }
        return request
    }

    private static let folderLists = ["pinned_chat_ids", "included_chat_ids", "excluded_chat_ids"]
    private static let privacyLists = [("userPrivacySettingRuleRestrictChatMembers", "chat_ids"), ("userPrivacySettingRuleRestrictUsers", "user_ids"),
                                       ("userPrivacySettingRuleAllowChatMembers", "chat_ids"), ("userPrivacySettingRuleAllowUsers", "user_ids")]

    // MARK: Answers

    /// An answer without the hidden chats.
    func veiled(_ answer: TDObject, to request: TDObject) -> TDObject {
        // What was remembered must also go once nothing is hidden, or it would come back into a list it was removed from.
        guard !isEmpty || lock.withLock({ !taken.isEmpty }) else { return answer }
        var answer = answer
        switch answer.type {
        case "error", "ok", "file": return answer
        case "chatFolder":
            for field in Self.folderLists { take(field, "folder \(request.int("chat_folder_id") ?? 0)", from: &answer.fields) }
            return answer
        case "userPrivacySettingRules":
            let setting = request.object("setting")?.type ?? ""
            for (type, field) in Self.privacyLists { lock.withLock { taken["privacy \(setting) \(type).\(field)"] = nil } }
            answer["rules"] = answer.objects("rules").map { rule -> [String: Any] in
                var rule = rule
                for field in ["user_ids", "chat_ids"] where rule[field] != nil { take(field, "privacy \(setting) \(rule.type)", from: &rule.fields) }
                return rule.fields
            }
            return answer
        case "users" where request.type == "getCloseFriends":
            take("user_ids", "friends", from: &answer.fields)
            return lowered(answer, by: 0, to: answer.ints("user_ids").count)
        default: break
        }
        guard !isEmpty else { return answer }
        switch answer.type {
        case "chats", "users", "foundUsers":
            let field = answer.type == "chats" ? "chat_ids" : "user_ids"
            let ids = answer.ints(field), left = ids.filter { !conceals($0) }
            guard left.count != ids.count else { return answer }
            answer[field] = left
            return lowered(answer, by: ids.count - left.count)
        // Their owner is found by a number or a link: nobody has it.
        case "user" where request.type.hasPrefix("searchUser"): return answer.int("id").map(conceals) == true ? Self.notFound : answer
        case "messageSenders":
            let senders = answer.objects("senders"), left = senders.filter { ($0.int("user_id") ?? $0.int("chat_id")).map(conceals) != true }
            answer["senders"] = left.map(\.fields)
            return lowered(answer, by: senders.count - left.count)
        case "messageLinkInfo", "chatBoostLinkInfo":
            // As TDLib answers for a chat the user cannot see.
            guard answer.int("chat_id").map(conceals) == true else { break }
            answer["chat_id"] = 0
            answer["message"] = nil
            return answer
        case "chatInviteLinkInfo":
            if answer.int("chat_id").map(conceals) == true { return TDObject("error", ["code": 400, "message": "INVITE_HASH_EXPIRED"]) }
        case "storageStatistics": return foldedStorage(answer)
        default:
            if belongs(answer.fields) { return request.type == "searchPublicChat" ? TDObject("error", ["code": 400, "message": "USERNAME_NOT_OCCUPIED"]) : Self.notFound }
        }
        var dropped = 0
        for (key, value) in answer.fields { if let clean = cleaned(value, &dropped) { answer[key] = clean } }
        return lowered(answer, by: dropped)
    }

    /// The size of the hidden chats' files goes to "other" (chat 0): the sum stays right and names nobody.
    private func foldedStorage(_ answer: TDObject) -> TDObject {
        var answer = answer, chats = answer.objects("by_chat")
        let hidden = chats.filter { $0.int("chat_id").map(conceals) == true }
        var sizes: [String: Int64] = [:]
        for type in hidden.flatMap({ $0.objects("by_file_type") }) { sizes[type.object("file_type")?.type ?? "", default: 0] += type.int("size") ?? 0 }
        lock.withLock { folded = sizes }
        guard !hidden.isEmpty else { return answer }
        chats.removeAll { $0.int("chat_id").map(conceals) == true }
        var other = chats.firstIndex { $0.int("chat_id") == 0 }.map { chats.remove(at: $0) } ?? TDObject("storageStatisticsByChat", ["chat_id": 0, "size": 0, "count": 0, "by_file_type": [Any]()])
        var types = other.objects("by_file_type")
        for chat in hidden {
            for field in ["size", "count"] { other[field] = (other.int(field) ?? 0) + (chat.int(field) ?? 0) }
            for type in chat.objects("by_file_type") {
                if let at = types.firstIndex(where: { $0.object("file_type")?.type == type.object("file_type")?.type }) {
                    for field in ["size", "count"] { types[at][field] = (types[at].int(field) ?? 0) + (type.int(field) ?? 0) }
                } else { types.append(type) }
            }
        }
        other["by_file_type"] = types.map(\.fields)
        answer["by_chat"] = (chats + [other]).map(\.fields)
        return answer
    }

    private func take(_ field: String, _ key: String, from fields: inout [String: Any]) {
        let ids = TDObject(fields).ints(field), hidden = ids.filter(conceals)
        lock.withLock { taken[key + "." + field] = hidden.isEmpty ? nil : hidden }
        if !hidden.isEmpty { fields[field] = ids.filter { !hidden.contains($0) } }
    }

    private func lowered(_ answer: TDObject, by dropped: Int, to exact: Int? = nil) -> TDObject {
        guard let total = answer.int("total_count"), total > 0, dropped > 0 || exact != nil else { return answer }
        var answer = answer
        answer["total_count"] = exact ?? max(0, Int(total) - dropped)
        return answer
    }

    /// The lists inside without what belongs to a hidden chat; nil when nothing changed. A message is taken or left whole.
    private func cleaned(_ value: Any, _ dropped: inout Int) -> Any? {
        if let list = value as? [Any] {
            var changed = false, left: [Any] = []
            for item in list {
                guard let fields = item as? [String: Any] else { left.append(item); continue }
                if belongs(fields) { changed = true; dropped += 1; continue }
                var inner = 0
                if let clean = cleaned(fields, &inner) { left.append(clean); changed = true } else { left.append(item) }
            }
            return changed ? left : nil
        }
        guard var fields = value as? [String: Any], fields["@type"] as? String != "message" else { return nil }
        var changed = false, inner = 0
        for (key, value) in fields { if let clean = cleaned(value, &inner) { fields[key] = clean; changed = true } }
        return changed ? fields : nil
    }

    /// Whether an object is a hidden chat, or is of one.
    private func belongs(_ fields: [String: Any]) -> Bool {
        let object = TDObject(fields)
        switch object.type {
        case "chat": return object.int("id").map(conceals) == true
        case "connectedWebsite": return object.int("bot_user_id").map(conceals) == true
        case "savedMessagesTopic", "starTransaction", "tonTransaction":
            guard let type = object.object("type") else { return false }
            return (type.int("chat_id") ?? type.int("user_id")).map(conceals) == true
        case "closeBirthdayUser": return object.int("user_id").map(conceals) == true
        default: break
        }
        if (object.int("chat_id") ?? object.int("poster_chat_id")).map(conceals) == true { return true }
        for key in ["message", "story", "forum_topic_info"] { if let inner = object.object(key), belongs(inner.fields) { return true } }
        return false
    }

    // MARK: Updates

    /// Whether an update is about a hidden chat: only the stores may have it.
    public func conceals(_ update: TDObject) -> Bool {
        guard !isEmpty else { return false }
        if (update.int("chat_id") ?? update.int("story_poster_chat_id")).map(conceals) == true { return true }
        if update.type == "updateCall" { return update.object("call")?.int("user_id").map(conceals) == true }
        for key in ["chat", "message", "story", "active_stories", "topic", "notification_group", "file_download"] {
            if let inner = update.object(key), belongs(inner.fields) { return true }
        }
        return false
    }

    /// An update that is about many people, without the hidden ones.
    public func veiled(update: TDObject) -> TDObject {
        guard update.type == "updateContactCloseBirthdays", !isEmpty else { return update }
        var update = update
        update["close_birthday_users"] = update.objects("close_birthday_users").filter { !belongs($0.fields) }.map(\.fields)
        return update
    }
}
