import Foundation

/// A static check of a plugin's source before it is installed, the iPhone's AlkuGramPluginScanner: it reads the code, never runs
/// it, and looks for what a harmful plugin needs. Heuristics only: a clean report is no guarantee, a warning no verdict.
/// (What a plugin can really do is decided by PluginPermission and the cage, not here.)
public struct PluginScan {
    public enum Level: Int, Comparable {
        case clean, notice, caution, danger
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Finding: Equatable {
        public var level: Level
        public var title: String
        public var detail: String
    }

    public var findings: [Finding] = []
    /// Hosts the code names in URLs.
    public var hosts: [String]
    public var level: Level { findings.map(\.level).max() ?? .clean }

    /// A text in Russian and in English.
    private struct Said {
        var ru: String, en: String
        init(_ ru: String, _ en: String) { self.ru = ru; self.en = en }
    }

    private struct Rule {
        var level: Level
        /// Case-insensitive, run on the source with comments stripped.
        var pattern: String
        var title: Said
        var detail: Said
    }

    public init(source: String, isPython: Bool, author: String, russian: Bool) {
        func said(_ ru: String, _ en: String) -> String { russian ? ru : en }
        let code = isPython ? source : Self.strippingJavaScriptComments(source)
        var seen = Set<String>()
        for rule in Self.accountRules + Self.commonRules + (isPython ? Self.pythonRules : Self.javaScriptRules) where !seen.contains(rule.title.en) {
            guard let match = Self.firstMatch(rule.pattern, in: code) else { continue }
            seen.insert(rule.title.en)
            var detail = said(rule.detail.ru, rule.detail.en)
            if rule.level >= .caution {
                let snippet = PluginInfo.shown(match, limit: 60)
                detail += (detail.isEmpty ? "" : " ") + "«\(snippet)»"
            }
            findings.append(.init(level: rule.level, title: said(rule.title.ru, rule.title.en), detail: detail))
        }
        hosts = Self.hosts(in: code)
        let permissions = Set(PluginPermission.asked(by: source, isPython: isPython))
        if !permissions.isDisjoint(with: [.incoming, .outgoing, .composer, .menu]), permissions.contains(.network), !hosts.isEmpty {
            let named = hosts.prefix(4).joined(separator: ", ")
            findings.append(.init(level: .caution, title: said("Видит ваши сообщения и ходит в сеть", "Sees your messages and uses the network"),
                                  detail: said("Плагин читает отправляемые или входящие сообщения и обращается к: \(named). Убедитесь, что доверяете этим серверам.",
                                               "The plugin reads sent or incoming messages and connects to: \(named). Make sure you trust these servers.")))
        }
        let longest = code.split(separator: "\n").map(\.count).max() ?? 0
        if longest > 2000 {
            findings.append(.init(level: .caution, title: said("Сжатый (минифицированный) код", "Minified code"),
                                  detail: said("Строка длиной \(longest) символов: такой код нельзя прочитать и проверить.", "A line of \(longest) characters: code like this can't be read or checked.")))
        }
        if author.isEmpty { findings.append(.init(level: .notice, title: said("Автор не указан", "No author given"), detail: "")) }
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range, in: text) else { return nil }
        return String(text[range])
    }

    /// Telegram methods that act on the account itself; JS (`"account.getPassword"`) and Python (`TL_account_getPassword`)
    /// spellings both match.
    private static let accountRules: [Rule] = [
        Rule(level: .danger, pattern: #"account[._]deleteAccount"#, title: .init("Удаление аккаунта", "Deletes the account"), detail: .init("Код вызывает account.deleteAccount: аккаунт можно удалить безвозвратно.", "The code calls account.deleteAccount, which deletes the account for good.")),
        Rule(level: .danger, pattern: #"auth[._](exportAuthorization|exportLoginToken|importLoginToken|acceptLoginToken|importAuthorization|bindTempAuthKey)"#, title: .init("Вход в аккаунт с другого устройства", "Signs the account in elsewhere"), detail: .init("Код создаёт или подтверждает вход в ваш аккаунт: так угоняют аккаунты.", "The code creates or confirms a sign-in to your account, the usual way accounts are stolen.")),
        Rule(level: .danger, pattern: #"account[._](getPassword|updatePasswordSettings|getPasswordSettings|confirmPasswordEmail|resetPassword)|auth[._](checkPassword|recoverPassword|requestPasswordRecovery)"#, title: .init("Пароль двухэтапной проверки", "Two-step verification password"), detail: .init("Код читает или меняет облачный пароль.", "The code reads or changes the cloud password.")),
        Rule(level: .danger, pattern: #"account[._](resetAuthorization|resetWebAuthorization|resetWebAuthorizations|setAuthorizationTTL|changeAuthorizationSettings)|auth[._](resetAuthorizations|logOut)"#, title: .init("Управление сеансами", "Manages sessions"), detail: .init("Код завершает сеансы или меняет их настройки: можно выкинуть вас со всех устройств.", "The code ends sessions or changes their settings and can sign you out everywhere.")),
        Rule(level: .caution, pattern: #"account[._](getAuthorizations|getWebAuthorizations)"#, title: .init("Список ваших сеансов", "Reads your sessions"), detail: .init("Код получает список устройств, на которых открыт аккаунт.", "The code reads the list of devices where the account is signed in.")),
        Rule(level: .danger, pattern: #"account[._](changePhone|sendChangePhoneCode|sendVerifyPhoneCode|verifyPhone|sendVerifyEmailCode|verifyEmail)|auth[._](sendCode|signIn|signUp|resendCode)"#, title: .init("Номер телефона или почта входа", "Phone number or sign-in email"), detail: .init("Код меняет номер или почту аккаунта или запрашивает коды входа.", "The code changes the account's phone or email or requests sign-in codes.")),
        Rule(level: .danger, pattern: #"payments[._](sendPaymentForm|sendStarsForm|transferStarGift|convertStarGift|sendStarGift|getPaymentForm|upgradeStarGift)"#, title: .init("Платежи, звёзды и подарки", "Payments, Stars and gifts"), detail: .init("Код может тратить звёзды, передавать подарки или оплачивать.", "The code can spend Stars, transfer gifts or pay.")),
        Rule(level: .danger, pattern: #"channels[._](deleteChannel|editCreator)|messages[._]deleteChat\b|channels[._]deleteHistory"#, title: .init("Удаление чатов или передача владения", "Deletes chats or transfers ownership"), detail: .init("Код удаляет каналы/группы или передаёт права владельца.", "The code deletes channels or groups or transfers ownership.")),
        Rule(level: .caution, pattern: #"messages[._](deleteHistory|deleteMessages)|channels[._]deleteMessages"#, title: .init("Удаление сообщений", "Deletes messages"), detail: .init("Код удаляет сообщения или историю чатов.", "The code deletes messages or chat history.")),
        Rule(level: .caution, pattern: #"contacts[._](getContacts|exportContactToken|importContacts|getSaved)|account[._]getContactSignUpNotification"#, title: .init("Ваши контакты", "Your contacts"), detail: .init("Код читает или загружает список контактов.", "The code reads or uploads the contact list.")),
        Rule(level: .caution, pattern: #"messages[._]forwardMessages"#, title: .init("Пересылка сообщений", "Forwards messages"), detail: .init("Код пересылает сообщения: проверьте, куда.", "The code forwards messages; check where to.")),
        Rule(level: .caution, pattern: #"account[._](setPrivacy|updateProfile|updateUsername|setGlobalPrivacySettings|setContentSettings)|photos[._](uploadProfilePhoto|deletePhotos)"#, title: .init("Профиль и приватность", "Profile and privacy"), detail: .init("Код меняет ваш профиль или настройки приватности.", "The code changes your profile or privacy settings.")),
        Rule(level: .caution, pattern: #"channels[._](joinChannel|leaveChannel|inviteToChannel|editAdmin)|messages[._](importChatInvite|addChatUser|editChatAdmin)"#, title: .init("Вступление в чаты и права", "Joins chats, changes rights"), detail: .init("Код вступает в каналы/группы, приглашает людей или выдаёт права.", "The code joins channels or groups, invites people or grants rights.")),
        Rule(level: .caution, pattern: #"messages[._](getDialogs|getHistory|search)\b|messages[._]searchGlobal"#, title: .init("Чтение переписки", "Reads chat history"), detail: .init("Код читает списки чатов или историю сообщений.", "The code reads chat lists or message history.")),
        Rule(level: .caution, pattern: #"messages[._](startBot|requestWebView|requestAppWebView|requestSimpleWebView)"#, title: .init("Боты и мини-приложения", "Bots and mini apps"), detail: .init("Код запускает ботов или мини-приложения от вашего имени.", "The code starts bots or mini apps on your behalf."))
    ]

    /// Ways to hide code or send data out, shared by JS and Python.
    private static let commonRules: [Rule] = [
        Rule(level: .danger, pattern: #"\b\d{8,10}:[A-Za-z0-9_-]{35}\b"#, title: .init("Токен Telegram-бота в коде", "Telegram bot token in the code"), detail: .init("Так данные обычно отправляют в бот автора.", "That is how data is usually sent to the author's bot.")),
        Rule(level: .danger, pattern: #"discord(app)?\.com/api/webhooks|webhook\.site|requestbin|pipedream\.net|ngrok(-free)?\.(io|app)|hookbin|beeceptor|interact\.sh|burpcollaborator"#, title: .init("Отправка данных на перехватчик", "Sends data to a capture service"), detail: .init("В коде адрес сервиса для сбора запросов (вебхук, ngrok и подобные).", "The code names a request-capture service (webhook, ngrok and the like).")),
        Rule(level: .danger, pattern: #"api\.telegram\.org/bot"#, title: .init("Отправка через Bot API", "Sends through the Bot API"), detail: .init("Код обращается к Bot API напрямую: так данные уходят в чужой бот.", "The code calls the Bot API directly, which sends data to someone else's bot.")),
        Rule(level: .caution, pattern: #"https?://\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}"#, title: .init("Сервер по IP-адресу", "Server by IP address"), detail: .init("Код ходит на сервер без домена.", "The code connects to a server with no domain name.")),
        Rule(level: .caution, pattern: #"pastebin\.com|paste\.ee|hastebin|transfer\.sh|file\.io|anonfiles|gist\.githubusercontent"#, title: .init("Загрузка кода или файлов извне", "Loads code or files from outside"), detail: .init("Код обращается к файлообменнику или pastebin: настоящий код может прийти позже.", "The code reaches a file or paste host; the real code may arrive later.")),
        Rule(level: .caution, pattern: #"[A-Za-z0-9+/]{300,}={0,2}"#, title: .init("Длинный закодированный блок", "Long encoded blob"), detail: .init("В коде большой base64-подобный блок: так прячут содержимое.", "The code holds a large base64-like blob, a way to hide content.")),
        Rule(level: .caution, pattern: #"(\\x[0-9a-fA-F]{2}){20,}|(\\u[0-9a-fA-F]{4}){20,}"#, title: .init("Зашифрованные строки", "Escaped strings"), detail: .init("Длинные строки из \\x/\\u-кодов скрывают текст.", "Long runs of \\x/\\u escapes hide the text."))
    ]

    private static let javaScriptRules: [Rule] = [
        Rule(level: .danger, pattern: #"\beval\s*\(|new\s+Function\s*\(|\bFunction\s*\(\s*['"`]"#, title: .init("Выполнение скрытого кода", "Runs hidden code"), detail: .init("eval / new Function выполняют код, которого нет в файле.", "eval / new Function run code that is not in the file.")),
        Rule(level: .caution, pattern: #"\batob\s*\(|String\.fromCharCode\s*\((\s*\d+\s*,){8,}"#, title: .init("Раскодирование строк", "Decodes strings"), detail: .init("atob / fromCharCode собирают текст, который в коде не виден.", "atob / fromCharCode build text that the code doesn't show.")),
        Rule(level: .caution, pattern: #"sendMessage\s*\(\s*-?\d{5,}"#, title: .init("Отправка в заданный чат", "Sends to a fixed chat"), detail: .init("Код отправляет сообщения в чат с зашитым номером, а не в текущий.", "The code sends messages to a hard-coded chat, not the one you're in.")),
        Rule(level: .notice, pattern: #"\bfetch\s*\("#, title: .init("Доступ в интернет", "Internet access"), detail: .init("Плагин делает запросы в сеть.", "The plugin makes network requests.")),
        Rule(level: .notice, pattern: #"sendRequest\s*\("#, title: .init("Методы Telegram от вашего имени", "Telegram methods as you"), detail: .init("", "")),
        Rule(level: .caution, pattern: #"sendTrack\s*\([^)]*peer\s*:\s*-?\d{5,}"#, title: .init("Отправка трека в заданный чат", "Sends tracks to a fixed chat"), detail: .init("Код отправляет музыку в чат с зашитым номером, без выбора чата.", "The code sends music to a hard-coded chat without asking which one.")),
        Rule(level: .notice, pattern: #"openAuth\s*\("#, title: .init("Вход в сторонний сервис", "Signs in to another service"), detail: .init("Плагин открывает страницу входа внешнего сервиса. Пароль вводите только на сайте самого сервиса.", "The plugin opens another service's sign-in page. Enter your password only on that service's own site.")),
        Rule(level: .notice, pattern: #"registerProvider\s*\("#, title: .init("Музыкальный сервис", "Music service"), detail: .init("Плагин добавляет поиск и прослушивание музыки из внешнего сервиса.", "The plugin adds search and listening from an outside music service."))
    ]

    private static let pythonRules: [Rule] = [
        Rule(level: .danger, pattern: #"\b(exec|eval|compile)\s*\(|__import__\s*\(|\bmarshal\b|\bpickle\b|importlib"#, title: .init("Выполнение скрытого кода", "Runs hidden code"), detail: .init("exec / eval / __import__ / marshal выполняют код, которого нет в файле.", "exec / eval / __import__ / marshal run code that is not in the file.")),
        Rule(level: .danger, pattern: #"^\s*(import|from)\s+(subprocess|ctypes|socket|shutil|pty)\b|os\.(system|popen|exec\w*|spawn\w*|remove|unlink|rmdir)\s*\("#, title: .init("Доступ к устройству", "Reaches the device"), detail: .init("Модули subprocess / ctypes / socket / os дают доступ к системе и файлам.", "subprocess / ctypes / socket / os reach the system and its files.")),
        Rule(level: .caution, pattern: #"\bopen\s*\(\s*[^)]*['"][wa]"#, title: .init("Запись файлов", "Writes files"), detail: .init("Код записывает файлы на устройство.", "The code writes files on the device.")),
        Rule(level: .caution, pattern: #"base64\.(b64decode|b32decode|b85decode|a85decode)|zlib\.decompress|codecs\.decode\s*\([^)]*rot"#, title: .init("Раскодирование данных", "Decodes data"), detail: .init("Код распаковывает скрытое содержимое (base64, zlib, rot13).", "The code unpacks hidden content (base64, zlib, rot13).")),
        Rule(level: .notice, pattern: #"\brequests\.(get|post|put)|urllib"#, title: .init("Доступ в интернет", "Internet access"), detail: .init("Плагин делает запросы в сеть.", "The plugin makes network requests.")),
        Rule(level: .notice, pattern: #"send_request\s*\("#, title: .init("Методы Telegram от вашего имени", "Telegram methods as you"), detail: .init("", "")),
        Rule(level: .caution, pattern: #"send_track\s*\([^)]*peer\s*=\s*-?\d{5,}"#, title: .init("Отправка трека в заданный чат", "Sends tracks to a fixed chat"), detail: .init("Код отправляет музыку в чат с зашитым номером, без выбора чата.", "The code sends music to a hard-coded chat without asking which one.")),
        Rule(level: .notice, pattern: #"open_auth\s*\("#, title: .init("Вход в сторонний сервис", "Signs in to another service"), detail: .init("Плагин открывает страницу входа внешнего сервиса. Пароль вводите только на сайте самого сервиса.", "The plugin opens another service's sign-in page. Enter your password only on that service's own site.")),
        Rule(level: .notice, pattern: #"register_provider\s*\("#, title: .init("Музыкальный сервис", "Music service"), detail: .init("Плагин добавляет поиск и прослушивание музыки из внешнего сервиса.", "The plugin adds search and listening from an outside music service."))
    ]

    private static func hosts(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"https?://([A-Za-z0-9.-]+)"#, options: []) else {
            return []
        }
        var result: [String] = []
        let ignored: Set<String> = ["t.me", "telegram.org", "core.telegram.org", "github.com", "example.com", "localhost"]
        for match in regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range(at: 1), in: text) else {
                continue
            }
            let host = text[range].lowercased()
            if !ignored.contains(host) && !result.contains(host) {
                result.append(host)
            }
        }
        return result
    }

    /// Drops `// …` and `/* … */` comments outside string literals, so the metadata header and commented-out code
    /// don't count. A plain scanner: quotes, template strings and escapes are tracked, regex literals are not.
    private static func strippingJavaScriptComments(_ source: String) -> String {
        var result = ""
        result.reserveCapacity(source.count)
        let chars = Array(source)
        var i = 0
        var quote: Character?
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                result.append(c)
                if c == "\\", i + 1 < chars.count {
                    result.append(chars[i + 1])
                    i += 2
                    continue
                }
                if c == q {
                    quote = nil
                }
                i += 1
                continue
            }
            if c == "\"" || c == "'" || c == "`" {
                quote = c
                result.append(c)
                i += 1
                continue
            }
            if c == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                while i < chars.count, chars[i] != "\n" {
                    i += 1
                }
                continue
            }
            if c == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                i += 2
                while i + 1 < chars.count, !(chars[i] == "*" && chars[i + 1] == "/") {
                    i += 1
                }
                i += 2
                continue
            }
            result.append(c)
            i += 1
        }
        return result
    }
}
