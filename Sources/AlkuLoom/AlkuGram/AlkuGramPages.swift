import AlkuCore
import Foundation
import LoomCore

/// One category of AlkuGram's settings. The texts, their order and the keys are the Mac's (AlkuGramSettingsController).
/// What needs AlkuGram's own servers has pages of its own (AlkuGramCloud); what TDLib has no way for (transfer speed) is left out.
public struct AlkuGramPage {
    public let id: String
    public let title: String
    public let summary: String
    public let footer: String?
    public let rows: [AlkuGramRow]

    public init(id: String, title: String, summary: String, footer: String?, rows: [AlkuGramRow]) {
        self.id = id; self.title = title; self.summary = summary; self.footer = footer; self.rows = rows
    }
}

/// A switch, or a row that opens a menu of choices.
public struct AlkuGramRow {
    enum Kind {
        case toggle(get: () -> Bool, set: (Bool) -> Void)
        case choice(options: () -> [(Int, String)], selected: () -> Int?, choose: (Int) -> Void)
    }
    public let id: String
    let title: String, info: String, kind: Kind

    /// A switch with a line under its title.
    public init(_ id: String, _ title: String, info: String = "", isOn: @escaping () -> Bool, set: @escaping (Bool) -> Void) {
        self.id = id; self.title = title; self.info = info; kind = .toggle(get: isOn, set: set)
    }

    /// A choice; with nothing selected its value stays empty (a row that only does something).
    public init(_ id: String, _ title: String, options: @escaping () -> [(Int, String)], selected: @escaping () -> Int? = { nil }, choose: @escaping (Int) -> Void) {
        self.id = id; self.title = title; info = ""; kind = .choice(options: options, selected: selected, choose: choose)
    }
}

private var deleteUnreadOptions: [(Int, String)] {
    [
        (0, alkuL("Выкл.", "Off")), (60, alkuL("1 мин", "1 min")), (300, alkuL("5 мин", "5 min")), (900, alkuL("15 мин", "15 min")),
        (3600, alkuL("1 ч", "1 h")), (21600, alkuL("6 ч", "6 h")), (86400, alkuL("24 ч", "24 h")),
    ]
}

private var inlineBotsOptions: [(Int, String)] {
    [(0, alkuL("Не показывать", "Don’t Show")), (1, "1"), (3, "3"), (5, "5"), (10, "10")]
}

private var chatLockIntervals: [(Int, String)] {
    [
        (-1, alkuL("Когда AlkuGram уходит в фон", "When AlkuGram Goes to the Background")), (0, alkuL("Каждый раз", "Every Time")),
        (60, alkuL("Через 1 минуту", "After 1 Minute")), (300, alkuL("Через 5 минут", "After 5 Minutes")), (3600, alkuL("Через 1 час", "After 1 Hour")),
    ]
}

private var unreadButtonModes: [(Int, String)] {
    [
        (0, alkuL("Везде", "Everywhere")), (1, alkuL("Только в личных", "Private Chats Only")),
        (2, alkuL("Только в группах и каналах", "Groups and Channels Only")), (3, alkuL("Выключена", "Off")),
    ]
}

private var larpPhoneModes: [(Int, String)] {
    [
        (0, alkuL("Настоящий", "Real")), (1, alkuL("Скрыть", "Hidden")), (2, alkuL("Свой номер…", "Custom…")),
    ]
}

private var longTextModes: [(Int, String)] {
    [
        (0, alkuL("Спрашивать", "Ask")),
        (1, alkuL("Файлом .txt", "As .txt File")),
        (2, alkuL("Разбивать на сообщения", "Split into Messages")),
    ]
}

private var repeatIntervals: [(Int, String)] {
    [
        (0, alkuL("Без паузы", "No Pause")),
        (500, alkuL("0,5 секунды", "0.5 Seconds")),
        (1000, alkuL("1 секунда", "1 Second")),
        (2000, alkuL("2 секунды", "2 Seconds")),
        (5000, alkuL("5 секунд", "5 Seconds")),
    ]
}

let tripleClickPresets: [[String]] = [
    ["b:👍", "b:❤", "b:🔥"], ["b:❤"], ["b:👍"], ["b:🔥"], ["b:😁"], ["b:🤡"], ["b:💩"], ["b:🐳"],
]
private var tripleClickOptions: [(Int, String)] {
    tripleClickPresets.enumerated().map { ($0.offset, $0.element.map { String($0.dropFirst(2)) }.joined(separator: " ")) }
}
/// The stored reactions' place among the presets (the first when they are none of them).
private func tripleClickPreset(_ settings: LocalSettings) -> Int {
    tripleClickPresets.firstIndex(of: settings.value("alkugram.tripleTapReactions") as? [String] ?? []) ?? 0
}

extension AlkuGramPage {
    /// Features of the list below that this client does not have yet: their rows stay away.
    static var notBuilt: Set<String> = []

    /// "Show That I Use AlkuGram": on Privacy, as on the Mac, and beside the explanation on the badge's own page.
    static func presence(_ toggle: (String, String, String, AlkuGramSwitch) -> AlkuGramRow) -> AlkuGramRow {
        toggle("presence", alkuL("Показывать, что я в AlkuGram", "Show That I Use AlkuGram"), alkuL("Другие пользователи AlkuGram увидят пометку в вашем профиле. В реестр уходит только хэш ID", "Other AlkuGram users see a mark in your profile. Only a hash of your ID goes to the registry"), .showAlkuGramPresence)
    }

    /// The Mac's order of the pages; this client's own come after them.
    static let order = ["privacy", "editsAndDeletes", "chats", "wallet", "hidden", "mcp", "larp", "plugins", "media", "appearance"]

    static func ordered(_ pages: [AlkuGramPage]) -> [AlkuGramPage] {
        order.flatMap { id in pages.filter { $0.id == id } } + pages.filter { !order.contains($0.id) }
    }

    static func all(_ settings: LocalSettings) -> [AlkuGramPage] {
        func toggle(_ id: String, _ title: String, _ info: String, _ item: AlkuGramSwitch) -> AlkuGramRow {
            AlkuGramRow(id, title, info: info, isOn: { item.isOn(in: settings) }) { settings.set(item.key, $0) }
        }
        func choice(_ id: String, _ title: String, _ item: AlkuGramNumber, _ options: [(Int, String)]) -> AlkuGramRow {
            AlkuGramRow(id, title, options: { options }, selected: { item.value(in: settings) }) { settings.set(item.key, $0) }
        }
        return [
        AlkuGramPage(id: "privacy", title: alkuL("Конфиденциальность", "Privacy"), summary: alkuL("Spy-режим, невидимка, всегда в сети", "Spy Mode, Ghost Mode, Always Online"), footer: alkuL("Настройки хранятся только на этом устройстве. Отправка своего сообщения в чат по-прежнему отмечает его прочитанным на сервере.", "Settings are stored only on this device. Sending your own message to a chat still marks it as read on the server."), rows: [
            toggle("spy", alkuL("Spy-режим", "Spy Mode"), alkuL("Открывать чаты, не отмечая сообщения прочитанными", "Open chats without marking messages as read"), .spyMode),
            toggle("ghost", alkuL("Режим невидимки", "Ghost Mode"), alkuL("Не показывать «в сети» — видно «был(а) … назад»", "Don’t show “online” — others see “last seen … ago”"), .ghostMode),
            toggle("online", alkuL("Всегда в сети", "Always Online"), alkuL("Оставаться «в сети», пока приложение работает, в том числе в фоне", "Stay “online” while the app is running, including in background"), .alwaysOnline),
            toggle("askSpyStories", alkuL("Спрашивать перед историями", "Ask Before Stories"), alkuL("Перед чужими историями предлагать включить Spy-режим", "Offer Spy Mode before someone else’s stories"), .askSpyStories),
            choice("chatLock", alkuL("Защищённые чаты: снова спрашивать", "Locked Chats: Ask Again"), .chatLockInterval, chatLockIntervals),
            presence(toggle),
        ]),
        AlkuGramPage(id: "editsAndDeletes", title: alkuL("Удалённые и изменённые", "Deleted and Edited"), summary: alkuL("Удалённые сообщения и история правок", "Deleted messages and edit history"), footer: alkuL("Удалённые и прежние версии сообщений сохраняются только на этом устройстве, пока AlkuGram их видел.", "Deleted messages and earlier versions are kept only on this device, for what AlkuGram has seen."), rows: [
            toggle("deletedMark", alkuL("Значок 🗑 у удалённых", "🗑 Mark on Deleted"), alkuL("Отмечать сообщения, которые собеседник удалил", "Mark messages the other person deleted"), .showDeletedMark),
            toggle("profileIdRow", alkuL("ID в профиле", "ID in Profiles"), alkuL("Строка «ID · DC · регистрация» в профилях пользователей", "The \u{201C}ID · DC · registration\u{201D} row in user profiles"), .showProfileIdRow),
            toggle("dimDeleted", alkuL("Полупрозрачные удалённые", "Dim Deleted Messages"), alkuL("Рисовать удалённые сообщения приглушённо", "Draw deleted messages dimmed"), .dimDeletedMessages),
            toggle("editedMark", alkuL("Значок ✏️ у изменённых", "✏️ Mark on Edited"), alkuL("Отмечать изменённые сообщения значком", "Mark edited messages with an icon"), .showEditedMark),
            toggle("editHistory", alkuL("История правок", "Edit History"), alkuL("Показывать прежние версии текста зачёркнутыми", "Show previous versions of the text crossed out"), .showEditHistory),
            toggle("smartEdit", alkuL("Смарт-редактирование", "Smart Edit History"), alkuL("Только последняя правка: удалённые слова зачёркнуты прямо в тексте, новые выделены цветом", "Latest edit only: removed words are crossed out right in the text, new ones are highlighted"), .smartEditHistory),
            toggle("bots", alkuL("Правки и удаления у ботов", "Bot Edits and Deletions"), alkuL("Сохранять историю правок и удалённые сообщения ботов", "Keep edit history and deleted messages of bots"), .trackBotMessages),
        ]),
        AlkuGramPage(id: "chats", title: alkuL("Чаты", "Chats"), summary: alkuL("Реклама, защищённые чаты, длинный текст, повторная отправка", "Ads, protected chats, long text, repeat sending"), footer: alkuL("«Отправить несколько раз» — в меню кнопки отправки (правый клик). «Удалять непрочитанные» удаляет у всех ваши сообщения в личке, если собеседник не прочитал их за выбранное время; работает, пока AlkuGram открыт.", "“Send Several Times” is in the send button’s menu (right-click). “Delete Unread” deletes your private messages for everyone if they stay unread for the chosen time; it works while AlkuGram is open."), rows: [
            choice("longText", alkuL("Текст длиннее 4096", "Text over 4096"), .longTextMode, longTextModes),
            choice("repeatInterval", alkuL("Пауза при повторной отправке", "Pause When Sending Several Times"), .repeatSendIntervalMs, repeatIntervals),
            toggle("tripleClick", alkuL("Реакции тройным кликом", "Triple-Click Reactions"), alkuL("Тройной клик по сообщению ставит выбранные реакции", "A triple click on a message sets the chosen reactions"), .tripleTapEnabled),
            AlkuGramRow("tripleClickReactions", alkuL("Реакции тройного клика", "Triple-Click Reactions Set"), options: { tripleClickOptions }, selected: { tripleClickPreset(settings) }) {
                settings.set("alkugram.tripleTapReactions", tripleClickPresets.indices.contains($0) ? tripleClickPresets[$0] : tripleClickPresets[0])
            },
            toggle("buttonMenu", alkuL("Меню у кнопок ботов", "Bot Button Menu"), alkuL("Правый клик по кнопке бота: скопировать текст, ссылку или данные", "Right-click a bot button to copy its text, link or data"), .buttonContextMenu),
            toggle("botWidgets", alkuL("Отключить виджеты ботов", "Disable Bot Widgets"), alkuL("Сообщения-виджеты показываются как неподдерживаемые", "Widget messages show as unsupported"), .disableBotWidgets),
            choice("deleteUnread", alkuL("Удалять непрочитанные", "Delete Unread"), .deleteUnreadAfter, deleteUnreadOptions),
            choice("inlineBots", alkuL("Инлайн-боты при вводе @", "Inline Bots When Typing @"), .mentionInlineBotsLimit, inlineBotsOptions),
            choice("unreadButton", alkuL("Кнопка «к непрочитанному»", "“Back to Unread” Button"), .unreadButtonMode, unreadButtonModes),
            toggle("massSkipContacts", alkuL("«Заблокировать всех»: не трогать контакты", "“Block All”: Skip Contacts"), alkuL("Люди из ваших контактов остаются незаблокированными. Сам пункт — в меню «…» группы или канала", "Your contacts stay unblocked. The item is in a group’s or channel’s “…” menu"), .massBlockSkipContacts),
            toggle("massSkipAdmins", alkuL("«Заблокировать всех»: не трогать админов", "“Block All”: Skip Admins"), alkuL("Владелец и администраторы чата остаются незаблокированными", "The chat’s owner and admins stay unblocked"), .massBlockSkipAdmins),
            toggle("massSkipBots", alkuL("«Заблокировать всех»: не трогать ботов", "“Block All”: Skip Bots"), alkuL("Боты в чате остаются незаблокированными", "Bots in the chat stay unblocked"), .massBlockSkipBots),
            toggle("ads", alkuL("Отключить рекламу", "Disable Ads"), alkuL("Спонсорские сообщения в каналах — даже без Premium", "Sponsored messages in channels — even without Premium"), .hideAds),
            toggle("protected", alkuL("Сохранение в защищённых чатах", "Save in Protected Chats"), alkuL("Скачивание файлов, копирование текста и скриншоты там, где это запрещено. Секретные чаты остаются защищёнными", "Download files, copy text and take screenshots where that is restricted. Secret chats stay protected"), .ignoreCopyProtection),
        ]),
        wallet(toggle, explorer: choice("explorer", alkuL("Обозреватель TON", "TON Explorer"), .explorer, TonExplorer.names)),
        AlkuGramPage(id: "larp", title: alkuL("LARP", "LARP"), summary: alkuL("Галочка и номер в своём профиле", "Badge and number in your own profile"), footer: alkuL("Меняется только то, что видите вы на этом устройстве: в шапке настроек и в своём профиле. На сервер ничего не отправляется, остальные видят настоящий профиль. Шапка настроек обновится при следующем открытии.", "Only what you see on this device changes: the Settings header and your own profile. Nothing is sent to the server; everyone else sees the real profile. The Settings header updates the next time it opens."), rows: [
            toggle("larpOfficial", alkuL("Галочка верификации", "Verified Badge"), alkuL("Синяя галочка у своего имени", "A blue check next to your name"), .larpOfficialBadge),
            AlkuGramRow("larpBadge", alkuL("Значок верификации от бота", "Bot Verification Badge"), options: { [(0, alkuL("Нет", "None")), (1, alkuL("Выбрать эмодзи…", "Choose Emoji…"))] },
                        selected: { AlkuGramNumber.larpBotBadgeFileId.value(in: settings) != 0 ? 1 : 0 }) { if $0 == 0 { settings.set(AlkuGramNumber.larpBotBadgeFileId.key, nil) } },
            choice("larpPhone", alkuL("Номер телефона", "Phone Number"), .larpPhoneMode, larpPhoneModes),
        ]),
        AlkuGramPage(id: "media", title: alkuL("Медиа и звук", "Media and Sound"), summary: alkuL("Голосовые как текст", "Voice as text"), footer: nil, rows: [
            toggle("voiceAsText", alkuL("Голосовые как текст", "Voice Messages as Text"), alkuL("Входящее голосовое сразу показывает расшифровку. Новая расшифровка — с Premium или когда включена расшифровка на устройстве", "An incoming voice message shows its transcript right away. New transcripts need Premium or on-device transcription"), .voiceAsText),
        ]),
        AlkuGramPage(id: "appearance", title: alkuL("Оформление", "Appearance"), summary: alkuL("Секунды, ID сообщений, истории, аватарки", "Seconds, message IDs, stories, avatars"), footer: nil, rows: [
            toggle("seconds", alkuL("Секунды во времени", "Seconds in Time"), alkuL("Время сообщений с точностью до секунды", "Message time down to the second"), .showSecondsInTime),
            toggle("ids", alkuL("ID сообщений", "Message IDs"), alkuL("Номер сообщения рядом со временем, например «#1234 · 21:08»", "Message number next to the time, e.g. “#1234 · 21:08”"), .showMessageIds),
            toggle("viewsGain", alkuL("Прирост просмотров", "Views Gained"), alkuL("У постов своих каналов — сколько просмотров прибавилось за сутки, например «1,2K (+340)»", "On posts of your channels: views gained over the last day, e.g. “1.2K (+340)”"), .showViewsGain),
            toggle("hideAllChats", alkuL("Скрыть папку «Все чаты»", "Hide “All Chats” Folder"), alkuL("Если есть свои папки, первой открывается левая из них", "With folders of your own, the leftmost one opens first"), .hideAllChatsFolder),
            toggle("stories", alkuL("Скрыть истории", "Hide Stories"), alkuL("Убрать истории над списком чатов. Применяется после перезапуска", "Remove stories above the chat list. Applies after a restart"), .hideStories),
            toggle("groupAvatars", alkuL("Скрыть аватарки в группах", "Hide Avatars in Groups"), alkuL("Без аватарок отправителей рядом с сообщениями. Применяется при открытии чата", "No sender avatars beside messages. Applies when a chat is opened"), .hideGroupAvatars),
            toggle("avatarUnread", alkuL("Непрочитанные на аватарках", "Unread Count on Avatars"), alkuL("В группах на аватарке автора — сколько непрочитанных в личке с ним", "In groups, the author’s avatar shows how many unread messages you have from them in private"), .unreadCountOnAvatars),
            toggle("expiredSubs", alkuL("Скрыть истёкшие подписки", "Hide Expired Subscriptions"), alkuL("В списке подписок Stars", "In the Stars subscriptions list"), .hideExpiredSubscriptions),
        ]),
        ].compactMap { page in
            // "Smart Edit History" belongs to "Edit History" and is there only with it.
            let rows = page.rows.filter { !notBuilt.contains($0.id) && ($0.id != "smartEdit" || AlkuGramSwitch.showEditHistory.isOn(in: settings)) }
            return rows.isEmpty ? nil : AlkuGramPage(id: page.id, title: page.title, summary: page.summary, footer: page.footer, rows: rows)
        }
    }
}

extension SettingsLibrary {
    /// The Mac's categories, then those other features add (`alkuExtraPages`).
    var alkuPages: [AlkuGramPage] { AlkuGramPage.ordered(AlkuGramPage.all(settings) + alkuExtraPages()) }

    func alkuGramData(_ page: String) -> Value {
        if page.isEmpty {
            let version = strings("AlkuGram.Settings.Version", fallback: "AlkuGram for Linux · version %@").replacingOccurrences(of: "%@", with: AlkuGramVersion.string)
            return .record([
                "ready": .bool(true), "version": .string(version),
                "pages": .list(alkuPages.enumerated().map { index, page in
                    .record(["id": .string(page.id), "title": .string(page.title), "summary": .string(page.summary), "first": .bool(index == 0)])
                }),
            ])
        }
        guard let found = alkuPages.first(where: { $0.id == page }) else {
            return .record(["ready": .bool(false), "title": .string(""), "rows": .list([]), "footer": .string("")])
        }
        return .record([
            "ready": .bool(true), "title": .string(found.title), "footer": .string(found.footer ?? ""),
            "rows": .list(found.rows.enumerated().map { index, row in
                var on = false, kind = "toggle", value = ""
                switch row.kind {
                case let .toggle(get, _): on = get()
                case let .choice(options, selected, _):
                    kind = "choice"
                    if let current = selected() { value = options().first { $0.0 == current }?.1 ?? "" }
                }
                return .record(["id": .string(row.id), "kind": .string(kind), "title": .string(row.title), "info": .string(row.info), "on": .bool(on),
                                "value": .string(value), "first": .bool(index == 0)])
            }),
        ])
    }

    func installAlkuGram(_ libraries: LoomLibraries) {
        func row(_ id: String?) -> AlkuGramRow.Kind? { alkuPages.lazy.flatMap(\.rows).first { $0.id == id }?.kind }
        source(libraries, "alkugram.settings") { [weak self] args in self?.alkuGramData(args.first?.asString ?? "") ?? .null }
        action(libraries, "alkugram.open") { [weak self] args in
            guard let self, let id = args.first?.asString, let page = self.alkuPages.first(where: { $0.id == id }) else { return }
            self.onPush?("alkugram.settings.page", page.title, ["page": .string(id)])
        }
        action(libraries, "alkugram.toggle") { [weak self] args in
            guard case let .toggle(get, set)? = row(args.first?.asString) else { return }
            set(!get())
            self?.publish(["alkugram.settings"])
        }
        libraries.implement("alkugram.options") { args in
            guard case let .choice(options, _, _)? = row(args.first?.asString) else { return .list([]) }
            return .list(options().map { .record(["title": .string($0.1), "id": .int($0.0)]) })
        }
        action(libraries, "alkugram.choose") { [weak self] args in
            guard let self, args.count > 1, let id = args[0].asString, let value = args[1].asInt ?? args[1].asDouble.map({ Int($0) }) else { return }
            if self.alkuChoose[id]?(value) == true || self.alkuAsks(id, value) { return }
            guard case let .choice(_, _, choose)? = row(id) else { return }
            choose(value)
            self.publish(["alkugram.settings"])
        }
    }

    /// Draws AlkuGram's pages again: something on them changed by itself.
    public func alkuGramChanged() { publish(["alkugram.settings"]) }
}
