import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The Edit page of a bot the account owns, as the Mac's profile of one in its editing state (UserInfoEntries): photo,
/// name, the two texts, usernames, previews; its commands and settings (who may use it too) are @BotFather's, whose
/// chat opens with Start to press. The bot's token is neither asked for nor shown.
public final class AdminBotPage: AdminPage {
    private var texts: Account.BotTexts?
    private var info: TDObject?
    private var previews: Int?

    init(_ admin: Admin, _ bot: Int64) {
        super.init(admin, bot, "alkugram.admin.bot", ["adminBot"])
        title = strings("Navigation.Edit", fallback: "Edit")
    }

    private var hasApp: Bool { account.store.users[chat]?.raw.object("type")?.bool("has_main_web_app") == true }

    override func start() {
        run { [self] in
            do { texts = try await account.botTexts(chat) } catch { admin.fail(error); admin.pop(self); return }
            update()
            info = try? await account.client.request(TDObject("getUserFullInfo", ["user_id": chat])).object("bot_info")
            if hasApp { previews = try? await account.botPreviews(chat).count }
            update()
        }
    }
    /// The previews page closed over this one.
    func count(_ previews: Int) { self.previews = previews; update() }

    static let links: [(id: String, field: String, key: String)] = [("intro", "edit_description_media_link", "PeerInfo.BotEdit.Intro"), ("commands", "edit_commands_link", "PeerInfo.BotEdit.Commands"),
                                                                     ("settings", "edit_settings_link", "PeerInfo.BotEdit.Settings")]

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "adminBot.state") { [unowned self] in
            guard let texts else { return .record(["ready": .bool(false)]) }
            func row(_ id: String, _ title: String, _ value: String = "") -> Value { .record(["id": .string(id), "title": .string(title), "value": .string(value)]) }
            var own = [row("usernames", strings("PeerInfo.BotEdit.Username"), "@" + admin.username(chat))]
            if hasApp { own.append(row("previews", strings("AlkuGram.Bot.Previews"), previews.map { $0 > 0 ? "\($0)" : "" } ?? "")) }
            return .record([
                "ready": .bool(true), "photo": .string(admin.avatar(chat, 100)), "name": .string(texts.name), "about": .string(texts.about), "description": .string(texts.description),
                "own": .list(own), "father": .list(Self.links.filter { info?.object($0.field) != nil }.map { row($0.id, strings($0.key)) }),
                "fatherInfo": .string(strings("PeerInfo.BotEdit.Info").replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]()", with: "") + " " + strings("AlkuGram.Bot.Access")),
            ])
        }
        action(libraries, "adminBot.open") { [weak self] args in self?.open(Self.text(args, 0)) }
        action(libraries, "adminBot.photo") { [weak self] _ in self?.photo() }
        answering(libraries, "adminBot.save") { [weak self] args in
            [.bool(await self?.save(Account.BotTexts(name: Self.text(args, 1), about: Self.text(args, 2), description: Self.text(args, 3))) ?? false)]
        }
    }

    func open(_ id: String) {
        switch id {
        case "usernames": admin.push(AdminBotUsernamesPage(admin, chat))
        case "previews": admin.push(AdminBotPreviewsPage(admin, chat, over: self))
        default:
            guard let field = Self.links.first(where: { $0.id == id })?.field, let link = info?.object(field) else { return }
            run { [self] in
                do {
                    let url = try await account.client.request(TDObject("getInternalLink", ["type": link.fields, "is_http": true])).string("url")
                    if let url { admin.onOpenLink?(url) }
                } catch { admin.fail(error) }
            }
        }
    }

    @MainActor func save(_ new: Account.BotTexts) async -> Bool {
        guard let old = texts, !new.name.isEmpty else { return false }
        var saved = true
        do { try await account.setBotTexts(chat, new, from: old) } catch { admin.fail(error); saved = false }
        // Of three changes some may have passed.
        texts = saved ? new : (try? await account.botTexts(chat)) ?? old
        update()
        admin.onChanged?(chat)
        return saved
    }

    private func photo() {
        var items = [MenuItem("choose", "Peer.CreatePeer.Context.UpdatePhoto", "Update Photo", icon: "menu_shared_media")]
        if account.store.users[chat]?.raw.object("profile_photo") != nil { items += [.separator, MenuItem("remove", "Peer.CreatePeer.Context.RemovePhoto", "Remove Photo", destructive: true, icon: "menu_delete")] }
        admin.onMenu?(items) { [weak self] picked in
            guard let self else { return }
            if picked == "remove" {
                self.run {
                    let what = self.strings("Peer.CreatePeer.Context.RemovePhoto", fallback: "Remove Photo")
                    if await self.admin.confirm(what + "?", "", ok: self.strings("Modal.Delete", fallback: "Delete")) { await self.setPhoto(nil) }
                }
                return
            }
            self.admin.onPickPhoto?(nil) { photo in if let photo { self.run { await self.setPhoto(photo) } } }
        }
    }
    @MainActor func setPhoto(_ photo: PhotoFile?) async {
        do { try await account.setBotPhoto(chat, photo?.input()) } catch { admin.fail(error) }
        update()
        admin.onChanged?(chat)
    }
}

/// The Mac's list of a bot's usernames: which are active, and in what order.
final class AdminBotUsernamesPage: AdminPage {
    init(_ admin: Admin, _ bot: Int64) { super.init(admin, bot, "peer.editbotusername", ["usernames", "navigate"]) }

    private var names: TDObject? { account.store.users[chat]?.raw.object("usernames") }
    private var items: [Value] {
        func list(_ key: String, _ active: Bool) -> [Value] {
            (names?.strings(key) ?? []).map { .record(["username": .string($0), "active": .bool(active), "editable": .bool($0 == names?.string("editable_username"))]) }
        }
        return list("active_usernames", true) + list("disabled_usernames", false)
    }

    override func install(into libraries: LoomLibraries) {
        source(libraries, "usernames.list") { [unowned self] in .record(["username": .string(admin.username(chat)), "items": .list(items)]) }
        action(libraries, "navigate.link") { [weak self] args in self?.admin.onOpenLink?(Self.text(args, 0)) }
        action(libraries, "usernames.setActive") { [weak self] args in
            self?.change { me in try await me.account.setBotUsernameActive(me.chat, Self.text(args, 0), Self.flag(args, 1)) }
        }
        action(libraries, "usernames.reorder") { [weak self] args in
            let active = self?.names?.strings("active_usernames") ?? [], order = Self.strings(args, 0).filter(active.contains)
            guard Set(order) == Set(active) else { return } // TDLib wants them all
            self?.change { me in try await me.account.reorderBotUsernames(me.chat, order) }
        }
    }

    /// The document has shown the change already: a refusal gives it the list as it was.
    private func change(_ body: @escaping @MainActor (AdminBotUsernamesPage) async throws -> Void) {
        let before = Value.list(items)
        run { [self] in
            let attempted = view?.runtime.value(of: "items") ?? .null
            do { try await body(self) } catch {
                admin.fail(error)
                _ = view?.handle("usernamesMutationFailed", [attempted, before])
            }
        }
    }
}

/// The pictures and videos on a bot's page: added (through the story editor, which makes the upright picture Telegram
/// wants), replaced, moved by dragging, deleted after a question.
final class AdminBotPreviewsPage: AdminPage {
    private var previews: [TDObject]?
    private var busy = false
    private weak var editor: AdminBotPage?

    init(_ admin: Admin, _ bot: Int64, over editor: AdminBotPage?) {
        self.editor = editor
        super.init(admin, bot, "alkugram.admin.previews", ["adminPreviews"])
        title = strings("AlkuGram.Bot.Previews")
    }

    private var limit: Int { account.store.options["bot_media_preview_count_max"].flatMap { TDObject(["v": $0]).int("v") }.map { Int($0) } ?? 12 }
    /// The file that names a preview to TDLib: the video, or the photo's largest size.
    static func file(_ preview: TDObject) -> Int64? {
        let content = preview.object("content")
        return content?.object("video")?.object("video")?.int("id") ?? content?.object("photo")?.objects("sizes").last?.object("photo")?.int("id")
    }

    override func start() { run { [self] in await reload() } }
    @MainActor private func reload() async {
        do { previews = try await account.botPreviews(chat) } catch { admin.fail(error); if previews == nil { admin.pop(self); return } }
        editor?.count(previews?.count ?? 0)
        update()
    }

    override func install(into libraries: LoomLibraries) {
        source(libraries, "adminPreviews.state") { [unowned self] in
            guard let previews else { return .record(["ready": .bool(false)]) }
            return .record([
                "ready": .bool(true), "busy": .bool(busy), "full": .bool(previews.count >= limit), "info": .string(strings.filled("AlkuGram.Bot.PreviewsInfo", "\(limit)")),
                "items": .list(previews.compactMap { preview in
                    guard let file = Self.file(preview) else { return nil }
                    let content = preview.object("content"), length = Int((content?.object("video")?["duration"] as? NSNumber)?.doubleValue.rounded() ?? 0)
                    let video = content?.type == "storyContentVideo"
                    return .record(["id": .string("\(file)"), "date": .string(admin.date(preview.int("date") ?? 0)),
                                    "title": .string(strings(video ? "AlkuGram.Bot.Video" : "AlkuGram.Bot.Photo") + (length > 0 ? String(format: ", %d:%02d", length / 60, length % 60) : "")),
                                    "image": .string(admin.tile?(TDObject(["poster_chat_id": chat, "id": file, "content": content?.fields ?? [:]])) ?? "")])
                }),
            ])
        }
        action(libraries, "adminPreviews.add") { [weak self] _ in self?.pick(nil) }
        action(libraries, "adminPreviews.menu") { [weak self] args in
            guard let self, let file = Int64(Self.text(args, 0)) else { return }
            self.admin.onMenu?([MenuItem("replace", "RichTextEditor.Replace", "Replace", icon: "menu_replace"), .separator, MenuItem("delete", "Modal.Delete", "Delete", destructive: true, icon: "menu_delete")]) { [weak self] in
                if $0 == "replace" { self?.pick(file) } else { self?.delete(file) }
            }
        }
        action(libraries, "adminPreviews.reorder") { [weak self] args in
            guard let self, let previews = self.previews else { return }
            let order = Self.strings(args, 0).compactMap { Int64($0) }, known = previews.compactMap(Self.file)
            guard order != known, order.count == known.count, Set(order) == Set(known) else { return }
            self.previews = order.compactMap { id in previews.first { Self.file($0) == id } }
            self.change { try await $0.account.reorderBotPreviews($0.chat, order) }
        }
    }

    /// Changes and reads the list again, whatever came of it.
    private func change(_ body: @escaping @MainActor (AdminBotPreviewsPage) async throws -> Void) {
        guard !busy else { return }
        busy = true
        update()
        run { [self] in
            do { try await body(self) } catch { admin.fail(error) }
            busy = false
            await reload()
        }
    }

    private func pick(_ file: Int64?) {
        guard !busy, file != nil || (previews?.count ?? 0) < limit else { return }
        admin.onPickPreview? { [weak self] draft in self?.put(draft, for: file) }
    }
    func put(_ draft: StoryDraft, for file: Int64?) {
        change { page in
            let written = await withCheckedContinuation { done in DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: draft.media.wait()) } }
            guard written else { throw TDError(code: 500, message: "the file was not written") }
            try await page.account.putBotPreview(page.chat, draft.content, for: file)
        }
    }
    private func delete(_ file: Int64) {
        run { [self] in
            guard await admin.confirm(strings("AlkuGram.Bot.DeletePreview"), "", ok: strings("Modal.Delete", fallback: "Delete")) else { return }
            change { try await $0.account.deleteBotPreviews($0.chat, [file]) }
        }
    }
}

extension Admin {
    public func editBot(_ bot: Int64) {
        guard account.ownsBot(bot) else { return }
        push(AdminBotPage(self, bot))
    }
}
