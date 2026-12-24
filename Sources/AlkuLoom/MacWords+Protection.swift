/// The texts of Hidden Chats that name the Mac, its keys or what differs here, and the Russian ones that Telegram's pack lacks
/// (nil: the Mac's English is right). See `Strings.linuxWords`.
extension Strings {
    static let hiddenTexts: [String: (en: String?, ru: String)] = [
        "HiddenChats.Phrase.Title": (nil, "Скрытые чаты"),
        "HiddenChats.Phrase.ChangeTitle": (nil, "Изменить фразу"),
        "HiddenChats.Phrase.Placeholder": (nil, "Фраза"),
        "HiddenChats.Phrase.NewPlaceholder": (nil, "Новая фраза"),
        "HiddenChats.Phrase.RepeatPlaceholder": (nil, "Повторите фразу"),
        "HiddenChats.Phrase.CreateInfo": (
            "To open hidden chats, type the phrase in chat search. Each phrase opens its own set of chats: a new phrase starts empty, and phrases you set earlier keep working. Hidden chats work only in AlkuGram on this computer: your phone and other apps show these chats as usual. [How safe is this?](about)",
            "Чтобы открыть скрытые чаты, введите фразу в поиске по чатам. Каждая фраза открывает свой набор чатов: новая начинается с пустого, а заданные раньше продолжают работать. Чаты скрыты только в AlkuGram на этом компьютере: телефон и другие приложения показывают их как обычно. [Насколько это надёжно?](about)"),
        "HiddenChats.Phrase.ChangeInfo": (nil, "Чаты этого пространства останутся на месте. Старая фраза перестанет работать."),
        "HiddenChats.Phrase.LengthInfo": (
            "Use at least %d characters, ideally several words. Don't forget it: the phrase isn't stored anywhere and can't be recovered. Without it, these chats stay hidden on this computer, even if you log out and log back in.",
            "Не меньше %d символов, лучше несколько слов. Не забудьте её: фраза нигде не хранится, и восстановить её нельзя. Без неё эти чаты останутся скрытыми на этом компьютере, даже если выйти и войти снова."),
        "HiddenChats.Phrase.SpaceHeader": (nil, "ЭТО ПРОСТРАНСТВО"),
        "HiddenChats.Phrase.Change": (nil, "Изменить фразу"),
        "HiddenChats.Phrase.Delete": (nil, "Удалить пространство"),
        "HiddenChats.Phrase.SpaceInfo": (nil, "Относится к пространству, которое Вы открыли своей фразой. При удалении его чаты вернутся в основной список."),
        "HiddenChats.Phrase.Closed": (nil, "Скрытые чаты закрыты. Введите фразу в поиске по чатам, чтобы открыть их, и управляйте пространством здесь."),
        "HiddenChats.Phrase.DeleteHeader": (nil, "Удалить пространство"),
        "HiddenChats.Phrase.DeleteText": (nil, "Его чаты вернутся в основной список, а фраза перестанет работать. Отменить это нельзя."),
        "HiddenChats.Phrase.DeleteOK": (nil, "Удалить"),
        "HiddenChats.Phrase.Unavailable": (nil, "Скрытые чаты сейчас недоступны."),
        "HiddenChats.Phrase.SetDone": (nil, "Фраза задана. Введите её в поиске по чатам, чтобы открыть скрытые чаты."),
        "HiddenChats.Phrase.Changed": (nil, "Фраза изменена."),
        "HiddenChats.Phrase.InUse": (nil, "Эта фраза уже открывает другое пространство. Выберите другую."),
        "HiddenChats.Phrase.SaveFailed": (nil, "Не удалось сохранить фразу. Попробуйте ещё раз."),
        "HiddenChats.Phrase.RememberHeader": (nil, "Запомните эту фразу"),
        "HiddenChats.Phrase.RememberText": (
            "There is no way to recover it. If you forget it, the chats you hide under it stay hidden on this computer, even if you log out and log back in.",
            "Восстановить её нельзя. Если Вы её забудете, скрытые под ней чаты останутся скрытыми на этом компьютере, даже если выйти и войти снова."),
        "HiddenChats.Phrase.RememberOK": (nil, "Я запомню"),
        "HiddenChats.Widget.AddChats": (nil, "Добавить чаты"),
        "HiddenChats.Widget.Leave": (nil, "Выйти"),
        "HiddenChats.Widget.PhraseTitle": (nil, "Открываются только по фразе"),
        "HiddenChats.Widget.PhraseText": (nil, "Введите её в поиске по чатам"),
        "HiddenChats.Widget.HiddenTitle": (nil, "Больше нигде не видны"),
        "HiddenChats.Widget.HiddenText": (nil, "Список, поиск, счётчик, уведомления"),
        "HiddenChats.Widget.CallsTitle": (nil, "Звонки отклоняются молча"),
        "HiddenChats.Widget.CallsText": (nil, "Пока Вы не в этом режиме"),
        "HiddenChats.Widget.CloseTitle": (nil, "Закрываются, когда Вы отошли"),
        "HiddenChats.Widget.CloseText": ("Ctrl+L, sleep, screen lock or idle", "Ctrl+L, сон, блокировка, бездействие"),
        "HiddenChats.Widget.HowSafe": (nil, "[Насколько это надёжно?]()"),
        "HiddenChats.AddChats.Info": (nil, "Выберите чаты, которые будут здесь. Они исчезнут из основного списка и замолчат вне этого режима."),
        "HiddenChats.ShowInMainList": (nil, "Показывать в основном списке"),
        "HiddenChats.HideChats": (nil, "Скрыть чаты"),
        "HiddenChats.About.Description": (
            "Keep some chats out of sight on this computer. They show up only after you type your phrase in chat search.",
            "Некоторые чаты можно убрать с глаз на этом компьютере. Они появятся, только когда Вы введёте фразу в поиске по чатам."),
        "HiddenChats.About.OutOfSightTitle": (nil, "Не на виду"),
        "HiddenChats.About.OutOfSightText": (
            "Hidden chats disappear from your chat list, folders, search, calls, notifications and the unread counters. AI tools and plugins never see them.",
            "Скрытые чаты исчезают из списка, папок, поиска, звонков, уведомлений и счётчиков непрочитанного. ИИ-инструменты и плагины никогда их не видят."),
        "HiddenChats.About.PhraseTitle": (nil, "Открываются по фразе"),
        "HiddenChats.About.PhraseText": (
            "Type your phrase in chat search. It is never stored, and server search waits for the check, so the whole phrase never leaves this computer.",
            "Введите фразу в поиске по чатам. Она нигде не хранится, а поиск на сервере ждёт проверки, поэтому вся фраза никогда не покидает этот компьютер."),
        "HiddenChats.About.ThisMacTitle": ("Only on This Computer", "Только на этом компьютере"),
        "HiddenChats.About.ThisMacText": (
            "Phrases and hidden chats are kept by AlkuGram on this computer. They don't sync: your phone and other apps keep showing these chats as usual.",
            "Фразы и список скрытых чатов хранит AlkuGram на этом компьютере. Они не синхронизируются: телефон и другие приложения показывают эти чаты как обычно."),
        "HiddenChats.About.SpacesTitle": (nil, "У каждой фразы своё пространство"),
        "HiddenChats.About.SpacesText": (nil, "Каждая фраза открывает свой набор чатов. Новая начинается с пустого и никогда не показывает чаты, скрытые под другой."),
        "HiddenChats.About.CallsTitle": (nil, "Тихие звонки"),
        "HiddenChats.About.CallsText": (nil, "Звонки из скрытых чатов молча отклоняются, пока Вы не в этом режиме."),
        "HiddenChats.About.ForgetTitle": (nil, "Не забудьте фразу"),
        "HiddenChats.About.ForgetText": (
            "It isn't stored anywhere and can't be recovered. Without it, these chats stay hidden on this computer, even if you log out and log back in.",
            "Она нигде не хранится, и восстановить её нельзя. Без неё эти чаты останутся скрытыми на этом компьютере, даже если выйти и войти снова."),
        "HiddenChats.About.ClosesTitle": (nil, "Закрываются сами"),
        "HiddenChats.About.ClosesText": (
            "Press Ctrl+L to leave at once. Sleep, screen lock or five idle minutes close hidden chats too.",
            "Нажмите Ctrl+L, чтобы сразу выйти. Сон, блокировка экрана и пять минут бездействия тоже закрывают скрытые чаты."),
        // The Mac says "encrypted database"; here that depends on the user, and there is more to be honest about.
        "HiddenChats.About.Footer": (
            "This hides chats from someone who looks at AlkuGram, not from someone who can read your files. The messages stay in Telegram's local database, which is encrypted only if you turned that on under Passcode, and anyone who can open that database can also find which chats are hidden, without the phrase. Telegram's servers and your other devices keep the chats as usual. Members of your groups who are hidden here still show up in those groups. Anyone who watches you type the phrase can use it.",
            "Это прячет чаты от того, кто смотрит в AlkuGram, но не от того, кто может читать Ваши файлы. Сообщения остаются в локальной базе Telegram, а она зашифрована, только если Вы включили это в разделе «Код-пароль». Кто может открыть эту базу, тот и без фразы узнает, какие чаты скрыты. На серверах Telegram и других Ваших устройствах чаты остаются как обычно. Скрытые люди по-прежнему видны в общих с Вами группах. Кто увидит, как Вы вводите фразу, сможет ею воспользоваться."),
    ]
}
