# Plugins

AlkuGram's plugins as AlkuGram for macOS has them: JavaScript files (`.js`, header `// @name`) and exteraGram-style Python
files (`.plugin`). The reference for authors is `telegram-ios/docs/alkugram-plugins/PLUGIN_API.md` in the Mac's tree; this
note says how it is built here, what each call needs of TDLib and what does not work.

Mac sources: `packages/AlkuGram/Sources/AlkuGram/AlkuGramPlugins.swift` (the JavaScript host), `AlkuGramPythonPlugins.swift`,
`AlkuGramPythonRuntime.swift`, `AlkuGramPythonSources.swift` (Python), `AlkuGramPocketPy` (the interpreter);
`SettingsUI/AlkuGramSettingsController.swift` (the page). The safety check before installing is the iPhone's
`AlkuGramPluginScanner.swift`: the document promises it, the Mac does not have it.

## How it runs

On the Mac plugins run inside the client. Here each enabled plugin has a process of its own, `alkugram-plugin-host`, which
has nothing worth taking and nothing to do harm with:

```
alkugram (main thread)                         alkugram-plugin-host, one per plugin
  PluginManager  ── JSON lines over a pipe ──▶   JavaScriptCore or pocketpy, the plugin's code
    asks the permission for every call   ◀──     every call of the API is a message to the client
    sends, reacts, fetches, shows
```

- Before it reads the plugin's code the host closes every other file, empties its environment and locks itself in with
  seccomp: no opening files, no sockets, no programs, no signals to others, no executable memory. The list is of what is
  allowed; if it cannot be set, the plugin does not run. All it can do is talk over the pipe.
- The client's side (`PluginManager`) trusts nothing that comes over the pipe: it checks the permission, the chat and the
  size of each message, and slows down a plugin that floods.
- A plugin that hangs (5 s in one call; Python's own limits, 2 to 20 s, come first), takes more than 512 MB, or crashes
  ends only its process. It is switched off, and the page and a notice say why.
- `libjavascriptcoregtk-6.0.so.1` (it comes with WebKitGTK 6.0, which mini apps use) is opened at run time by the host.
  Without it JavaScript plugins say what to install; Python ones need nothing.

## Rules

- Nothing runs before it is installed in the install window and enabled. The window shows the name, version and author, where
  the file came from (a path, or the chat and the sender), what the plugin may do, the servers named in its code, and the
  safety check's findings.
- What it may do is read from the code and then kept: a call that the window did not show (hidden behind `eval` or built from
  pieces) is refused, and the plugin's row says so.
- The installed file's SHA-256 is kept too. A file changed on disk or copied in by hand does not run: switching it on opens
  the install window.
- Secret chats, quick replies' rooms and Telegram's service chats (sign-in codes) do not exist for plugins: no hook, no menu
  item, no incoming message, no composer, no sending.
- `fetch` and `requests` reach the internet only: addresses of this computer and of the local network are refused, also after
  a redirect (checked when the connection is made). No cookies, no saved passwords, no proxy: neither the system's nor AlkuGram's own.
- A plugin sends at most 20 messages a minute and sets as many reactions; more is refused and said.
- Shots of a real account (`--shot` without `--demo`) start no plugin.

| Permission | Calls |
| --- | --- |
| See and change the text you send | `onOutgoing`, `on_send_message_hook` |
| Read incoming messages | `onIncoming` |
| Items in the message menu (sees the message you pick) | `addMessageAction`, `add_menu_item` |
| Send messages as you | `sendMessage`, `send_text`, `send_message` |
| Set reactions as you | `react` |
| Read and change the message field | `getInputText`, `setInputText` |
| Internet | `fetch`, `requests` |
| Notifications | `notify` |
| Write to the clipboard | `copy`, `copy_to_clipboard` |

Without a permission, as they reach nothing: toasts, dialogs, settings, storage, timers, `console.log`.

## The API

Ids: `chat.id`, `chatId` and `fromId` are TDLib's chat ids (a user's id, `-id` of a small group, `-100…` of a channel), which is
what Python plugins get on the Mac as well. JavaScript plugins there get Postbox's number; the document tells authors to pass ids
back unchanged, so both work. Message ids are the server's (TDLib's divided by 2^20), as on the Mac and in links.

| Call | Here |
| --- | --- |
| `AlkuGram.onOutgoing(fn, {timeout})` | `ChatPaneLibrary.submit`: whatever is typed and sent, with its reply, topic, comments, silent, schedule. Runs without stopping the window; sends stay in order. A long text cut in parts or sent as `.txt`, and Send Several Times, are seen once, as written. Edits, captions, stickers and rooms go past it, as on the Mac |
| `onIncoming(fn)` | `updateNewMessage`, not outgoing; muted chats too |
| `addMessageAction(title, fn)` | the message menu, with the Mac's icon |
| `sendMessage(chatId, text, replyToId)` | `sendMessage`; not run through the hook again |
| `react(chatId, messageId, emoji)` | the Mac replaces the user's reactions; TDLib has `addMessageReaction` and `removeMessageReaction`: the old ones are taken off first. An empty emoji takes them off |
| `getInputText()`, `setInputText(text, chatId)` | the open chat's field |
| `toast`, `copy`, `ui.alert`, `ui.confirm`, `ui.prompt` | `app.modals` |
| `notify(title, text)` | `org.freedesktop.Notifications`; while the passcode is on, only the plugin's name |
| `storage`, `getSetting`, `setSetting` | `plugins/storage/<id>.json`, up to 1 MB |
| `settings(rows or fn)` | works here (rows of the document); the Mac ignores it for JavaScript |
| `fetch`, `setTimeout`, `clearTimeout`, `sleep`, `console.log` | as on the Mac; a response is at most 8 MB |
| `platform` | `"linux"` |
| Python: `BasePlugin`, `ui.settings`, `ui.bulletin`, `client_utils.send_text/send_message`, `requests`, `re`, `hashlib`, `threading`, `android_utils` | the Mac's own Python sources (`scripts/sync-mac-plugins.sh`); one line of `hashlib` is put right as it loads, `sha256(text.encode())` fails on the Mac |

## Not here

- `sendRequest`, `send_request` (any Telegram method as the user) and what stands on it: `edit_message`, `send_text` with
  `parse_mode="html"`, `peer_object`. The Mac answers with an error too. It would also give a plugin the account's sessions,
  password and Stars. The callback gets an error.
- `setKeepReply`, `keepAlive`, `settingsLoom`, `ui.openMenu`, `ui.openSettings`, `ui.openLoom`, `ui.setFestive` and the other visual
  effects, the player: no-ops, as on the Mac.
- `registerProvider`, `openAuth` and the rest of the iPhone's music API: they need the phone's player.
- Android's and Java's modules: such a plugin fails to load with the Mac's explanation.
- The plugin catalogue: it needs AlkuGram's service, which nothing here contacts.

## Files

`~/.local/share/AlkuGram/plugins` (0700): `<id>.js`, `<id>.plugin`, `plugins.json` (what is enabled, and what was agreed to: hash,
permissions, where from), `storage/<id>.json`. Plugins never see the folder: the client reads and writes it for them.

## The code

| File | What |
| --- | --- |
| `AlkuPluginKit` | what both sides share: the header (`PluginInfo`), `PluginPermission`, the pipe, the limits, the check of the code (`PluginScan`) |
| `AlkuPlugins` | the client's side: `PluginManager`, `PluginProcess`, `PluginStore`, `PluginNetwork` (over `CAlkuFetch`, the system's libcurl) |
| `alkugram-plugin-host` | the process: `JavaScriptEngine` with `Prelude`, `PythonEngine`; `CAlkuPlugins` has the cage and JavaScriptCore, `CAlkuPocketPy` the interpreter |
| `alkugram/Plugins+Host.swift` | the window: the composer's hook (`pane.onOutgoingText`), the message menu, the page, the install and settings windows |

`alkugram-plugin-host` lies beside `alkugram` (`ALKUGRAM_PLUGIN_HOST` names another); `alkugram-plugin-host --probe` says what the
cage lets through, which must be nothing. A new system call goes into the list in `cage.c` only if it reaches nothing outside.

Demo: `--plugin a.js,b.plugin` installs and starts files, `--plugin-offer <file>` shows the install window, `--plugin-doc <file>` puts a
message with the file into the open chat, `--plugin-settings <id>` opens the settings, `--plugin-log` prints what plugins log.
Samples: `docs/plugin-samples` (`hostile.js` is meant to be stopped). Tests: `Tests/AlkuPluginsTests` runs real processes, good and
hostile; `PluginHookTests` checks the composer.
