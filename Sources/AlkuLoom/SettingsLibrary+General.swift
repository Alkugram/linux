import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Settings ▸ General (settings.general.loom) with Power Saving (settings.litemode.loom) and the shortcuts' list. All of it
/// is kept on this device, as on the Mac. The rows that have nothing behind them on Linux are not in the document
/// (Mac/patches/settings.general.patch).
extension SettingsLibrary {
    /// The page's switches and where they are kept.
    static let generalKeys = [
        "emojiReplacements": "general.emojiReplacements", "bigEmoji": "general.bigEmoji", "contactsTab": "general.contactsTab", "callsTab": "general.callsTab",
        "largePhotos": "sendLargePhotos", "spellWhileTyping": "general.spellWhileTyping", "spellAuto": "general.spellAuto", "statusBar": "general.tray", "startHidden": "general.startHidden",
        "profileId": "alkugram.showProfileIdRow",
    ]
    /// The document's numbers of what a double click on a message does.
    static let clickActions = ["edit": 0, "reply": 1, "forward": 2, "react": 4]

    func generalData() -> Value {
        var record: [String: Value] = [
            "ready": .bool(true), "liteMode": .bool(PowerSaving.isOn(settings)), "predictEmoji": .bool(true), "showAssistant": .bool(false),
            "forceTouch": .int(Self.clickActions[settings.string("general.doubleClick") ?? "reply"] ?? 1), "sending": .string(settings.string("general.sendKey") ?? "enter"),
            "plugins": .bool(false), "loomDeveloper": .bool(false),
        ]
        for name in ["spellGrammar", "previewChats", "rtf"] { record[name] = .bool(false) }
        record["spelling"] = .list(spellingLanguages.map { .string(Locale(identifier: strings.packId).localizedString(forIdentifier: $0) ?? $0) })
        for (name, key) in Self.generalKeys { record[name] = .bool(settings.bool(key)) }
        record.merge(system.fields(settings)) { $1 }
        return .record(LoomRecord(record))
    }

    func powerData() -> Value {
        .record(["enabled": .bool(settings.bool("power.enabled")), "lowBattery": .int(Int(settings.number("power.lowBattery") ?? 100)),
                 "liquidGlass": .bool(false), "liquidGlassAvailable": .bool(false),
                 "keys": .list(PowerSaving.keys.map { .record(["key": .string($0), "on": .bool(settings.bool(PowerSaving.stored($0)))]) })])
    }

    func powerChanged() {
        PowerSaving.apply(settings)
        publish(["liteMode.state", "generalSettings.state", "dataStorage.state"])
        onGeneral?("power")
    }

    func installGeneral(_ libraries: LoomLibraries) {
        installSystem(libraries)
        source(libraries, "generalSettings.state") { [weak self] _ in self?.generalData() ?? .null }
        action(libraries, "generalSettings.toggle") { [weak self] args in
            if let self, args.first?.asString == "autostart", let on = self.system.autostart?() {
                self.system.setAutostart?(!on)
                self.publish(["generalSettings.state"])
                return
            }
            guard let self, let name = args.first?.asString, let key = Self.generalKeys[name] else { return }
            self.settings.set(key, !self.settings.bool(key))
            self.publish(["generalSettings.state"])
            self.onGeneral?(name)
        }
        action(libraries, "generalSettings.setForceTouch") { [weak self] args in
            guard let self, let name = args.first?.asString, Self.clickActions[name] != nil else { return }
            self.settings.set("general.doubleClick", name)
            self.publish(["generalSettings.state"])
        }
        action(libraries, "generalSettings.setSending") { [weak self] args in
            guard let self, let key = args.first?.asString, ["enter", "cmdEnter"].contains(key) else { return }
            self.settings.set("general.sendKey", key)
            self.publish(["generalSettings.state"])
        }
        action(libraries, "generalSettings.open") { [weak self] args in
            guard let self else { return }
            switch args.first?.asString {
            case "liteMode": self.onPush?("settings.litemode", "LiteMode.Title", [:])
            case "calls": self.onPush?("calls.settings", "CallSettings.Title", [:])
            case "shortcuts": self.onPush?("settings.shortcuts", "ShortcutsController.Title", [:])
            default: self.unbuilt("generalSettings.open(\(args.first?.text ?? ""))")
            }
        }
        source(libraries, "liteMode.state") { [weak self] _ in self?.powerData() ?? .null }
        action(libraries, "liteMode.toggle") { [weak self] _ in
            guard let self else { return }
            self.settings.set("power.enabled", !self.settings.bool("power.enabled"))
            self.powerChanged()
        }
        action(libraries, "liteMode.setLowBattery") { [weak self] args in
            guard let self, let percent = args.first?.asDouble else { return }
            self.settings.set("power.lowBattery", max(10, min(100, percent.rounded())))
            self.powerChanged()
        }
        action(libraries, "liteMode.toggleKey") { [weak self] args in
            guard let self, let key = args.first?.asString, PowerSaving.keys.contains(key) else { return }
            self.settings.set(PowerSaving.stored(key), !self.settings.bool(PowerSaving.stored(key)))
            self.powerChanged()
        }
        action(libraries, "liteMode.toggleLiquidGlass") { _ in }
    }
}
