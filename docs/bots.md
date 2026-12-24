# Bots and mini apps

Files: `BotActions*.swift` (buttons and keyboards), `BotKeyboard.swift`, `BotInfos.swift` (commands, menu button,
description), `InlineBots.swift`, `InputContext.swift` (the list over the composer), `WebAppBridge.swift` and
`WebAppSession.swift` (mini apps), `Sources/CAlkuWeb` (their window). `installBots` in `Bots+Host.swift` connects them.
Demo mode's Weather Bot (chat 2004) has one of everything.

## What needs a click first

Nothing below is sent before the user presses the button of a dialog that names the bot: the phone number, a location,
a contact or a group for the bot, a login address (and whether the bot may write), an address outside Telegram, a
mini app's first start. Start and inline results are sent by their own click. Typing `@bot text` asks that bot for
results, as in every Telegram app; the user's location is never added. Payments go over the payment card (docs/building-blocks.md, Stars, gifts and Premium).

## Videos of other sites

A click on the picture of a YouTube or Vimeo preview (`ExternalVideo.swift`, `ExternalVideo+Host.swift`) opens the
service's official embedded player in the engine below, in a window of its own; the title and the link still open the
browser. Nothing is loaded before that click, and nothing in demo mode, shots or tests. The site then learns the IP
address, the engine's name and version, the video and its start, the language, and "https://alkugram.lol" as the page it
is embedded in, but nothing about the Telegram account or the chat. The store lives in memory and goes with the window: no cookies stay.
Addresses of the streams themselves are never looked for.

## Mini apps

- **Engine**: WebKitGTK 6 (`libwebkitgtk-6.0-4`), opened with `dlopen` when the first app opens. It is a *Recommends* of
  the package, so it adds nothing to its size and AlkuGram starts without it; an app then says what to install. On
  Ubuntu 24.04 the library and what it needs are about 45 MB to download and 191 MB on disk.
- **Sandbox**: WebKit's own (bubblewrap), tried before the first app opens; where it cannot start, nothing opens and a
  notice says why. AlkuGram never turns it off. The build container has no user namespaces, so checks there set
  WebKit's `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1` for the demo's own page.
- **Process**: every web window (mini apps, games, payment pages, videos of sites) is a process of its own, `alkugram --web-window`,
  started by `alkuweb.c`; the window itself is `webwin.c`. They talk over a socket. When that process ends by itself (its engine, or its
  connection to the desktop) the app says so and goes on; before, such a break ended AlkuGram too.
- **Window**: one GTK window per app (`webwin.c`), with Reload, the page's back, settings, main and secondary buttons.
  Dialogs are GTK's, over the window, and never drawn by the page. The "…" menu has Full Screen (Escape leaves) and Browser
  Window / Compact Window: up to 1280 × 900 within 85 % × 90 % of the monitor, or a phone's 400 × 660. The choice is kept
  (`alkugram.browserWindowLarge`) and the next app opens in it.
- **Store**: `<account>/webapps/<bot id>`, cookies, storage and cache of each bot apart from the others and from any
  browser. Signing out deletes it. Demo mode keeps nothing. `allowed.json` beside them lists the bots the user agreed to.
- **Not allowed to a page** by the engine: files (the file dialog, `file:` addresses, downloads of its own), camera,
  microphone, location, notifications, clipboard, new windows, printing, full screen, addresses other than https. Some of
  it can be asked for through the bridge below, where the user is asked each time.
- **Who is heard**: only the top frame. The handler lives in a script world of its own, so frames of other sites cannot
  reach it. Each event carries the sender's origin; events marked ● count only from the origin of the address Telegram gave
  (or the same with `www.`), and all events do when Telegram asks for it (`require_same_origin`). Answers run only
  while the page is still at that origin.
- **Passcode**: while AlkuGram is locked these windows are off the screen, their dialogs end unanswered and pages are
  not heard.
- `application_name` is `tdesktop`, the desktop platform pages know.

Bridge methods (`WebAppBridge.allowed`); every other one is refused with the answer pages expect:

| Method | What it does |
|---|---|
| `iframe_ready`, `web_app_ready` | Nothing |
| `web_app_close`, `web_app_expand`, `web_app_setup_closing_behavior` | The window; closing can ask first |
| `web_app_request_theme`, `_viewport`, `_safe_area`, `_content_safe_area` | Colours and sizes |
| `web_app_setup_main_button`, `_secondary_button`, `_back_button`, `_settings_button`, `web_app_set_background_color` | The window's buttons and colour; colours are checked to be `#rrggbb` |
| `web_app_open_popup` | A dialog under the bot's name |
| `web_app_open_link` | Asks, then opens an http(s) address in the browser |
| `web_app_open_tg_link` ● | Asks, then opens a t.me path in AlkuGram |
| `web_app_request_phone` ● | Asks, then sends the user's contact to the bot |
| `web_app_request_write_access` ● | Asks, then lets the bot write |
| `web_app_data_send` ● | Once, from an app opened by a keyboard's button: sends its data to the bot and closes |
| `web_app_invoke_custom_method` ● | The bot's cloud storage at Telegram |
| `web_app_check_location`, `web_app_request_location` ● | Asks; the user picks a place on the map and confirms it. There is no location service, and nothing is remembered |
| `web_app_read_text_from_clipboard` ● | Asks every time, then gives the text copied last |
| `web_app_request_file_download` ● | Telegram checks the address (`checkWebAppFileDownload`), then asks with the file's name and site; saved in Downloads under a cleaned name, never opened. https only, also after redirections |
| `web_app_request_fullscreen`, `web_app_exit_fullscreen` | Asks once per window; Escape always leaves, and the page does not hear it |
| `web_app_share_to_story` ● | Asks, fetches the picture or video and opens it in the story editor, where the user posts it |
| `web_app_set_emoji_status` ● | Asks, naming the emoji; needs Premium |
| `web_app_request_emoji_status_access` ● | Asks, then lets the bot change the emoji status |
| `web_app_send_prepared_message` ● | Asks; the choice of a chat sends the bot's message there |
| `web_app_request_chat` ● | People, a chat or a new bot, with the dialogs of the keyboard's keys |
| `web_app_open_invoice` ● | The invoice in the main window, one at a time; the page hears `paid`, `cancelled`, `failed` or `pending` (no answer came) |
| `web_app_device_storage_*` ● | Up to 5 MB of the page's own texts in `<bot id>/storage.json` |
| `web_app_secure_storage_*` ● | Ten texts, 1 MB in all, for each bot and account in one item of the desktop's keyring (`WebAppSecrets`); a keyring that the user does not unlock is asked about once per start. Nothing can be restored from another account |
| `web_app_open_scan_qr_popup`, `web_app_close_scan_qr_popup` ● | Asks, then opens the camera window in AlkuGram; each code it reads (`QRCodeReader`) goes to the page until one of them closes it |
| `web_app_switch_inline_query` ● | Puts "@bot text" in the field, after choosing a chat when the page asks for that |

Not there: biometrics (AlkuGram's passcode could guard a page's token, but the page would be told that this computer has a
fingerprint or face reader, which is not so), sensors, a shortcut on the home screen. Pages get the answer for "not
supported".

Games open in the same window, without the bridge. Two events count, from the game's site: `share_score` asks, then sends
the game's message with the score to the chosen chats (`in_game_share`); `share_game` puts the game's link in a chat's field.
