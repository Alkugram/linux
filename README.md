# AlkuGram для Linux

Неофициальный клиент Telegram для Linux с функциями AlkuGram и кошельком. Сделан на [Telegram for macOS, Linux and Windows](https://github.com/TelegramMessenger/telegram-macos) и [Loom](https://github.com/TelegramMessenger/Loom). Сайт: [alkugram.lol](https://alkugram.lol). Другие версии: [iPhone](https://github.com/Alkugram/ios), [Android](https://github.com/Alkugram/android), [Mac](https://github.com/Alkugram/macos).

Это бета. Нашли баг: напишите в [Issues](https://github.com/Alkugram/linux/issues) или в комментариях [@alkugram](https://t.me/alkugram). Приложите скриншот, версию системы и что вы нажали перед этим.

## Скачать

Файлы лежат в [выпусках](https://github.com/Alkugram/linux/releases).

- **Ubuntu 22.04 и новее:** `.deb`, команда `sudo apt install ./имя_файла.deb`.
- **Другие системы:** распакуйте `.tar.gz` и запустите `Telegram`. Ярлык в меню добавляет `add-to-menu` из той же папки.
- **ARM:** пока есть только [первая бета 13.5](https://github.com/Alkugram/linux/releases/tag/v13.5-build1) на прошлой основе.

Нужны драйвер Vulkan и связка ключей рабочего стола (GNOME Keyring или KWallet): в ней лежат ключи базы и кошелька.

## Сборка

Порядок сборки описан в [packages/TelegramHost](packages/TelegramHost/README.md), наши правки движка и Loom и образ с нужными программами в [tools/alkugram](tools/alkugram/README.md). Пакет собирают `tools/package-app/package.py` и `tools/alkugram/make-deb.sh`.

Ключей в исходниках нет. Получите свои [api_id и api_hash](https://core.telegram.org/api/obtaining_api_id).

## Прошлая версия

Исходники первой беты, на TDLib и GTK, лежат под меткой [v13.5-build1](https://github.com/Alkugram/linux/tree/v13.5-build1).

## Лицензия

[GPL-2.0](LICENSE). Loom под MIT. Лицензии остальных частей лежат в пакете рядом с программой.
