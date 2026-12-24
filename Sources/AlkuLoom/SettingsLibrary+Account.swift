import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The account's page Privacy and Security.
extension SettingsLibrary {
    // MARK: privacySecurity

    /// TDLib's privacy settings, by the keys settings.privacy.loom reads.
    static let privacyKeys: [(key: String, setting: String)] = [
        ("phoneNumber", "userPrivacySettingShowPhoneNumber"), ("presence", "userPrivacySettingShowStatus"),
        ("groupInvitations", "userPrivacySettingAllowChatInvites"), ("voiceCalls", "userPrivacySettingAllowCalls"),
        ("profilePhoto", "userPrivacySettingShowProfilePhoto"), ("bio", "userPrivacySettingShowBio"),
        ("gifts", "userPrivacySettingAutosaveGifts"), ("birthday", "userPrivacySettingShowBirthdate"),
        ("forwards", "userPrivacySettingShowLinkInForwardedMessages"), ("voiceMessages", "userPrivacySettingAllowPrivateVoiceAndVideoNoteMessages"),
        ("savedMusic", "userPrivacySettingShowProfileAudio"),
    ]

    /// `userPrivacySettingRules` as the Mac's privacy rows read them: the mode, how many people are allowed or denied
    /// beyond it (`count`: a group counts with its members), and whether Premium users are allowed.
    static func privacyRule(_ td: TDObject, count: ([Int64]) -> Int = { $0.count }) -> Value {
        let rules = PrivacyRules(td).effective, allowed = count(rules.allowed), denied = count(rules.denied)
        return .record(["mode": .string(rules.mode.rawValue), "allowed": allowed > 0 ? .int(allowed) : .null, "denied": denied > 0 ? .int(denied) : .null,
                        "premium": .bool(rules.allowsPremium)])
    }

    func privacyData() -> Value {
        var privacy: [String: Value] = [:]
        var complete = true
        for (key, _) in Self.privacyKeys {
            if let rules = server["privacy." + key] { privacy[key] = Self.privacyRule(rules, count: peopleCount) } else { complete = false }
        }
        let newChats = server["privacy.newChats"]
        let price = Int(newChats?.int("incoming_paid_message_star_count") ?? 0)
        privacy["messages"] = .record([
            "mode": .string(price > 0 ? "paid" : (newChats?.bool("allow_new_chats_from_unknown_users") ?? true) ? "everyone" : "contacts"),
            "price": .int(price),
        ])
        let ttlDays = server["privacy.ttl"]?.int("days")
        privacy["accountRemovalTimeout"] = .int(Int(ttlDays ?? 180) * 86400)
        if let timer = server["privacy.autoDelete"]?.int("time") { privacy["messageAutoremoveTimeout"] = .int(Int(timer)) }
        if newChats == nil || ttlDays == nil { complete = false }
        let password = server["privacy.password"]
        return .record([
            "loaded": .bool(server["privacy.blocked"] != nil),
            "privacy": complete ? .record(privacy) : .null,
            "twoStepSet": password.map { .bool($0.bool("has_password")) } ?? .null,
            "emailPattern": (password?.string("login_email_address_pattern")).flatMap { $0.isEmpty ? nil : Value.string($0) } ?? .null,
            "passcode": .bool(passcode?.isSet == true), "blocked": .int(Int(server["privacy.blocked"]?.int("total_count") ?? 0)),
            "suggestions": .bool(!optionIsOn("disable_top_chats")),
            "appStore": .bool(false), "passkeyOptions": .null, "passkeyCount": .int(0),
            "phonePrefix": .string(String((account.store.myId.flatMap { account.store.users[$0]?.raw.string("phone_number") } ?? "").prefix(1))),
            "languageCode": .string(strings.language), "debug": .bool(false),
            "canAdjustSensitiveContent": .bool(optionIsOn("can_ignore_sensitive_content_restrictions")),
            "sensitiveContentEnabled": .bool(optionIsOn("ignore_sensitive_content_restrictions")),
            "sensitiveOverride": .null,
            "webSessions": .bool((server["privacy.websites"]?.objects("websites").count ?? 0) > 0),
            // Only where there can be secret chats.
            "secretPreview": ["", "off", "unfinished"].contains(encryption()) ? .null : .bool(LocalSettings.shared.bool(LocalSettings.secretPreviews)), "globalTimeout": .null, "accountTimeout": .null,
        ])
    }

    /// A boolean TDLib option: as just set here, else as TDLib last told.
    private func optionIsOn(_ name: String) -> Bool { server["option." + name]?.bool("value") ?? (account.store.options[name] as? Bool ?? false) }

    private func setOption(_ name: String, _ on: Bool) {
        let value = TDObject("optionValueBoolean", ["value": on])
        serverChange(TDObject("setOption", ["name": name, "value": value.fields]), cache: "option." + name, value: value, publishing: ["privacySecurity.state"])
    }

    /// "If away for": deletes the account after so many days without use.
    public func setAccountTtl(days: Int) {
        let ttl = TDObject("accountTtl", ["days": days])
        serverChange(TDObject("setAccountTtl", ["ttl": ["@type": "accountTtl", "days": days]]), cache: "privacy.ttl", value: ttl, publishing: ["privacySecurity.state"])
    }

    func installPrivacy(_ libraries: LoomLibraries) {
        let names = ["privacySecurity.state"]
        source(libraries, "privacySecurity.state", load: { [weak self] in
            guard let self else { return }
            for (key, setting) in Self.privacyKeys {
                self.read("privacy." + key, TDObject("getUserPrivacySettingRules", ["setting": ["@type": setting]]), inDemo: true, publishing: names)
            }
            self.read("privacy.newChats", TDObject("getNewChatPrivacySettings"), inDemo: true, publishing: names)
            self.read("privacy.ttl", TDObject("getAccountTtl"), inDemo: true, publishing: names)
            self.read("privacy.autoDelete", TDObject("getDefaultMessageAutoDeleteTime"), inDemo: true, publishing: names)
            self.reloadPassword()
            self.reloadBlocked()
            self.read("privacy.websites", TDObject("getConnectedWebsites"), inDemo: true, publishing: names)
        }) { [weak self] _ in self?.privacyData() ?? .null }
        action(libraries, "privacySecurity.refreshTwoStep") { [weak self] _ in self?.reloadPassword() }
        action(libraries, "privacySecurity.setSuggestions") { [weak self] args in self?.setOption("disable_top_chats", args.first?.flag == false) }
        action(libraries, "privacySecurity.setSensitive") { [weak self] args in self?.setOption("ignore_sensitive_content_restrictions", args.first?.flag == true) }
        action(libraries, "privacySecurity.setAccountTimeout") { [weak self] args in
            self?.setAccountTtl(days: (args.first?.asInt ?? 15_552_000) / 86400)
        }
        action(libraries, "privacySecurity.clearDrafts") { [weak self] _ in
            // Secret chats' drafts are not in the cloud.
            self?.serverChange(TDObject("clearAllDraftMessages", ["exclude_secret_chats": true]), apply: {}, revert: {})
        }
        action(libraries, "privacySecurity.openPrivacy") { [weak self] args in self?.openPrivacy(args.first?.text ?? "") }
        action(libraries, "privacySecurity.open") { [weak self] args in self?.openSecurityPage(args.first?.text ?? "") }
        action(libraries, "privacySecurity.setSecretPreview") { [weak self] args in
            LocalSettings.shared.set(LocalSettings.secretPreviews, args.first?.flag == true)
            self?.publish(["privacySecurity.state"])
        }
    }

    func reloadPassword() {
        read("privacy.password", TDObject("getPasswordState"), inDemo: true, publishing: ["privacySecurity.state"])
    }

    public func openSecurityPage(_ id: String) {
        switch id {
        case "blocked": onPush?("settings.blocked", "PrivacySettings.BlockedUsers", [:])
        case "globalTimer": onPush?("settings.autoremove", "GlobalTimer.Title", [:])
        case "webSessions": onPush?("sessions.websites", "Telegram.WebSessionsController", [:])
        case "loginEmail": openLoginEmail()
        case "passcode": openPasscode()
        case "twoStep":
            twoStep.clear()
            onPush?("settings.twostep", "PrivacySettings.TwoStepVerification", [:])
        case "hiddenChats", "lockdown": onProtectionPage?(id)
        default: unbuilt("privacySecurity.open(\(id))")
        }
    }
}
