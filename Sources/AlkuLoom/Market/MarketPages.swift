import Foundation

extension AlkuGramPage {
    /// Settings ▸ AlkuGram ▸ Wallet: the Mac's page.
    static func wallet(_ toggle: (_ id: String, _ title: String, _ info: String, _ item: AlkuGramSwitch) -> AlkuGramRow, explorer: AlkuGramRow) -> AlkuGramPage {
        AlkuGramPage(
            id: "wallet", title: alkuL("Кошелёк", "Wallet"), summary: alkuL("Обозреватель TON, Wallet, цены подарков, владелец +888", "TON explorer, Wallet, gift prices, +888 owner"),
            footer: alkuL("Ссылки на адреса и транзакции gram.org открываются в выбранном обозревателе.", "gram.org address and transaction links open in the chosen explorer.") + "\n\n"
                + alkuL("Цены и владельцев AlkuGram узнаёт у других сервисов: они видят ваш IP-адрес и то, о чём вопрос. Без выключателя, как и на Mac, — два вопроса: владелец подарка-NFT, если Telegram называет владельцем сам NFT (tonapi.io), и курс TON в день покупки юзернейма или номера (KuCoin). Вкладки кошелька «Активы» и «NFT» тоже работают без выключателя: когда вы их открываете, адрес кошелька уходит в tonapi.io.",
                        "AlkuGram learns prices and owners from other services: they see your IP address and what is asked about. Two questions have no switch, as on the Mac: the owner of a gift NFT when Telegram names the NFT itself (tonapi.io), and TON’s rate on the day a username or number was bought (KuCoin). The wallet’s tabs Assets and NFT have no switch either: opening one sends the wallet’s address to tonapi.io."),
            rows: [
                explorer,
                toggle("hideWallet", alkuL("Скрыть Wallet", "Hide Wallet"),
                       alkuL("Убрать мини-приложение @wallet из настроек. Встроенный кошелёк остаётся", "Remove the @wallet mini app from Settings. The built-in wallet stays"), .hideWallet),
                toggle("giftMarket", alkuL("Цены с маркетов", "Marketplace Prices"),
                       alkuL("В окне подарка — флоры модели и фона, цвет фона, оценка, лоты и сделки за неделю. AlkuGram сам входит в мини-приложения Portals и MRKT от вашего имени: они узнают ваш ID, имя и юзернейм",
                             "In a gift’s window — model and backdrop floors, the backdrop colour, an estimate, listings and the week’s sales. AlkuGram signs in to the Portals and MRKT mini apps as you: they learn your ID, name and username"), .giftMarketPrices),
                toggle("numberOwner", alkuL("Владелец номера +888", "+888 Number Owner"),
                       alkuL("В профиле с анонимным номером — кошелёк, где лежит номер: свой, ферма, аренда или продажа. Номер уходит в Fragment, кошелёк — в toncenter.com",
                             "In a profile with an anonymous number: the wallet holding it — own, farm, rental or sale. The number goes to Fragment, the wallet to toncenter.com"), .showNumberOwnerWallet),
            ])
    }
}
