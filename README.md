# AlkuGram для Linux

Неофициальный клиент Telegram для Linux с функциями AlkuGram. Интерфейс как у [AlkuGram для Mac](https://github.com/Alkugram/macos). Сайт: [alkugram.lol](https://alkugram.lol). Другие версии: [iPhone](https://github.com/Alkugram/ios), [Android](https://github.com/Alkugram/android), [Mac](https://github.com/Alkugram/macos).

Это бета. Нашли баг: напишите в [Issues](https://github.com/Alkugram/linux/issues) или в комментариях [@alkugram](https://t.me/alkugram). Приложите скриншот, версию системы и что вы нажали перед этим.

## Скачать

Файлы лежат в [последнем выпуске](https://github.com/Alkugram/linux/releases/latest).

| Система | Обычный компьютер (x86_64) | ARM |
| --- | --- | --- |
| Ubuntu 24.04 | `alkugram_13.5_amd64.deb` | `alkugram_13.5_arm64.deb` |
| Другие системы | `alkugram-13.5-linux-x86_64.tar.gz` | `alkugram-13.5-linux-aarch64.tar.gz` |

`.deb` ставится командой `sudo apt install ./alkugram_13.5_amd64.deb`. Архив достаточно распаковать и запустить `bin/alkugram`; ему нужны glibc 2.38 и GTK 4.14 или новее.

## Сборка

Нужен Docker на Linux или macOS. Всё собирается в контейнере, образ создаётся при первом запуске.

```sh
git clone https://github.com/Alkugram/linux.git
cd linux
scripts/linux/run.sh 'scripts/linux/build-tdlib.sh'                 # TDLib, один раз
scripts/linux/run.sh 'scripts/linux/build.sh'                       # клиент
scripts/linux/run.sh 'dbus-run-session -- scripts/linux/test.sh'    # тесты
scripts/linux/package.sh build pack                                 # .deb и архив в dist/
```

Ключей в исходниках нет. Получите свои [api_id и api_hash](https://core.telegram.org/api/obtaining_api_id) и положите в `~/.config/AlkuGram/api.json`:

```json
{"api_id": 12345, "api_hash": "..."}
```

Без ключей работает деморежим с выдуманными чатами: `alkugram --demo`.

Движок звонков собирается отдельно: `scripts/linux/build-calls.sh`. Он берёт исходники из [Alkugram/macos](https://github.com/Alkugram/macos), склонированного с подмодулями; путь к нему задаётся в `ALKUGRAM_MAC`. Без движка клиент работает, но без звонков.

## Что внутри

| Папка | Что это |
| --- | --- |
| `Sources/alkugram`, `Sources/AlkuLoom`, `Sources/AlkuCore` | клиент: окно, экраны, работа с TDLib |
| `Sources/AlkuLoom/Mac` | экраны и строки из Telegram for macOS и AlkuGram для Mac |
| `third-party/Loom-linux` | [Loom](https://github.com/TelegramMessenger/Loom) с нашей поддержкой Linux |
| `third-party/LoomLinux` | рисование и окна для Loom: GTK, Cairo, Pango |
| `docs` | [скины](docs/skins.md), [плагины](docs/plugins.md), [MCP для ИИ](docs/mcp.md), [боты и мини-приложения](docs/bots.md) |

Виджетов ботов в этой сборке нет.

## Лицензия

[GPL-2.0](LICENSE). Loom под [MIT](third-party/Loom-linux/LICENSE). Лицензии остальных частей: [scripts/linux/packaging/copyright](scripts/linux/packaging/copyright).
