import LoomCore
import LoomUI
import AlkuCore
import Foundation
import LoomUI
import TDClient

/// Settings ▸ Privacy ▸ Lockdown Mode (`lockdown` of the Mac's catalog). The rules are this device's; "Calls and messages from
/// contacts" changes the account's privacy settings and remembers here what they were.
extension SettingsLibrary {
    private static let limited = [("voiceCalls", "userPrivacySettingAllowCalls"), ("groupInvitations", "userPrivacySettingAllowChatInvites")]
    private static let lockdownPages = ["lockdown.state", "lockdown.privacy", "settings.state", "privacySecurity.state"]
    /// What the settings were, by account.
    private var beforeKey: String { "lockdown.privacyBefore.\(account.store.myId ?? 0)" }

    func installLockdown(_ libraries: LoomLibraries) {
        source(libraries, "lockdown.state") { _ in
            .record(["enabled": .bool(Lockdown.isEnabled), "rules": .list(Lockdown.Category.allCases.map {
                .record(["id": .string($0.rawValue), "supported": .list($0.supported.map { .string($0.rawValue) }), "rule": .string(Lockdown.stored($0).rawValue), "defaultRule": .string($0.standard.rawValue)])
            })])
        }
        source(libraries, "lockdown.privacy", load: { [weak self] in self?.readLimits() }) { [weak self] _ in self?.limitsData() ?? .null }
        action(libraries, "lockdown.setEnabled") { [weak self] args in
            let on = args.first?.isTruthy == true
            if let ask = self?.onLockdown { ask(on) } else { Lockdown.setEnabled(on) }
        }
        action(libraries, "lockdown.setRule") { args in
            guard args.count > 1, let category = args[0].asString.flatMap(Lockdown.Category.init), let rule = args[1].asString.flatMap(Lockdown.Rule.init) else { return }
            Lockdown.set(category, rule)
        }
        action(libraries, "lockdown.setContactsOnly") { [weak self] args in self?.limitToContacts(args.first?.isTruthy == true) }
        Lockdown.onChange.append { [weak self] in
            self?.readLimits()
            self?.publish(Self.lockdownPages)
        }
    }

    private func readLimits() {
        guard Lockdown.isEnabled else { return }
        for (key, setting) in Self.limited { read("privacy." + key, TDObject("getUserPrivacySettingRules", ["setting": ["@type": setting]]), inDemo: true, publishing: ["lockdown.privacy"]) }
        read("privacy.newChats", TDObject("getNewChatPrivacySettings"), inDemo: true, publishing: ["lockdown.privacy"])
    }

    private func limitsData() -> Value {
        guard let calls = server["privacy.voiceCalls"].map(PrivacyRules.init), let invites = server["privacy.groupInvitations"].map(PrivacyRules.init), let chats = server["privacy.newChats"] else { return .null }
        return .record(["voiceCallsEveryone": .bool(calls.mode == .everybody), "groupInvitationsEveryone": .bool(invites.mode == .everybody),
                        "nonContactChatsEverybody": .bool(chats.bool("allow_new_chats_from_unknown_users"))])
    }

    private func limitToContacts(_ on: Bool) {
        let settings = LocalSettings.shared
        func change(_ key: String, _ setting: String, _ rules: TDObject) {
            serverChange(TDObject("setUserPrivacySettingRules", ["setting": ["@type": setting], "rules": rules.fields]), cache: "privacy." + key, value: rules, publishing: Self.lockdownPages)
        }
        func chats(_ value: TDObject) {
            serverChange(TDObject("setNewChatPrivacySettings", ["settings": value.fields]), cache: "privacy.newChats", value: value, publishing: Self.lockdownPages)
        }
        if on {
            var before: [String: Any] = [:]
            for (key, setting) in Self.limited {
                guard let now = server["privacy." + key] else { return }
                var rules = PrivacyRules(now)
                guard rules.mode == .everybody else { continue }
                before[key] = now.fields
                rules.mode = .contacts
                change(key, setting, rules.td(isGroup: isGroup))
            }
            if let now = server["privacy.newChats"], now.bool("allow_new_chats_from_unknown_users") {
                before["newChats"] = now.fields
                var value = now
                value["allow_new_chats_from_unknown_users"] = false
                chats(value)
            }
            settings.set(beforeKey, before.isEmpty ? nil : before)
        } else {
            guard let before = settings.value(beforeKey) as? [String: Any] else {
                onLockdownManual?()
                publish(["lockdown.privacy"])
                return
            }
            for (key, setting) in Self.limited { if let rules = before[key] as? [String: Any] { change(key, setting, TDObject(rules)) } }
            if let value = before["newChats"] as? [String: Any] { chats(TDObject(value)) }
            settings.set(beforeKey, nil)
        }
    }
}
