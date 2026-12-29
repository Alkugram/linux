import AlkuGramBase
import Foundation

final class AlkuGramCovers {
    static let key = "alkugram.hidden.coverPools"
    private let defaults: UserDefaults, store: AlkuGramSettingsStore
    private var last: [Int64: String] = [:]

    init(defaults: UserDefaults, store: AlkuGramSettingsStore) { (self.defaults, self.store) = (defaults, store) }

    func words(_ mood: AlkuGramCoverMood) -> [String] {
        let own = ((defaults.dictionary(forKey: Self.key) ?? [:])[mood.rawValue] as? [String] ?? []).map { AlkuGramHiddenCarrier.coverOnly($0) }.filter { !$0.isEmpty }
        return own.isEmpty ? mood.defaultWords : own
    }

    func cover(for text: String, peer: Int64) -> String {
        var pool = store.current.hiddenMatchCovers ? words(.of(text)) : AlkuGramCoverMood.allCases.flatMap(words)
        if let before = last[peer], pool.contains(where: { $0 != before }) { pool.removeAll { $0 == before } }
        let cover = pool.randomElement() ?? "ок"
        last[peer] = cover
        return cover
    }
}

enum AlkuGramCoverMood: String, CaseIterable {
    case question, laugh, agree, refuse, greeting, farewell, thanks, long, neutral

    var title: String {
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

    var defaultWords: [String] {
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

    static func of(_ text: String) -> AlkuGramCoverMood {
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
