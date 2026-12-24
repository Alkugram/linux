import Foundation
import TDClient

/// A language pack from Telegram (target "macos"), as the Mac downloads it, kept in `<config>/langpacks/<id>.json`.
public struct LanguagePack: Codable, Equatable {
    public var id: String
    /// The official pack a community one stands on ("" for official ones).
    public var base: String
    /// The language whose plural forms it uses.
    public var plural: String
    public var name: String
    public var nativeName: String
    public var url: String
    public var official: Bool
    public var strings: [String: String] = [:]

    public init?(_ info: TDObject?) {
        guard let info, let id = info.string("id"), !id.isEmpty else { return nil }
        self.id = id
        base = info.string("base_language_pack_id") ?? ""
        plural = info.string("plural_code") ?? ""
        name = info.string("name") ?? id
        nativeName = info.string("native_name") ?? id
        url = info.string("translation_url") ?? ""
        official = info.bool("is_official")
    }

    /// The language the interface is then in, as `Strings.language` ("pt" for "pt-br", the base's for a community pack).
    var language: String { Strings.code(base.isEmpty ? id : base) ?? "en" }

    static let forms = ["zero", "one", "two", "few", "many", "other"]

    /// Takes TDLib's `languagePackString`s: plural ones are kept by form, `key_few`; deleted ones go.
    mutating func take(_ items: [TDObject]) {
        for item in items {
            guard let key = item.string("key"), let value = item.object("value") else { continue }
            switch value.type {
            case "languagePackStringValueOrdinary": strings[key] = value.string("value")
            case "languagePackStringValuePluralized":
                for form in Self.forms {
                    let text = value.string(form + "_value") ?? ""
                    strings[key + "_" + form] = text.isEmpty ? nil : text
                }
            case "languagePackStringValueDeleted":
                strings[key] = nil
                for form in Self.forms { strings[key + "_" + form] = nil }
            default: break
            }
        }
    }

    // MARK: On disk

    static func file(_ id: String, in folder: URL) -> URL {
        let name = String(id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        return folder.appendingPathComponent("langpacks").appendingPathComponent(name + ".json")
    }

    public static func load(_ id: String, in folder: URL) -> LanguagePack? {
        guard let data = try? Data(contentsOf: file(id, in: folder)), let pack = try? JSONDecoder().decode(LanguagePack.self, from: data), pack.id == id else { return nil }
        return pack
    }

    func save(in folder: URL) {
        let file = Self.file(id, in: folder)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: file, options: .atomic)
    }

    static func delete(_ id: String, in folder: URL) { try? FileManager.default.removeItem(at: file(id, in: folder)) }
}
