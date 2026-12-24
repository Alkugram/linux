import AlkuCore
import Foundation

/// AlkuGram's features that need its own servers, for one account, and their pages in Settings ▸ AlkuGram.
@MainActor public final class AlkuGramCloud {
    public let service: AlkuGramService
    public let updates: AlkuGramUpdateChecker
    public let presence: AlkuGramPresence
    public let hidden: HiddenMessages
    public let reports: AlkuGramReports
    /// The signed-in accounts that are not open.
    public let others: AlkuGramAccounts
    let settings: LocalSettings

    /// Settings ▸ AlkuGram ▸ Updates ▸ Check Now.
    public var onCheckUpdates: (() -> Void)?
    /// Settings ▸ AlkuGram ▸ Hidden Messages ▸ Cover Words: the words of a mood are to be edited.
    public var onCoverWords: ((HiddenCoverMood) -> Void)?

    /// `clientKey`: where the signature's key is read, each time it is needed.
    /// Settings ▸ AlkuGram ▸ Statistics and Crashes: shows what would be sent.
    public var onShowReport: ((_ title: String, _ text: String) -> Void)?

    public init(_ account: Account, service: AlkuGramService, settings: LocalSettings = .shared, keyring: Keyring? = nil,
                clientKey: @escaping () -> Result<AlkuGramClientKey, AlkuGramClientKey.Problem> = { AlkuGramClientKey.load() }) {
        let proof = AlkuGramProof(account, service), folder = account.config.directory.appendingPathComponent("alkugram")
        self.service = service
        self.settings = settings
        others = AlkuGramAccounts(service: service, settings: settings, keyring: keyring, clientKey: clientKey)
        updates = AlkuGramUpdateChecker(service: service, settings: settings)
        reports = AlkuGramReports(service: service, settings: settings)
        presence = AlkuGramPresence(service: service, settings: settings, file: folder.appendingPathComponent("presence.json"), clientKey: clientKey) { await proof.initData() }
        hidden = HiddenMessages(account, service: service, settings: settings, keyring: keyring) { await proof.initData() }
    }

    /// Said under every page of these while no request may leave.
    var shutNote: String {
        service.isOpen ? "" : alkuL("Сейчас это не работает: в демо и при снимках экрана AlkuGram не обращается к своим серверам.", "This does not work now: in demo mode and for shots AlkuGram does not ask its servers.")
    }

    func toggle(_ id: String, _ title: String, _ info: String, _ item: AlkuGramSwitch) -> AlkuGramRow {
        AlkuGramRow(id, title, info: info, isOn: { [settings] in item.isOn(in: settings) }) { [settings] in settings.set(item.key, $0) }
    }

    /// A row that only does something: its menu has what it can do.
    func action(_ id: String, _ title: String, _ options: [String], _ run: @escaping @MainActor (Int) -> Void) -> AlkuGramRow {
        AlkuGramRow(id, title, options: { options.enumerated().map { ($0.offset, $0.element) } }) { value in
            if options.indices.contains(value) { MainActor.assumeIsolated { run(value) } }
        }
    }

    func page(_ id: String, _ title: String, _ summary: String, footer: String, _ rows: [AlkuGramRow]) -> AlkuGramPage {
        AlkuGramPage(id: id, title: title, summary: summary, footer: [footer, shutNote].filter { !$0.isEmpty }.joined(separator: "\n\n"), rows: rows)
    }

    public nonisolated func pages() -> [AlkuGramPage] { MainActor.assumeIsolated { [hiddenPage, presencePage, updatesPage, reportsPage] } }

    private var hiddenPage: AlkuGramPage {
        page("hidden", alkuL("Скрытые сообщения", "Hidden Messages"), alkuL("Настоящий текст под обычной обложкой", "The real text under an ordinary cover"),
             footer: [alkuL("Включается в чате: меню «…» ▸ «Правила чата» ▸ «Скрытые сообщения». Текст шифруется для устройств собеседника и ваших, остальные видят обложку вроде «ок». Фото, файлы и подписи к ним не скрываются. Открытый ключ этого компьютера публикуется в каталоге AlkuGram: каталог видит ваш ID, имя и IP-адрес, и чьи ключи вы запрашиваете, когда пишете скрыто.",
                            "Turn it on in a chat: the … menu ▸ Chat Rules ▸ Hidden Messages. The text is sealed for the other side's devices and yours; everyone else sees a cover such as “ok”. Photos, files and their captions are not hidden. This computer's public key goes to AlkuGram's key directory: it sees your ID, name and IP address, and whose keys you ask for when you write a hidden message."),
                      service.isOpen ? hidden.problem ?? "" : ""].filter { !$0.isEmpty }.joined(separator: "\n\n"), [
            toggle("hiddenEnabled", alkuL("Скрытые сообщения", "Hidden Messages"), alkuL("Выключите, чтобы убрать ключ этого компьютера из каталога", "Turn off to take this computer’s key out of the directory"), .hiddenEnabled),
            toggle("hiddenRevealOnHold", alkuL("Размывать скрытый текст", "Blur Hidden Text"), alkuL("Скрытый текст показывается под спойлером, пока на него не нажмёте", "Hidden text stays under a spoiler until you click it"), .hiddenRevealOnHold),
            toggle("hiddenMatchCovers", alkuL("Обложка по смыслу", "Matching Covers"), alkuL("Слово обложки подбирается к скрытому тексту", "The cover word fits what the hidden text is"), .hiddenMatchCovers),
            action("hiddenCovers", alkuL("Слова обложки", "Cover Words"), HiddenCoverMood.allCases.map(\.title) + [alkuL("Сбросить все", "Reset All")]) { [weak self] index in
                if HiddenCoverMood.allCases.indices.contains(index) { self?.onCoverWords?(HiddenCoverMood.allCases[index]) } else { self?.hidden.covers.reset() }
            },
        ])
    }

    /// The words of a mood as the dialog has them, one after another with commas.
    public func coverWords(_ mood: HiddenCoverMood) -> String { hidden.covers.words(mood).joined(separator: ", ") }
    public func setCoverWords(_ mood: HiddenCoverMood, _ text: String) { hidden.covers.set(mood, text.components(separatedBy: ",")) }

    private var presencePage: AlkuGramPage {
        page("alk", alkuL("Значок Alk", "Alk Badge"), alkuL("Кто пользуется AlkuGram", "Who uses AlkuGram"),
             footer: [alkuL("Список хранит не ID, а их хэши, и скачивается целиком: сервер не знает, чьи профили вы смотрите. Но чтобы получить его, аккаунт подтверждает себя, и сервер видит ваш ID, имя и IP-адрес. Если выключить оба пункта, запросов нет.",
                            "The list holds hashes, not IDs, and is downloaded whole: the server does not know whose profiles you open. But to get it the account proves itself, and the server sees your ID, name and IP address. With both turned off nothing is asked."),
                      service.isOpen ? presence.problem ?? "" : ""].filter { !$0.isEmpty }.joined(separator: "\n\n"), [
            AlkuGramPage.presence(toggle),
            toggle("alkBadges", alkuL("Показывать значок Alk у других", "Show the Alk Badge on Others"), alkuL("В списке чатов, в шапке чата и в профиле", "In the chat list, the chat’s title and the profile"), .showAlkBadges),
        ])
    }

    private var reportsPage: AlkuGramPage {
        page("reports", alkuL("Статистика и сбои", "Statistics and Crashes"), alkuL("Что узнают разработчики и как это выключить", "What the developers learn, and how to turn it off"),
             footer: alkuL("Помогает узнать, на каких системах работает AlkuGram и где он падает. Ни ID и имён, ни чатов, ни текстов в отчётах нет, но сервер видит ваш IP-адрес и случайный номер этой установки. Когда оба пункта выключены, номер стирается.",
                           "It helps to learn which systems AlkuGram runs on and where it crashes. The reports hold no IDs or names, no chats and no texts, but the server sees your IP address and this installation’s random number. With both turned off the number is erased."), [
            toggle("sendStats", alkuL("Отправлять статистику", "Send Statistics"), alkuL("Версия, система, язык и число аккаунтов, раз в три часа", "Version, system, language and the number of accounts, every three hours"), .sendStats),
            action("showStats", alkuL("Что отправится", "What Is Sent"), [alkuL("Показать", "Show")]) { [weak self] _ in
                guard let self else { return }
                self.onShowReport?(alkuL("Статистика", "Statistics"), self.reports.shown(self.reports.statistics()))
            },
            toggle("sendCrashes", alkuL("Отправлять отчёты о сбоях", "Send Crash Reports"), alkuL("При следующем запуске после сбоя", "On the next launch after a crash"), .sendCrashes),
            action("showCrash", alkuL("Что отправится о сбое", "What a Crash Report Has"), [alkuL("Показать", "Show")]) { [weak self] _ in
                guard let self else { return }
                let waiting = self.reports.crash()
                self.onShowReport?(waiting == nil ? alkuL("Пример отчёта о сбое", "An Example of a Crash Report") : alkuL("Последний сбой", "The Last Crash"), self.reports.shown(waiting ?? self.reports.exampleCrash()))
            },
        ])
    }

    private var updatesPage: AlkuGramPage {
        page("updates", alkuL("Обновления", "Updates"), alkuL("Новые сборки для Linux", "New Linux builds"),
             footer: alkuL("AlkuGram только сообщает о новой сборке и открывает её страницу в браузере: сам он ничего не скачивает и не устанавливает. Серверу видны ваш IP-адрес и версия программы.",
                           "AlkuGram only tells of a new build and opens its page in the browser: it downloads and installs nothing by itself. The server sees your IP address and the program’s version."), [
            toggle("checkUpdates", alkuL("Проверять обновления", "Check for Updates"), alkuL("При запуске и раз в несколько часов", "On launch and every few hours"), .checkUpdates),
            action("updateNow", alkuL("Сборка \(updates.current)", "Build \(updates.current)"), [alkuL("Проверить сейчас", "Check Now")]) { [weak self] _ in self?.onCheckUpdates?() },
        ])
    }
}
