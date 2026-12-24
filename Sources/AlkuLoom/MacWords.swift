import Foundation

/// The Mac's strings name its keys, apps and the computer itself; here they name this computer's.
extension Strings {
    /// Keys whose texts are written anew, as (English, Russian).
    static let linuxTexts: [String: (en: String, ru: String)] = [
        "Context.ShowInFinder": ("Show in Folder", "Показать в папке"),
        "NotificationSettings.BounceDockIcon": ("Request Attention", "Привлекать внимание к окну"),
        "VoiceOver.Common.OpenInSafari": ("Open in Browser", "Открыть в браузере"),
        "DeviceKeyRecovery.Waiting": ("Waiting for the keyring to be unlocked…", "Ожидание разблокировки хранилища ключей…"),
    ]

    private static let phrases: [(String, String)] = [
        ("⌘+", "Ctrl+"), ("⌘", "Ctrl+"), ("⌥+", "Alt+"), ("⌥", "Alt+"), ("⇧+", "Shift+"), ("⇧", "Shift+"), ("⌃+", "Ctrl+"), ("⌃", "Ctrl+"),
        ("another Mac", "another computer"), ("this Mac", "this computer"), ("your Mac", "your computer"),
        ("Show in Finder", "Show in Folder"), ("Show In Finder", "Show in Folder"),
        ("этом Mac", "этом компьютере"), ("этот Mac", "этот компьютер"), ("этого Mac", "этого компьютера"), ("другого Mac", "другого компьютера"), ("Вашем Mac", "Вашем компьютере"),
        ("на Mac", "на компьютере"), ("Показать в Finder", "Показать в папке"), ("в Finder", "в папке"),
    ]

    /// Every text of a table with this computer's words. AlkuGram's own texts are left: they speak of the Mac on purpose.
    static func linuxWords(_ table: [String: String], language: String) -> [String: String] {
        var result = table
        for (key, text) in table where !key.hasPrefix("AlkuGram.") {
            guard text.unicodeScalars.contains(where: { "⌘⌥⇧⌃".unicodeScalars.contains($0) }) || text.contains("Mac") || text.contains("Finder") else { continue }
            result[key] = linuxWords(text)
        }
        for (key, words) in linuxTexts {
            if language == "ru" { result[key] = words.ru } else if language == "en" || table[key]?.contains("Finder") == true { result[key] = words.en }
        }
        for (key, words) in [hiddenTexts, lockdownTexts, recoveryTexts].joined() {
            if language == "ru" { result[key] = words.ru } else if language == "en", let text = words.en { result[key] = text }
        }
        return result
    }

    static func linuxWords(_ text: String) -> String {
        var text = text
        for (mac, linux) in phrases where text.contains(mac) {
            // Not the beginning of another word ("macOS", "MacBook").
            if mac.hasSuffix("Mac") { text = text.replacingOccurrences(of: NSRegularExpression.escapedPattern(for: mac) + "(?![\\p{L}])", with: linux, options: .regularExpression) }
            else { text = text.replacingOccurrences(of: mac, with: linux) }
        }
        return text
    }
}
