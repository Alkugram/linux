import Foundation
import TDClient

extension DemoSettings {
    /// Language packs: official ones, and "Pirate English", a community pack on English.
    func installLanguages() {
        func info(_ id: String, _ name: String, _ native: String, base: String = "", plural: String? = nil) -> [String: Any] {
            Self.object("languagePackInfo", ["id": id, "base_language_pack_id": base, "name": name, "native_name": native, "plural_code": plural ?? id, "is_official": base.isEmpty,
                                             "is_rtl": false, "is_beta": false, "is_installed": !base.isEmpty, "total_string_count": 200, "translated_string_count": base.isEmpty ? 200 : 83,
                                             "local_string_count": 0, "translation_url": "https://translations.telegram.org/\(id)/"])
        }
        let pirate = info("pirate-raw", "Pirate English", "Pirate", base: "en", plural: "en")
        let official = [info("en", "English", "English"), info("de", "German", "Deutsch"), info("it", "Italian", "Italiano"), info("pt-br", "Portuguese (Brazil)", "Português (Brasil)", plural: "pt"),
                        info("ru", "Russian", "Русский"), info("es", "Spanish", "Español"), info("uk", "Ukrainian", "Українська")]
        var added = [pirate]
        func string(_ key: String, _ text: String) -> [String: Any] {
            Self.object("languagePackString", ["key": key, "value": Self.object("languagePackStringValueOrdinary", ["value": text])])
        }
        server.on("getLocalizationTargetInfo") { _ in TDObject("localizationTargetInfo", ["language_packs": official + added]) }
        server.on("getLanguagePackInfo") { request in
            let id = request.string("language_pack_id") ?? ""
            return (official + [pirate]).first { $0["id"] as? String == id }.map { TDObject($0) } ?? TDObject("error", ["code": 400, "message": "LANG_CODE_NOT_SUPPORTED"])
        }
        server.on("getLanguagePackStrings") { request in
            let id = request.string("language_pack_id") ?? ""
            var strings: [[String: Any]] = []
            switch id {
            case "pirate-raw": strings = [string("Settings.Title", "Ship's Cabin"), string("Language.LanguageName", "Pirate"), string("ChatList.Title", "Scrolls"), string("SearchField.Search", "Plunder")]
            case "pt-br": strings = [string("Settings.Title", "Configurações"), string("SearchField.Search", "Buscar")]
            default: strings = [string("Language.LanguageName", id)]
            }
            return TDObject("languagePackStrings", ["strings": strings])
        }
        server.on("addCustomServerLanguagePack") { _ in if added.isEmpty { added = [pirate] }; return TDObject("ok") }
        server.on("deleteLanguagePack") { _ in added = []; return TDObject("ok") }
    }
}
