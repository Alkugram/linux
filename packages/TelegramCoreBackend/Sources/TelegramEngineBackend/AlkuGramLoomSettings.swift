import AlkuGramBase
import LoomCore
import LoomTelegramAPI

/// AlkuGram's preferences for documents, as `alkugram.<name>` in the settings library.
enum AlkuGramLoomSettings {
    static func make(_ store: AlkuGramSettingsStore = .shared) -> [LoomAppSetting] {
        func bool(_ name: String, _ path: WritableKeyPath<AlkuGramSettings, Bool>) -> LoomAppSetting {
            LoomAppSetting("alkugram." + name, .bool, observe: { emit in store.observe { emit(.bool($0[keyPath: path])) } },
                           write: { value in store.update { $0[keyPath: path] = value.isTruthy } })
        }
        func int(_ name: String, _ range: ClosedRange<Int>, _ path: WritableKeyPath<AlkuGramSettings, Int>) -> LoomAppSetting {
            LoomAppSetting("alkugram." + name, .int(range, step: 1), observe: { emit in store.observe { emit(.int($0[keyPath: path])) } },
                           write: { value in if let number = value.asInt { store.update { $0[keyPath: path] = number } } })
        }
        func choice(_ name: String, _ values: [String], _ path: WritableKeyPath<AlkuGramSettings, String>) -> LoomAppSetting {
            LoomAppSetting("alkugram." + name, .choice(values), observe: { emit in store.observe { emit(.string($0[keyPath: path])) } },
                           write: { value in if let text = value.asString { store.update { $0[keyPath: path] = text } } })
        }
        func asking(_ name: String, _ range: ClosedRange<Int>, read: @escaping (AlkuGramSettings) -> Int, asks: Int, question: @escaping () -> Void, write: @escaping (inout AlkuGramSettings, Int) -> Void) -> LoomAppSetting {
            LoomAppSetting("alkugram." + name, .int(range, step: 1), observe: { emit in store.observe { emit(.int(read($0))) } }, write: { value in
                guard let number = value.asInt else { return }
                if number == asks { question() } else { store.update { write(&$0, number) } }
            })
        }
        return [bool("ghostMode", \.ghostMode), bool("alwaysOnline", \.alwaysOnline), bool("trackBotMessages", \.trackBotMessages),
                bool("ignoreCopyProtection", \.ignoreCopyProtection), int("transferSpeed", 0...2, \.transferSpeed), int("explorer", 0...2, \.explorer),
                bool("showSecondsInTime", \.showSecondsInTime), bool("showDeletedMark", \.showDeletedMark), bool("dimDeletedMessages", \.dimDeletedMessages),
                bool("showEditedMark", \.showEditedMark), bool("showEditHistory", \.showEditHistory), bool("smartEditHistory", \.smartEditHistory),
                bool("hideGroupAvatars", \.hideGroupAvatars), bool("hideAds", \.hideAds), bool("spyMode", \.spyMode),
                bool("showMessageIds", \.showMessageIds), bool("hideStories", \.hideStories), bool("hideAllChatsFolder", \.hideAllChatsFolder),
                bool("hideExpiredSubscriptions", \.hideExpiredSubscriptions), bool("hideWallet", \.hideWallet), bool("showProfileIdRow", \.showProfileIdRow),
                bool("askSpyStories", \.askSpyStories),
                bool("showAlkuGramPresence", \.showAlkuGramPresence), bool("showAlkBadges", \.showAlkBadges), bool("checkUpdates", \.checkUpdates),
                bool("sendStats", \.sendStats), bool("sendCrashes", \.sendCrashes), bool("mcpServer", \.mcpServer), bool("hiddenEnabled", \.hiddenEnabled), bool("hiddenRevealOnHold", \.hiddenRevealOnHold), bool("hiddenMatchCovers", \.hiddenMatchCovers), bool("larpOfficialBadge", \.larpOfficialBadge),
                asking("larpPhoneMode", 0...2, read: \.larpPhoneMode, asks: 2, question: { AlkuGramQuestions.larpPhone() }, write: { $0.larpPhoneMode = $1 }),
                asking("larpBadgeChoice", 0...1, read: { $0.larpBotBadgeFileId == 0 ? 0 : 1 }, asks: 1, question: { AlkuGramQuestions.larpBadge() }, write: { settings, _ in settings.larpBotBadgeFileId = 0 }),
                int("mentionInlineBotsLimit", 0...50, \.mentionInlineBotsLimit),
                int("longTextMode", 0...2, \.longTextMode), int("repeatSendIntervalMs", 0...60_000, \.repeatSendIntervalMs),
                bool("tripleTapEnabled", \.tripleTapEnabled), int("tripleTapPreset", 0...(AlkuGramTripleTap.presets.count - 1), \.tripleTapPreset),
                bool("buttonContextMenu", \.buttonContextMenu), bool("disableBotWidgets", \.disableBotWidgets),
                int("deleteUnreadAfter", 0...86_400, \.deleteUnreadAfter), int("unreadButtonMode", 0...3, \.unreadButtonMode),
                bool("massBlockSkipContacts", \.massBlockSkipContacts), bool("massBlockSkipAdmins", \.massBlockSkipAdmins),
                bool("massBlockSkipBots", \.massBlockSkipBots), bool("voiceAsText", \.voiceAsText), bool("showViewsGain", \.showViewsGain),
                bool("unreadCountOnAvatars", \.unreadCountOnAvatars), int("chatLockInterval", -1...86_400, \.chatLockInterval),
                choice("cardDesign", AlkuGramCardDesign.ids, \.cardDesign)]
    }
}
