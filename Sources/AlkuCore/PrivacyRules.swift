import TDClient

/// One of Telegram's privacy rules (`userPrivacySettingRules`) as the Mac's pages show it: everybody, contacts or nobody, with the
/// people and groups always or never allowed.
public struct PrivacyRules: Equatable {
    public enum Mode: String { case everybody, contacts, nobody }

    public var mode = Mode.nobody
    /// Users by id, groups by (negative) chat id, in the order they were added.
    public var allowed: [Int64] = []
    public var denied: [Int64] = []
    /// Every Premium user (group invitations) or every bot (gifts) is allowed too.
    public var allowsPremium = false
    public var allowsBots = false

    public init(mode: Mode = .nobody) { self.mode = mode }

    /// TDLib goes through the rules in order and the first that names someone decides, so the base is the first rule for all.
    public init(_ rules: TDObject) {
        var base: Mode?
        for rule in rules.objects("rules") {
            func ids(_ key: String) -> [Int64] { (rule[key] as? [Any] ?? []).compactMap { TDObject(["id": $0]).int("id") } }
            switch rule.type {
            case "userPrivacySettingRuleAllowAll": base = base ?? .everybody
            case "userPrivacySettingRuleAllowContacts": base = base ?? .contacts
            case "userPrivacySettingRuleRestrictAll": base = base ?? .nobody
            case "userPrivacySettingRuleAllowPremiumUsers": allowsPremium = true
            case "userPrivacySettingRuleAllowBots": allowsBots = true
            case "userPrivacySettingRuleAllowUsers": allowed += ids("user_ids")
            case "userPrivacySettingRuleAllowChatMembers": allowed += ids("chat_ids")
            case "userPrivacySettingRuleRestrictUsers": denied += ids("user_ids")
            case "userPrivacySettingRuleRestrictChatMembers": denied += ids("chat_ids")
            default: break
            }
        }
        mode = base ?? .nobody
    }

    /// What is in force: nobody is an exception to what already holds for all.
    public var effective: PrivacyRules {
        var rules = self
        if mode == .everybody { rules.allowed = []; rules.allowsPremium = false; rules.allowsBots = false }
        if mode == .nobody { rules.denied = [] }
        return rules
    }

    public var td: TDObject { td { $0 < 0 } }

    /// For `setUserPrivacySettingRules`: the exceptions first. `isGroup`: demo mode's groups have ids like users'.
    public func td(isGroup: (Int64) -> Bool) -> TDObject {
        let rules = effective
        var list: [[String: Any]] = []
        func add(_ type: String, _ key: String? = nil, _ ids: [Int64] = []) {
            if let key { if !ids.isEmpty { list.append(["@type": "userPrivacySettingRule" + type, key: ids]) } } else { list.append(["@type": "userPrivacySettingRule" + type]) }
        }
        add("RestrictUsers", "user_ids", rules.denied.filter { !isGroup($0) })
        add("AllowUsers", "user_ids", rules.allowed.filter { !isGroup($0) })
        add("RestrictChatMembers", "chat_ids", rules.denied.filter(isGroup))
        add("AllowChatMembers", "chat_ids", rules.allowed.filter(isGroup))
        if rules.allowsPremium { add("AllowPremiumUsers") }
        if rules.allowsBots { add("AllowBots") }
        switch rules.mode {
        case .everybody: add("AllowAll")
        case .contacts: add("AllowContacts"); add("RestrictAll")
        case .nobody: add("RestrictAll")
        }
        return TDObject("userPrivacySettingRules", ["rules": list])
    }

    /// Replaces a list of exceptions; who is added there leaves the opposite one.
    public mutating func setAllowed(_ ids: [Int64]) { allowed = ids; denied.removeAll { ids.contains($0) } }
    public mutating func setDenied(_ ids: [Int64]) { denied = ids; allowed.removeAll { ids.contains($0) } }
}
