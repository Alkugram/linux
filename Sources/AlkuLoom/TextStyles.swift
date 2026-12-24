import AlkuCore
import Foundation
import TDClient

/// Telegram's styles for rewriting texts (updateTextCompositionStyles): the official ones and those the user made or added.
public final class TextStyles {
    public struct Style: Equatable {
        public var id: String
        /// Nil: one of the built-in names, which the document translates.
        public var title: String?
        public var emoji: Int64
        public var isCustom = false, isOwn = false
        public var prompt = ""
        public var author: Int64 = 0

        init(id: String, title: String? = nil, emoji: Int64 = 0) { self.id = id; self.title = title; self.emoji = emoji }
        init?(_ td: TDObject) {
            guard let id = td.string("name"), !id.isEmpty else { return nil }
            self.init(id: id, title: td.string("title"), emoji: td.int("custom_emoji_id") ?? 0)
            isCustom = td.bool("is_custom"); isOwn = td.bool("is_creator")
            prompt = td.string("prompt") ?? ""
            author = td.int("creator_user_id") ?? 0
        }
    }

    let account: Account
    private var known: [Style] = []
    /// Styles made in this run come first, as on the Mac.
    private var made: [String] = []
    private var observers: [UUID: () -> Void] = [:]
    /// defaultTranslationStyles: until Telegram has told its own.
    static let standard = ["formal", "short", "savage", "biblical", "posh"].map { Style(id: $0) }

    public init(account: Account) { self.account = account }

    public func update(_ update: TDObject) {
        guard update.type == "updateTextCompositionStyles" else { return }
        known = update.objects("styles").compactMap(Style.init)
        for observer in observers.values { observer() }
    }

    func observe(_ body: @escaping () -> Void) -> () -> Void {
        let id = UUID()
        observers[id] = body
        return { [weak self] in self?.observers[id] = nil }
    }

    var all: [Style] {
        guard !known.isEmpty else { return Self.standard }
        return made.compactMap { id in known.first { $0.id == id } } + known.filter { !made.contains($0.id) }
    }
    /// What a translation can be toned with: the official ones.
    var official: [Style] { known.contains { !$0.isCustom } ? known.filter { !$0.isCustom } : Self.standard }
    func style(_ id: String) -> Style? { all.first { $0.id == id } }

    private func limit(_ name: String, _ standard: Int) -> Int { (account.store.options["text_composition_style_" + name] as? NSNumber)?.intValue ?? standard }
    var titleMax: Int { limit("title_length_max", 12) }
    var promptMax: Int { limit("prompt_length_max", 1024) }
    /// How many custom styles the user may keep.
    var savedMax: Int { (account.store.options["added_text_composition_style_count_max"] as? NSNumber)?.intValue ?? 5 }

    enum Failure { case savedLimit, other }

    /// createTextCompositionStyle, or editTextCompositionStyle for `id`.
    func save(_ id: String?, title: String, emoji: Int64, prompt: String, showsAuthor: Bool, done: @escaping (Failure?) -> Void) {
        var fields: [String: Any] = ["title": title, "custom_emoji_id": String(emoji), "prompt": prompt, "show_creator": showsAuthor]
        if let id { fields["name"] = id } else if all.filter(\.isCustom).count >= savedMax { return done(.savedLimit) }
        account.client.send(TDObject(id == nil ? "createTextCompositionStyle" : "editTextCompositionStyle", fields)) { [weak self] answer in
            guard let self, answer.type == "textCompositionStyle", let style = Style(answer) else {
                return done(answer.string("message") == "TONES_SAVED_TOO_MANY" ? .savedLimit : .other)
            }
            if id == nil { self.made.insert(style.id, at: 0) }
            // The update with the whole list follows; until then the style is here already.
            if let index = self.known.firstIndex(where: { $0.id == style.id }) { self.known[index] = style } else { self.known.append(style) }
            for observer in self.observers.values { observer() }
            done(nil)
        }
    }

    /// For everyone (one's own), or only out of the user's list.
    func delete(_ id: String, forAll: Bool) {
        guard let style = style(id), style.isCustom else { return }
        account.client.send(TDObject(forAll && style.isOwn ? "deleteTextCompositionStyle" : "removeTextCompositionStyle", ["name": id]))
        known.removeAll { $0.id == id }
        for observer in observers.values { observer() }
    }
}
