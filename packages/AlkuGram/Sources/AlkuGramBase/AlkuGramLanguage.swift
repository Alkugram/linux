import Foundation

private let languageLock = NSLock()
private var usesEnglish = Locale.preferredLanguages.first?.hasPrefix("en") ?? false

public func alkuGramSetLanguageCode(_ code: String) {
    languageLock.lock()
    defer { languageLock.unlock() }
    usesEnglish = code.lowercased().hasPrefix("en")
}

public var alkuGramIsEnglish: Bool {
    languageLock.lock()
    defer { languageLock.unlock() }
    return usesEnglish
}

public func alkuL(_ ru: String, _ en: String) -> String {
    alkuGramIsEnglish ? en : ru
}

/// iOS's four-language form (ru, en, zh, ar), for code shared with it; the desktop shows Russian or English.
public func alkuL(_ ru: String, _ en: String, _ zh: String, _ ar: String) -> String {
    alkuGramIsEnglish ? en : ru
}
