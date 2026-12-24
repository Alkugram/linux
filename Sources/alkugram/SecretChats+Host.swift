import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// Secret chats: starting one (the new chat menu, a profile), the key's picture, the self-destruct timer, the question about
/// link previews, ending one. They exist only in an account whose database is encrypted (Encryption+Host).
/// Demo mode: --demo-secret <empty|ready|waiting|closed> adds one with Lena (chat -1999999999000) in that state.
func installSecretChats(_ app: AppContext, profile: ProfileLibrary) {
    secretChatsHost = SecretChatsHost(app, profile)
    if let demo = app.demo { DemoSecretChats.install(demo.server, account: app.account, state: app.option("--demo-secret")) }
}
private(set) var secretChatsHost: SecretChatsHost?

final class SecretChatsHost {
    private let app: AppContext
    private let profile: ProfileLibrary
    private var strings: Strings { app.strings }
    private var store: Store { app.account.store }
    private var asking = false

    init(_ app: AppContext, _ profile: ProfileLibrary) {
        self.app = app
        self.profile = profile
        let account = app.account
        account.secretLinkPreviews = LocalSettings.shared.bool(LocalSettings.secretPreviews)
        let changed = LocalSettings.shared.onChange
        LocalSettings.shared.onChange = { key in
            changed?(key)
            if key == LocalSettings.secretPreviews { account.secretLinkPreviews = LocalSettings.shared.bool(key) }
        }
        let act = profile.onAction
        profile.onAction = { [weak self] id, chat in
            switch id {
            case "secretChat": self?.start(with: chat)
            case "secretKey": self?.showKey(chat)
            case "deleteSecret": app.pane.onDeleteChat?(chat)
            default: act?(id, chat)
            }
        }
        app.pane.field.onChange { [weak self] in self?.askAboutPreviews($0.text) }
        let raw = account.onRawUpdate
        account.onRawUpdate = { [weak self] update in
            raw?(update)
            guard ["updateSecretChat", "updateNewMessage", "updateDeleteMessages", "updateChatMessageAutoDeleteTime"].contains(update.type) else { return }
            // After the store has it: the header, the list's words, the row with the key.
            DispatchQueue.main.async { self?.refresh(update) }
        }
    }

    private func refresh(_ update: TDObject) {
        if update.type == "updateSecretChat" {
            profile.update()
            app.account.onChange?("updateChatLastMessage")
        }
        if app.pane.isSecret { app.pane.update() }
    }

    // MARK: - Starting

    /// Secret chats are kept only in an encrypted database: says so and shows where to encrypt it.
    @MainActor private func isPossible() async -> Bool {
        if app.demo != nil ? !["off", "unfinished"].contains(encryption?.state ?? "") : app.account.isEncrypted { return true }
        if await app.modals.confirm(title: strings("AlkuGram.Secret.NeedsEncryption", fallback: "Encrypt Your Data First"),
                                    text: strings("AlkuGram.Secret.NeedsEncryptionText", fallback: "Secret chats are kept only on this computer, so AlkuGram stores them only in an encrypted database."),
                                    ok: strings("AlkuGram.Secret.OpenSettings", fallback: "Open Settings")) {
            app.openSettings("privacy")
            app.settings.openSecurityPage("passcode")
        }
        return false
    }

    /// New Secret Chat in the new chat menu: a contact, then the question.
    func pick() {
        Task { @MainActor in
            guard await isPossible() else { return }
            let request = PeerPickerRequest(title: strings("Compose.Select.SecretChat", fallback: "Secret Chat"), source: .contacts, kinds: .users, limit: 1)
            guard let user = await app.pickers.pick(request)?.first else { return }
            await ask(user)
        }
    }

    func start(with user: Int64) {
        Task { @MainActor in if await isPossible() { await ask(user) } }
    }

    @MainActor private func ask(_ user: Int64) async {
        let name = store.users[user]?.name ?? ""
        guard await app.modals.confirm(title: strings("PeerInfo.Confirm.SecretChat.Header", fallback: "Secret Chat"),
                                       text: strings.filled("PeerInfo.Confirm.StartSecretChat", [name], fallback: "Are you sure you want to start a secret chat with \"%@\"?")
                                        + "\n\n" + strings("AlkuGram.Secret.Screenshots", fallback: "It opens only on this computer. AlkuGram for Linux can't prevent screenshots or tell either of you about them."),
                                       ok: strings("PeerInfo.Confirm.SecretChat.OK", fallback: "Start")) else { return }
        do {
            let chat = try await app.account.startSecretChat(with: user)
            print("alkugram: secret chat \(chat)")
            app.openChat(chat)
            app.pane.update()
        } catch {
            print("alkugram: secret chat: \(error)")
            let premium = (error as? TDError)?.message.contains("PREMIUM") == true
            app.modals.info(text: premium ? strings.filled("Chat.SecretChat.PremiumRequired", [name], fallback: "%@ only accepts secret chats from contacts and Premium users.") : peerError(error, strings))
        }
    }

    // MARK: - The key

    func showKey(_ chat: Int64) {
        guard let key = store.secretKey(chat), let user = store.secretChat(chat)?.int("user_id") else { return }
        SecretKeyImage.shown = key
        let person = store.users[user]?.raw, scale = app.window.backingScaleFactor
        app.modals.open("peerinfo.secretkey", width: 440, libraries: ["secretChatKey"], implement: { libraries in
            libraries.implementSource("secretChatKey.state") { _, _, update in
                update(.record([
                    "sha1": .list(key.sha1.map { .int(Int($0)) }), "sha256": .list(key.sha256.map { .int(Int($0)) }), "scale": .double(Double(scale)),
                    "peer": .record(["firstName": .string(person?.string("first_name") ?? ""), "lastName": .string(person?.string("last_name") ?? ""), "phone": .string(""), "anonymous": .bool(false)]),
                ]))
                return {}
            }
        }) { _ in SecretKeyImage.shown = nil }
    }

    // MARK: - The timer

    func openTimer(at corner: CGPoint?) {
        guard let chat = app.pane.chatId, store.secretChat(chat) != nil else { return }
        let now = Int(store.chats[chat]?.raw.int("message_auto_delete_time") ?? 0)
        func item(_ seconds: Int) -> MenuItem { MenuItem("t\(seconds)", "", ServiceText.period(seconds) + (seconds == now ? " ✓" : "")) }
        var items: [MenuItem] = now == 0 ? [] : [MenuItem("t0", "SecretTimer.Off", "Off"), .separator]
        for (unit, values) in SecretTimer.values where values.count > 1 { items.append(MenuItem(unit, "", ServiceText.period(values[0]) + " – " + ServiceText.period(values.last!), submenu: true)) }
        items.append(item(SecretTimer.values.last!.seconds[0]))
        let width: CGFloat = 220
        func point(_ count: Int) -> CGPoint? { corner.map { CGPoint(x: $0.x - width + 40, y: $0.y - CGFloat(count) * 28 - 16) } }
        app.showMenu(items, at: point(items.count)) { [weak self] picked in
            guard let self else { return }
            if let seconds = Int(picked.dropFirst()) { self.setTimer(chat, seconds); return }
            guard let values = SecretTimer.values.first(where: { $0.unit == picked })?.seconds else { return }
            self.app.showMenu(values.map(item), at: point(values.count)) { [weak self] in self?.setTimer(chat, Int($0.dropFirst()) ?? 0) }
        }
    }

    private func setTimer(_ chat: Int64, _ seconds: Int) {
        app.account.client.send(TDObject("setChatMessageAutoDeleteTime", ["chat_id": chat, "message_auto_delete_time": seconds])) { [weak self] result in
            guard result.type == "error", let self else { return }
            self.app.modals.toast(self.strings("UnknownError", fallback: "An error occurred."))
        }
    }

    // MARK: - Link previews

    /// The first link typed in a secret chat: the Mac's question, once. Until it is answered links go without a preview.
    private func askAboutPreviews(_ text: String) {
        guard !asking, app.pane.isSecret, LocalSettings.shared.value(LocalSettings.secretPreviews) == nil,
              text.range(of: "https?://[^\\s]+\\.[^\\s]{2,}|\\bt\\.me/[^\\s]+", options: .regularExpression) != nil else { return }
        asking = true
        app.modals.openAlert(title: strings("Chat.SecretChat.Preview.Header", fallback: "Secret Chat"),
                             text: strings("Chat.SecretChat.Preview.Text", fallback: "Would you like to enable extended link previews in Secret Chats? Note that link previews are generated on Telegram servers."),
                             buttons: [.init("no", strings("Chat.SecretChat.Preview.NO", fallback: "NO")), .init("yes", strings("Chat.SecretChat.Preview.OK", fallback: "YES"))]) { [weak self] button, _ in
            self?.asking = false
            if let button { LocalSettings.shared.set(LocalSettings.secretPreviews, button == "yes") }
            self?.app.pane.field.focus()
        }
    }
}
