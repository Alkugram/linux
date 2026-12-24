import AlkuCore
import Foundation

/// What everyone else sees instead of a hidden text (AlkuGramHidden.CoverMood on the Mac, words and guesses unchanged): the
/// words are chosen by what the hidden text roughly is, so that the cover fits the conversation a little.
public enum HiddenCoverMood: String, CaseIterable {
    case question, laugh, agree, refuse, greeting, farewell, thanks, long, neutral

    public var title: String {
        switch self {
        case .question: return alkuL("На вопрос", "Question")
        case .laugh: return alkuL("На смешное", "Something funny")
        case .agree: return alkuL("Согласие", "Agreeing")
        case .refuse: return alkuL("Отказ", "Refusing")
        case .greeting: return alkuL("Приветствие", "Greeting")
        case .farewell: return alkuL("Прощание", "Goodbye")
        case .thanks: return alkuL("Благодарность", "Thanks")
        case .long: return alkuL("Длинный текст", "Long text")
        case .neutral: return alkuL("Остальное", "Everything else")
        }
    }

    public var defaultWords: [String] {
        let words: String
        switch self {
        case .question: words = alkuL("хм|🤔|не знаю|сейчас гляну|а что?|дай подумать", "hmm|🤔|not sure|let me check|why?|let me think")
        case .laugh: words = alkuL("😂|ахах|🤣|ну ты даёшь|смешно", "😂|haha|🤣|lol|funny")
        case .agree: words = alkuL("👍|ок|да|ага|договорились|хорошо", "👍|ok|yes|yeah|deal|sure")
        case .refuse: words = alkuL("не|неа|не сейчас|посмотрим|потом", "no|nah|not now|we'll see|later")
        case .greeting: words = alkuL("привет|хай|👋|здарова|приветик", "hi|hey|👋|hello|yo")
        case .farewell: words = alkuL("пока|до связи|👋|спокойной|давай", "bye|talk later|👋|night|see ya")
        case .thanks: words = alkuL("спасибо|🙏|благодарю|спс", "thanks|🙏|thank you|thx")
        case .long: words = alkuL("потом расскажу|долго объяснять|понял|ладно", "tell you later|long story|got it|alright")
        case .neutral: words = alkuL("ок|понял|ладно|норм|ага|хорошо", "ok|got it|alright|fine|yeah|sure")
        }
        return words.components(separatedBy: "|")
    }

    /// A rough guess from keywords in both Russian and English; anything unrecognised is `.neutral`.
    public static func of(_ text: String) -> HiddenCoverMood {
        let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = lower.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        let first = words.first ?? ""
        let firstTwo = words.prefix(2).joined(separator: " ")
        func starts(_ list: [String]) -> Bool {
            return list.contains(where: { $0.contains(" ") ? firstTwo == $0 : first == $0 || (first.hasPrefix($0) && $0.count >= 6) })
        }
        func has(_ list: [String]) -> Bool {
            return list.contains(where: { lower.contains($0) })
        }
        if starts(["привет", "приветик", "здравствуй", "здравствуйте", "здарова", "здорово", "хай", "салют", "добрый день", "добрый вечер", "доброе утро", "hi", "hello", "hey", "yo", "good morning", "good evening"]) || has(["你好", "您好", "مرحبا", "أهلا", "السلام"]) {
            return .greeting
        }
        if has(["спокойной ночи", "до завтра", "до встречи", "до связи", "good night", "see you", "goodbye", "再见", "晚安", "مع السلامة", "إلى اللقاء"]) || starts(["пока", "споки", "bye"]) {
            return .farewell
        }
        if has(["спасиб", "благодар", "thank", "thx", "谢谢", "感谢", "شكرا"]) || starts(["спс"]) {
            return .thanks
        }
        // Short slang only as whole words: "ору" is inside "которую", "ржу" inside "держу", "lol" inside "lollipop".
        if has(["😂", "🤣", "😆", "😹", "ахах", "хаха", "аха-ха", "哈哈", "هههه"]) || words.contains(where: { ["lol", "lmao", "ржу", "ору", "ржака", "орнул", "угар"].contains($0) }) {
            return .laugh
        }
        if lower.contains("?") || lower.contains("？") || lower.contains("؟") || lower.contains("吗") || starts(["кто", "что", "чё", "че", "где", "когда", "почему", "зачем", "как", "сколько", "какой", "какая", "какое", "какие", "чей", "куда", "откуда", "можно", "who", "what", "where", "when", "why", "how", "can", "could", "would", "should", "do", "does", "did", "is", "are"]) {
            return .question
        }
        if starts(["нет", "неа", "no", "nope", "nah"]) || has(["не могу", "не буду", "не хочу", "не получится", "can't", "cannot", "won't", "不行", "不要", "لا أريد", "لن"]) {
            return .refuse
        }
        if starts(["да", "ок", "окей", "ага", "угу", "конечно", "согласен", "согласна", "давай", "го", "хорошо", "yes", "yeah", "yep", "ok", "okay", "sure", "deal"]) || has(["👍", "👌", "好的", "可以", "نعم", "حاضر"]) {
            return .agree
        }
        if text.count > 160 {
            return .long
        }
        return .neutral
    }
}

/// The words the user chose, and which one comes next.
@MainActor final class HiddenCovers {
    static let key = "alkugram.hidden.coverPools"
    private let settings: LocalSettings
    private var last: [Int64: String] = [:]
    init(_ settings: LocalSettings) { self.settings = settings }

    private var pools: [String: [String]] { settings.value(Self.key) as? [String: [String]] ?? [:] }

    func words(_ mood: HiddenCoverMood) -> [String] {
        let own = pools[mood.rawValue]?.filter { !$0.isEmpty } ?? []
        return own.isEmpty ? mood.defaultWords : own
    }

    /// An empty list brings the default words back.
    func set(_ mood: HiddenCoverMood, _ words: [String]) {
        // A cover must not end with what the hidden text is written in, nor be a page long.
        let words = words.map { String(HiddenCarrier.coverOnly($0).trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)) }.filter { !$0.isEmpty }
        var pools = pools
        pools[mood.rawValue] = words.isEmpty ? nil : words
        settings.set(Self.key, pools)
    }
    func reset() { settings.set(Self.key, nil) }

    /// A cover for a text, never the one that went to the chat just before (unless there is only one).
    func cover(for text: String, chat: Int64) -> String {
        var pool = AlkuGramSwitch.hiddenMatchCovers.isOn(in: settings) ? words(.of(text)) : HiddenCoverMood.allCases.flatMap(words)
        if let before = last[chat], pool.contains(where: { $0 != before }) { pool.removeAll { $0 == before } }
        let cover = pool.randomElement() ?? "ок"
        last[chat] = cover
        return cover
    }
}
