import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The first language, as the Mac picks it: the interface starts in the system's language when there are strings for it, the
/// sign-in offers to go on in the suggested one ("Continue in …"), and after signing in a window asks once
/// (ApplicationContext's suggestedLocalization). A language the user chose ends all of this.
extension SettingsLibrary {
    static let suggestionSeen = "language.suggestionSeen"

    /// The system's language or, when the system names none, the one Telegram suggests (by the account and the country).
    func suggestedLanguage(_ environment: [String: String] = Strings.systemEnvironment()) -> String? {
        if let system = Strings.namedLanguage(environment) { return system }
        guard let code = account.store.options["suggested_language_pack_id"] as? String, !code.isEmpty else { return nil }
        return Strings.code(code)
    }

    /// Whether the user has picked a language, or answered the question.
    private var languageIsChosen: Bool { settings.string("language") != nil }

    /// The sign-in's button: its words in the language itself, and the pack; nil when there is nothing to offer.
    public func signInLanguage(_ environment: [String: String] = Strings.systemEnvironment()) async -> (title: String, code: String)? {
        guard !languageIsChosen else { return nil }
        let telegram = (account.store.options["suggested_language_pack_id"] as? String).flatMap { Strings.code($0) }
        guard let code = telegram ?? Strings.namedLanguage(environment), code != strings.language else { return nil }
        guard let title = await suggestionWords(code, ["Login.ContinueOnLanguage"])["Login.ContinueOnLanguage"], !title.isEmpty else { return nil }
        return (title, code)
    }

    /// Strings of a language that is not in use: Telegram's, else the bundled ones.
    private func suggestionWords(_ code: String, _ keys: [String]) async -> [String: String] {
        followTarget()
        var words: [String: String] = [:]
        if let answer = try? await account.client.request(TDObject("getLanguagePackStrings", ["language_pack_id": code, "keys": keys])) {
            for item in answer.objects("strings") {
                if let key = item.string("key"), let text = item.object("value")?.string("value") { words[key] = text }
            }
        }
        if Strings.available.contains(code) {
            let bundled = Strings.read(code)
            for key in keys where words[key] == nil { words[key] = bundled[key] }
        }
        return words
    }

    /// Whether `offerLanguage` has something to ask.
    public var suggestsLanguage: Bool { wantedLanguage(Strings.systemEnvironment()) != nil }

    private func wantedLanguage(_ environment: [String: String]) -> String? {
        guard !languageIsChosen, let code = suggestedLanguage(environment), code != "en", code != strings.language, settings.string(Self.suggestionSeen) != code else { return nil }
        return code
    }

    /// Asks once after signing in, when the system's (or Telegram's) language is not the one the interface is in.
    public func offerLanguage(_ environment: [String: String] = Strings.systemEnvironment()) {
        guard let code = wantedLanguage(environment) else { return }
        followTarget()
        Task { @MainActor in
            let packs = ((try? await account.client.request(TDObject("getLocalizationTargetInfo", ["only_local": false])))?.objects("language_packs") ?? []).compactMap { LanguagePack($0) }
            let offered = packs.filter { $0.official && ($0.id == "en" || $0.id == code) }
            guard offered.count == 2, !languageIsChosen else { return }
            let words = await suggestionWords(code, ["Suggest.Localization.Header", "Suggest.Localization.Other"])
            let english = Strings.read("en")
            let record = Value.record([
                "code": .string(code),
                "languages": .list(offered.map { .record(["code": .string($0.id), "title": .string($0.name), "localizedTitle": .string($0.nativeName)]) }),
                "header": .string(words["Suggest.Localization.Header"] ?? english["Suggest.Localization.Header"] ?? ""),
                "englishHeader": .string(english["Suggest.Localization.Header"] ?? ""),
                "other": .string(words["Suggest.Localization.Other"] ?? english["Suggest.Localization.Other"] ?? ""),
                "englishOther": .string(english["Suggest.Localization.Other"] ?? ""),
            ])
            // Text heights the Mac measures: 14 points in one line.
            let layout = Value.record(["titleHeight": .double(17), "rowTitleHeight": .double(17), "separatorHeight": .double(0.5)])
            _ = modals?.open("settings.language.suggestion", state: ["layout": layout], libraries: ["suggestLanguage"], implement: { [weak self] libraries in
                libraries.implementSource("suggestLanguage.state") { _, _, emit in emit(record); return {} }
                libraries.implementAction("suggestLanguage.apply") { args, call in
                    if let self, let picked = args.first?.asString {
                        self.settings.set(Self.suggestionSeen, code)
                        // English is a choice too, though the interface is in it already.
                        if picked == self.strings.packId { self.settings.set("language", picked) } else { self.changeLanguage(picked) }
                    }
                    call.reply()
                }
                libraries.implementAction("suggestLanguage.other") { _, call in
                    self?.settings.set(Self.suggestionSeen, code)
                    self?.onOpenLanguages?()
                    call.reply()
                }
            }) { _ in }
        }
    }
}
