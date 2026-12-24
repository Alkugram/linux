import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Settings ▸ Language's packs: Telegram's own and the community ones the user has added, downloaded when chosen. The bundled
/// languages do without a connection.
extension SettingsLibrary {
    private static let names = ["language.list"]
    var packFolder: URL { settings.url.deletingLastPathComponent() }

    /// TDLib gives the packs of one app; the Mac's has this client's strings.
    func followTarget() { chooseTarget() }
    private func chooseTarget() {
        account.client.send(TDObject("setOption", ["name": "localization_target", "value": ["@type": "optionValueString", "value": "macos"]]))
    }

    func readLanguages() {
        guard loadsFromServer ? account.authState == .ready : true else { return }
        chooseTarget()
        read("language.packs", TDObject("getLocalizationTargetInfo", ["only_local": false]), inDemo: true, publishing: Self.names)
    }

    private var cloudPacks: [LanguagePack] { (server["language.packs"]?.objects("language_packs") ?? []).compactMap { LanguagePack($0) } }

    /// The lists of the page: (added community packs, official ones).
    func languagePacks() -> (saved: [Value], official: [Value]) {
        func row(_ code: String, _ title: String, _ localized: String) -> Value {
            .record(["code": .string(code), "title": .string(title), "localized": .string(localized)])
        }
        let packs = cloudPacks
        guard !packs.isEmpty else {
            let bundled = Strings.available.map { code -> Value in
                let names = Self.languageNames[code] ?? (code, code)
                return row(code, names.title, names.localized)
            }
            let own = strings.pack.flatMap { $0.official ? nil : row($0.id, $0.name, $0.nativeName) }
            return (own.map { [$0] } ?? [], bundled)
        }
        var saved = packs.filter { !$0.official }
        if let own = strings.pack, !own.official, !saved.contains(where: { $0.id == own.id }) { saved.insert(own, at: 0) }
        return (saved.map { row($0.id, $0.name, $0.nativeName) }, packs.filter(\.official).map { row($0.id, $0.name, $0.nativeName) })
    }

    // MARK: Changing

    /// Settings ▸ Language picked a pack: downloaded, kept, and the interface is in it. Another choice meanwhile wins.
    public func changeLanguage(_ code: String) {
        guard code != strings.packId || !languageLoading.isEmpty else { return }
        languageLoading = code == strings.packId ? "" : code
        publish(Self.names)
        guard !languageLoading.isEmpty else { return }
        Task { @MainActor in
            do {
                let pack = try await download(code)
                guard languageLoading == code else { return }
                pack.save(in: packFolder)
                use(pack)
            } catch {
                guard languageLoading == code else { return }
                languageLoading = ""
                if Strings.available.contains(code) { use(nil, code) } else { onError?((error as? TDError)?.message ?? "\(error)"); publish(Self.names) }
            }
        }
    }

    private func use(_ pack: LanguagePack?, _ code: String? = nil) {
        languageLoading = ""
        if let pack { strings.use(pack) }
        followLanguage()
        onLanguage?(pack?.id ?? code ?? "en")
        publish()
    }

    /// The pack with its base's strings under it.
    private func download(_ code: String) async throws -> LanguagePack {
        chooseTarget()
        var info = cloudPacks.first { $0.id == code }
        if info == nil { info = LanguagePack(try await account.client.request(TDObject("getLanguagePackInfo", ["language_pack_id": code]))) }
        guard var pack = info else { throw TDError(code: 404, message: "LANG_CODE_NOT_SUPPORTED") }
        for id in [pack.base, code] where !id.isEmpty {
            pack.take(try await account.client.request(TDObject("getLanguagePackStrings", ["language_pack_id": id, "keys": [String]()])).objects("strings"))
        }
        guard !pack.strings.isEmpty else { throw TDError(code: 404, message: strings("ApplyLanguage.UnsufficientDataTitle")) }
        return pack
    }

    /// TDLib then tells of strings that change (updateLanguagePackStrings).
    public func followLanguage() {
        guard let pack = strings.pack else { return }
        chooseTarget()
        account.client.send(TDObject("setOption", ["name": "language_pack_id", "value": ["@type": "optionValueString", "value": pack.id]]))
    }

    func takeLanguage(_ update: TDObject) {
        guard update.string("localization_target") == "macos", var pack = strings.pack, update.string("language_pack_id") == pack.id else { return }
        let items = update.objects("strings")
        guard items.isEmpty else {
            let before = pack.strings
            pack.take(items)
            if pack.strings != before { pack.save(in: packFolder); use(pack) }
            return
        }
        Task { @MainActor in
            guard let fresh = try? await download(pack.id), strings.pack?.id == fresh.id, languageLoading.isEmpty, fresh.strings != pack.strings else { return }
            fresh.save(in: packFolder)
            use(fresh)
        }
    }

    func removeLanguage(_ code: String) {
        guard let old = server["language.packs"] else { return }
        func without() -> TDObject {
            var next = old
            next["language_packs"] = old.objects("language_packs").filter { $0.string("id") != code }.map(\.fields)
            return next
        }
        serverChange(TDObject("deleteLanguagePack", ["language_pack_id": code]), apply: { server["language.packs"] = without(); publish(Self.names) },
                     revert: { [weak self] in self?.server["language.packs"] = old; self?.publish(Self.names) }) { [weak self] sent in
            guard let self, sent else { return }
            LanguagePack.delete(code, in: self.packFolder)
            // The interface goes to the language the pack stood on.
            if self.strings.packId == code { self.changeLanguage(self.strings.pack?.language ?? "en") }
        }
    }

    // MARK: Links

    /// t.me/setlanguage/<id>: what the pack is, with Apply.
    public func previewLanguage(_ code: String) {
        chooseTarget()
        Task { @MainActor in
            do {
                let info = try await account.client.request(TDObject("getLanguagePackInfo", ["language_pack_id": code]))
                guard let pack = LanguagePack(info) else { return }
                if pack.id == strings.packId {
                    modals?.info(text: strings("ApplyLanguage.ChangeLanguageAlreadyActive").replacingOccurrences(of: "%@", with: "**\(pack.nativeName)**"))
                    return
                }
                guard pack.official || (info.int("total_string_count") ?? 0) > 0 else {
                    modals?.info(title: strings("ApplyLanguage.UnsufficientDataTitle"), text: strings("ApplyLanguage.UnsufficientDataText").replacingOccurrences(of: "%@", with: pack.name))
                    return
                }
                languageURLs[pack.id] = pack.url
                _ = modals?.open("settings.languagepreview", title: strings("ApplyLanguage.ChangeLanguageTitle"), state: [
                    "code": .string(pack.id), "name": .string(pack.name), "official": .bool(pack.official),
                    "totalStringCount": .int(Int(info.int("total_string_count") ?? 0)), "translatedStringCount": .int(Int(info.int("translated_string_count") ?? 0)),
                ], libraries: ["ui", "language"], implement: { [weak self] in self?.installLanguage($0) }) { _ in }
            } catch { onError?((error as? TDError)?.message ?? "\(error)") }
        }
    }

    /// The preview's Apply: a community pack joins the user's list.
    func applyLanguage(_ code: String) {
        if !cloudPacks.contains(where: { $0.id == code && $0.official }), code != strings.packId {
            account.client.send(TDObject("addCustomServerLanguagePack", ["language_pack_id": code])) { [weak self] _ in DispatchQueue.main.async { self?.readLanguages() } }
        }
        changeLanguage(code)
    }

    func openPlatform(_ code: String) {
        let url = languageURLs[code] ?? cloudPacks.first { $0.id == code }?.url ?? ""
        onOpenURL?(url.isEmpty ? "https://translations.telegram.org/\(code.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" : url)
    }
}

extension SettingsLibrary {
    /// The languages of Settings ▸ Language, by code, English and own name.
    public var packNames: [(code: String, title: String, native: String)] {
        let packs = languagePacks()
        return (packs.saved + packs.official).compactMap { pack in
            guard case let .record(pack) = pack, let code = pack["code"]?.asString else { return nil }
            return (code, pack["title"]?.asString ?? code, pack["localized"]?.asString ?? code)
        }
    }
}
