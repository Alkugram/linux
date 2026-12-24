import Foundation

/// The languages Telegram translates between (Telegram for macOS's Translate.codes), and a guess of what language a
/// text is in. The Mac asks NLLanguageRecognizer, which Linux does not have: `detect` goes by the alphabet, by letters
/// only one language has, and by each language's commonest words.
public struct Language: Equatable {
    public let name: String
    public let codes: [String]
    init(_ name: String, _ codes: [String]) {
        self.name = name
        self.codes = codes
    }
    public var code: String { codes[0] }
    /// "Translate.Language.Chinese_Simplified".
    public var key: String { "Translate.Language." + name.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "_") }

    public static let all: [Language] = [
        Language("Afrikaans", ["af"]),
        Language("Albanian", ["sq"]),
        Language("Amharic", ["am"]),
        Language("Arabic", ["ar"]),
        Language("Armenian", ["hy"]),
        Language("Azerbaijani", ["az"]),
        Language("Basque", ["eu"]),
        Language("Belarusian", ["be"]),
        Language("Bengali", ["bn"]),
        Language("Bosnian", ["bs"]),
        Language("Bulgarian", ["bg"]),
        Language("Catalan", ["ca"]),
        Language("Cebuano", ["ceb"]),
        Language("Chinese (Simplified)", ["zh-CN", "zh"]),
        Language("Chinese (Traditional)", ["zh-TW"]),
        Language("Corsican", ["co"]),
        Language("Croatian", ["hr"]),
        Language("Czech", ["cs"]),
        Language("Danish", ["da"]),
        Language("Dutch", ["nl"]),
        Language("English", ["en"]),
        Language("Esperanto", ["eo"]),
        Language("Estonian", ["et"]),
        Language("Finnish", ["fi"]),
        Language("French", ["fr"]),
        Language("Frisian", ["fy"]),
        Language("Galician", ["gl"]),
        Language("Georgian", ["ka"]),
        Language("German", ["de"]),
        Language("Greek", ["el"]),
        Language("Gujarati", ["gu"]),
        Language("Haitian Creole", ["ht"]),
        Language("Hausa", ["ha"]),
        Language("Hawaiian", ["haw"]),
        Language("Hebrew", ["he", "iw"]),
        Language("Hindi", ["hi"]),
        Language("Hmong", ["hmn"]),
        Language("Hungarian", ["hu"]),
        Language("Icelandic", ["is"]),
        Language("Igbo", ["ig"]),
        Language("Indonesian", ["id"]),
        Language("Irish", ["ga"]),
        Language("Italian", ["it"]),
        Language("Japanese", ["ja"]),
        Language("Javanese", ["jv"]),
        Language("Kannada", ["kn"]),
        Language("Kazakh", ["kk"]),
        Language("Khmer", ["km"]),
        Language("Kinyarwanda", ["rw"]),
        Language("Korean", ["ko"]),
        Language("Kurdish", ["ku"]),
        Language("Kyrgyz", ["ky"]),
        Language("Lao", ["lo"]),
        Language("Latvian", ["lv"]),
        Language("Lithuanian", ["lt"]),
        Language("Luxembourgish", ["lb"]),
        Language("Macedonian", ["mk"]),
        Language("Malagasy", ["mg"]),
        Language("Malay", ["ms"]),
        Language("Malayalam", ["ml"]),
        Language("Maltese", ["mt"]),
        Language("Maori", ["mi"]),
        Language("Marathi", ["mr"]),
        Language("Mongolian", ["mn"]),
        Language("Myanmar (Burmese)", ["my"]),
        Language("Nepali", ["ne"]),
        Language("Norwegian", ["no"]),
        Language("Nyanja (Chichewa)", ["ny"]),
        Language("Odia (Oriya)", ["or"]),
        Language("Pashto", ["ps"]),
        Language("Persian", ["fa"]),
        Language("Polish", ["pl"]),
        Language("Portuguese (Portugal, Brazil)", ["pt"]),
        Language("Punjabi", ["pa"]),
        Language("Romanian", ["ro"]),
        Language("Russian", ["ru"]),
        Language("Samoan", ["sm"]),
        Language("Scots Gaelic", ["gd"]),
        Language("Serbian", ["sr"]),
        Language("Sesotho", ["st"]),
        Language("Shona", ["sn"]),
        Language("Sindhi", ["sd"]),
        Language("Sinhala (Sinhalese)", ["si"]),
        Language("Slovak", ["sk"]),
        Language("Slovenian", ["sl"]),
        Language("Somali", ["so"]),
        Language("Spanish", ["es"]),
        Language("Sundanese", ["su"]),
        Language("Swahili", ["sw"]),
        Language("Swedish", ["sv"]),
        Language("Tagalog (Filipino)", ["tl"]),
        Language("Tajik", ["tg"]),
        Language("Tamil", ["ta"]),
        Language("Tatar", ["tt"]),
        Language("Telugu", ["te"]),
        Language("Thai", ["th"]),
        Language("Turkish", ["tr"]),
        Language("Turkmen", ["tk"]),
        Language("Ukrainian", ["uk"]),
        Language("Urdu", ["ur"]),
        Language("Uyghur", ["ug"]),
        Language("Uzbek", ["uz"]),
        Language("Vietnamese", ["vi"]),
        Language("Welsh", ["cy"]),
        Language("Xhosa", ["xh"]),
        Language("Yiddish", ["yi"]),
        Language("Yoruba", ["yo"]),
        Language("Zulu", ["zu"]),
    ]

    /// "pt-BR" → "pt", "nb" → "no"; codes of the list stay.
    public static func normalize(_ code: String) -> String {
        if all.contains(where: { $0.codes.contains(code) }) { return code }
        let base = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? code
        return base == "nb" ? "no" : base
    }

    public static func find(_ code: String) -> Language? {
        let code = normalize(code)
        return all.first { $0.codes.contains(code) }
    }

    /// Whether two codes name one language ("zh" and "zh-CN").
    public static func same(_ a: String, _ b: String) -> Bool {
        let a = normalize(a), b = normalize(b)
        return a == b || find(a).map { $0.codes.contains(b) } ?? false
    }

    // MARK: - Detection

    /// Alphabets of one language (or, for Arabic, Devanagari and Han, of the commonest one).
    private static let scripts: [(ClosedRange<UInt32>, String)] = [
        (0x0370...0x03FF, "el"), (0x0530...0x058F, "hy"), (0x0590...0x05FF, "he"), (0x0600...0x06FF, "ar"), (0x0900...0x097F, "hi"),
        (0x0980...0x09FF, "bn"), (0x0A00...0x0A7F, "pa"), (0x0A80...0x0AFF, "gu"), (0x0B80...0x0BFF, "ta"), (0x0C00...0x0C7F, "te"),
        (0x0C80...0x0CFF, "kn"), (0x0D00...0x0D7F, "ml"), (0x0D80...0x0DFF, "si"), (0x0E00...0x0E7F, "th"), (0x0E80...0x0EFF, "lo"),
        (0x1000...0x109F, "my"), (0x10A0...0x10FF, "ka"), (0x1200...0x137F, "am"), (0x1780...0x17FF, "km"),
        (0x3040...0x30FF, "ja"), (0xAC00...0xD7AF, "ko"), (0x4E00...0x9FFF, "zh"),
    ]

    private static let words: [String: Set<String>] = {
        let lists: [String: String] = [
            "en": "the and is are you to of in it that this for with have was not on at be we they what will can your from but or if do my",
            "de": "der die das und ist nicht ich du sie wir ein eine zu mit auf für den von es auch wie aber oder dem im sich hat war noch wird",
            "fr": "le la les et est pas je tu vous nous un une des du que qui dans pour sur avec ce il elle mais ou au sont été cette plus",
            "es": "el los las y es no que de en un una por para con se del lo como más pero está son muy hay ya este esta qué también",
            "pt": "o os as e é não que de em um uma por para com se do da no na mais mas está são muito você também isso foi",
            "it": "il lo gli e è non che di in un una per con si del della sono come più ma questo questa anche ho hai nel alla",
            "nl": "de het een en is niet ik je van dat op te zijn met voor er maar ook aan wij jullie wat hebben deze naar bij",
            "pl": "i w nie na się to jest że do z jak o ale co tak po czy jestem dla od już przez będzie tylko mnie",
            "tr": "ve bir bu için ile de da değil ben sen ne çok var mı daha gibi ama olarak o kadar her şey evet",
            "cs": "a je se na to že v ne jsem jsi jak ale co pro tak by s do už jen není jsou který",
            "sk": "a je sa na to že v nie som si ako ale čo pre tak by s do už len nie sú ktorý",
            "ro": "și este nu un o în la cu de pe care să mai din ce sunt pentru dar am ai fost acest",
            "hu": "a az és nem hogy egy van is ez de csak meg mint már lesz volt nagyon igen még kell",
            "sv": "och är att det inte jag du en ett på som för med av har vi men kan om till den var",
            "no": "og er det ikke jeg du en et på som for med av har vi men kan om til den var hva",
            "da": "og er det ikke jeg du en et på som for med af har vi men kan om til den var hvad",
            "fi": "ja on ei se että en olen mutta tämä hän niin kun ovat oli myös vain mitä kuin joka sitten",
            "id": "yang dan di ini itu tidak saya anda dengan untuk ada akan dari ke bisa sudah juga kami apa atau",
            "vi": "và là của không có một được cho người này tôi bạn các trong với đã để những cũng",
            "uz": "va bu uchun bilan emas men siz bir ham lekin qanday kerak bor edi yo'q",
            "ru": "и в не на что я с это как а по но он она мы вы для из у за так же бы все от есть уже или только если",
            "uk": "і в не на що я з це як а по але він вона ми ви для та у за так же би все від є вже або тільки якщо",
            "be": "і ў не на што я з гэта як а па але ён яна мы вы для у за так жа ўсё ад ёсць ужо",
            "bg": "и в не на че аз с това как а по но той тя ние вие за от у така са все е вече или само ако ще да",
            "sr": "и у не на да ја са то као а по али он она ми ви за од је све су већ или само ако ће се",
            "kk": "және бұл үшін мен емес бір бар да де сен біз не қалай керек болды",
        ]
        return lists.mapValues { Set($0.split(separator: " ").map(String.init)) }
    }()

    /// Letters that settle it for one language among those sharing the alphabet.
    private static let letters: [(Set<Character>, String)] = [
        (["ў"], "be"), (["ї", "є", "ґ"], "uk"), (["ђ", "ћ", "џ", "ј", "љ", "њ"], "sr"), (["қ", "ғ", "ұ", "ә"], "kk"), (["ө", "ү"], "ky"), (["ҷ", "ӣ", "ӯ"], "tg"),
        (["ß"], "de"), (["ñ", "¿", "¡"], "es"), (["ł", "ż", "ź", "ś", "ą", "ę", "ć"], "pl"), (["ğ", "ı", "ş"], "tr"), (["ř", "ě", "ů"], "cs"),
        (["ľ", "ĺ", "ŕ"], "sk"), (["ț", "ș", "ă"], "ro"), (["ő", "ű"], "hu"), (["ã", "õ"], "pt"), (["ơ", "ư", "đ", "ạ", "ế", "ộ"], "vi"), (["ы", "э", "ё"], "ru"),
    ]

    /// The language of a text, or nil when it is too short or says too little.
    public static func detect(_ text: String) -> String? {
        var counts: [String: Int] = [:], latin = 0, cyrillic = 0, total = 0, persian = false, urdu = false
        let lower = text.prefix(512).lowercased()
        for scalar in lower.unicodeScalars where scalar.properties.isAlphabetic {
            total += 1
            switch scalar.value {
            case 0x41...0x24F, 0x1E00...0x1EFF: latin += 1
            case 0x0400...0x052F: cyrillic += 1
            default:
                if let script = scripts.first(where: { $0.0.contains(scalar.value) }) { counts[script.1, default: 0] += 1 }
                if [0x067E, 0x0686, 0x0698, 0x06AF].contains(scalar.value) { persian = true }
                if [0x0679, 0x0688, 0x0691, 0x06BA, 0x06D2].contains(scalar.value) { urdu = true }
            }
        }
        guard total >= 2 else { return nil }
        // Kana among Han: Japanese.
        if let kana = counts["ja"], kana * 5 > total { return "ja" }
        if let (code, count) = counts.max(by: { $0.value < $1.value }), count * 2 > total {
            return code == "ar" ? (urdu ? "ur" : persian ? "fa" : "ar") : code
        }
        let isLatin = latin * 2 > total
        guard isLatin || cyrillic * 2 > total else { return nil }
        var scores: [String: Double] = [:]
        let tokens = lower.split { !$0.isLetter && $0 != "'" }.map(String.init)
        for (code, list) in words {
            let hits = tokens.reduce(0) { $0 + (list.contains($1) ? 1 : 0) }
            if hits > 0 { scores[code] = Double(hits) }
        }
        for (set, code) in letters {
            let hits = lower.reduce(0) { $0 + (set.contains($1) ? 1 : 0) }
            if hits > 0 { scores[code, default: 0] += Double(min(hits, 6)) * 1.5 }
        }
        let cyrillicCodes: Set<String> = ["ru", "uk", "be", "bg", "sr", "kk", "ky", "tg"]
        scores = scores.filter { cyrillicCodes.contains($0.key) != isLatin }
        let ranked = scores.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
        // A Cyrillic text without telling letters or words: Russian is by far the likeliest.
        guard let best = ranked.first else { return !isLatin && total >= 8 ? "ru" : nil }
        // Two languages alike: not sure.
        if ranked.count > 1, best.value - ranked[1].value < 0.5 { return !isLatin && ranked.prefix(2).contains { $0.key == "ru" } ? "ru" : nil }
        if best.value < 2, tokens.count > 6 { return nil }
        return best.key
    }
}
