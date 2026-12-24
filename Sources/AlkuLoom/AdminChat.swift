import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import TDClient

// What a chat allows and is tied to: reactions, the discussion group, the group's stickers.

/// Reactions (alkugram.admin.reactions.loom).
public final class AdminReactionsPage: AdminPage {
    private struct Choice: Equatable { var mode = "all", keys: [String] = [], maximum = 11, stars = false }
    private var saved = Choice(), choice = Choice()
    private var ready = false, level: Int?
    private var loading = false
    /// Telegram's emoji reactions, for a chat that allowed all so far.
    private var emojis: [String] { let active = account.store.activeReactions; return active.isEmpty ? ["❤", "👍", "👎", "🔥", "🥰", "👏", "😁", "🤔", "🤯", "😱", "🎉", "🤩", "🙏", "👌"] : active }
    private var limit: Int { Int((account.store.options["reactions_uniq_max"] as? NSNumber)?.intValue ?? 11) }

    init(_ admin: Admin, _ chat: Int64) { super.init(admin, chat, "alkugram.admin.reactions", ["adminReactions"]) }

    /// "All", "Disabled", "4/70": the row's value.
    static func value(_ raw: TDObject?, strings: Strings, of total: Int) -> String {
        guard let raw else { return "" }
        if raw.type == "chatAvailableReactionsAll" { return strings("PeerInfo.Reactions.All") }
        let count = raw.objects("reactions").count
        return count == 0 ? strings("PeerInfo.Reactions.Disabled") : strings.filled("PeerInfo.Reactions.Part", "\(count)", "\(max(count, total))")
    }

    override func start() {
        let raw = account.store.chats[chat]?.raw.object("available_reactions"), isChannel = rights?.isChannel == true
        let keys = (raw?.objects("reactions") ?? []).compactMap { MessageReactions.key($0) }
        let most = Int(raw?.int("max_reaction_count") ?? 0)
        saved.maximum = most > 0 ? min(most, limit) : limit
        saved.stars = full?.bool("has_paid_reactions") ?? false || account.chatRights(chat).flatMap { account.store.supergroups[$0.groupId]?.bool("has_paid_reactions") } ?? false
        if raw?.type == "chatAvailableReactionsSome" {
            saved.mode = keys.isEmpty ? "none" : "some"
            saved.keys = keys
        } else {
            // A channel has no All: the Mac fills its field with every emoji.
            saved.mode = isChannel ? "some" : "all"
            saved.keys = isChannel ? emojis : Array(emojis.prefix(2))
        }
        choice = saved
        if choice.keys.isEmpty { choice.keys = isChannel ? emojis : Array(emojis.prefix(2)); saved.keys = choice.keys }
        ready = true
        update()
        guard rights?.kind != .basicGroup else { return }
        run { [self] in
            level = (try? await account.boostStatus(chat))?.int("level").map { Int($0) }
            update()
        }
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "adminReactions.state") { [unowned self] in
            let isChannel = rights?.isChannel == true
            return .record([
                "ready": .bool(ready), "channel": .bool(isChannel), "mode": .string(choice.mode), "limit": .int(limit), "maximum": .int(choice.maximum), "changed": .bool(choice != saved),
                "keys": .list(choice.keys.map { key in
                    let custom = MessageReactions.customId(key)
                    return .record(["key": .string(key), "title": .string(custom == nil ? key : "⭐"), "media": .string(custom.map { CustomEmoji.media($0) } ?? CustomEmoji.stillReactionPrefix + key)])
                }),
                "stars": isChannel ? .bool(choice.stars) : .null, "level": level.map { .int($0) } ?? .null, "custom": .int(choice.keys.filter { MessageReactions.customId($0) != nil }.count),
            ])
        }
        action(libraries, "adminReactions.setMode") { [weak self] args in self?.choice.mode = Self.text(args, 0); self?.update() }
        action(libraries, "adminReactions.setMaximum") { [weak self] args in
            guard let self, let count = Self.number(args, 0), (1...self.limit).contains(count) else { return }
            self.choice.maximum = count
            self.update()
        }
        action(libraries, "adminReactions.toggle") { [weak self] args in self?.toggle(Self.text(args, 0)) }
        action(libraries, "adminReactions.pick") { [weak self] _ in
            guard let self, let view = self.view else { return }
            self.admin.onPickReaction?(self.emojis, Set(self.choice.keys), view, "add-title") { [weak self] in self?.toggle($0) }
        }
        action(libraries, "adminReactions.link") { [weak self] args in self?.admin.onOpenLink?(Self.text(args, 0).isEmpty ? "https://t.me/stickers" : Self.text(args, 0)) }
        answering(libraries, "adminReactions.save") { [weak self] _ in [.bool(await self?.save() ?? false)] }
    }

    func toggle(_ key: String) {
        if key == "stars" { choice.stars.toggle() } else if choice.keys.contains(key) { choice.keys.removeAll { $0 == key } } else { choice.keys.append(key) }
        update()
    }

    @MainActor private func save() async -> Bool {
        guard rights?.canChangeInfo == true, !loading else { return false }
        loading = true
        defer { loading = false }
        let new = choice
        do {
            let list: [[String: Any]]? = new.mode == "all" ? nil : (new.mode == "none" ? [] : new.keys.map { MessageReactions.type($0) })
            try await account.setReactions(chat, list, limit: new.maximum)
            let stars = new.stars && new.mode != "none"
            if stars != saved.stars { try await account.setPaidReactions(chat, stars) }
        } catch {
            // Custom emoji need boosts.
            if (error as? TDError)?.message.contains("BOOSTS_REQUIRED") == true, let status = try? await account.boostStatus(chat) {
                admin.openBoost(chat, status, target: ("channelReactions", new.keys.filter { MessageReactions.customId($0) != nil }.count))
            } else { admin.fail(error) }
            return false
        }
        saved = new
        await admin.reload(chat)
        admin.onChanged?(chat)
        return true
    }
}

/// The discussion group of a channel, or the channel of a group (channel.discussion.loom).
public final class AdminDiscussionPage: AdminPage {
    private var groups: [Int64] = [], linkedIsPrivate: [Int64: Bool] = [:]

    init(_ admin: Admin, _ chat: Int64) {
        super.init(admin, chat, "channel.discussion", ["discussion", "navigate", "peers"])
        state = ["isChannel": .bool(rights?.isChannel == true), "peerId": .string("\(chat)"), "peerTitle": .string(admin.title(chat))]
        title = strings(rights?.isChannel == true ? "PeerInfo.Discussion" : "PeerInfo.LinkedChannel")
    }

    private var linked: Int64 { full?.int("linked_chat_id") ?? 0 }

    override func start() {
        run { [self] in
            if linked != 0 { await admin.load([linked]) }
            if rights?.isChannel == true { groups = (try? await account.discussionCandidates()) ?? [] }
            update()
        }
    }

    override public func install(into libraries: LoomLibraries) {
        installPeers(libraries)
        source(libraries, "discussion.available") { [unowned self] in .list(groups.map { .string("\($0)") }) }
        source(libraries, "discussion.linked") { [unowned self] in
            guard full != nil else { return .null }
            let other = linked == 0 ? nil : account.chatRights(linked)
            return .record(["id": .string(linked == 0 ? "" : "\(linked)"), "channel": .bool(other?.isChannel == true || linked != 0 && rights?.isChannel != true), "mainCanPin": .bool(rights?.canPin == true), "linkedCanPin": .bool(other?.canPin == true)])
        }
        libraries.implement("discussion.wordPrefix") { args in
            let title = Self.text(args, 0).lowercased(), query = Self.text(args, 1).lowercased()
            return .bool(title.hasPrefix(query) || title.components(separatedBy: " ").contains { $0.hasPrefix(query) })
        }
        libraries.implementAction("discussion.confirmLink") { [weak self] args, call in
            defer { call.reply() }
            guard let self, let group = Int64(Self.text(args, 0)) else { return }
            let page = AdminPage(self.admin, self.chat, "channel.discussion.set", [])
            page.state = ["channel": self.peer(self.chat), "group": self.peer(group)]
            self.openModal(page) { if $0 == .bool(true) { call.send("linkAccepted", [.string("\(group)")]); LoomTransaction.flush() } }
        }
        libraries.implementAction("discussion.createGroup") { [weak self] args, call in
            self?.admin.onCreateGroup?(Self.text(args, 0)) { id in call.send("groupCreated", [.string("\(id)")]); LoomTransaction.flush() }
            call.reply()
        }
        libraries.implementAction("discussion.setLink") { [weak self] args, call in
            defer { call.reply() }
            guard let self, let channel = Int64(Self.text(args, 0)) else { return }
            Task { @MainActor in
                let (result, group) = await self.link(channel, Int64(Self.text(args, 1)) ?? 0, history: Self.flag(args, 2))
                call.send("linkFinished", [.string(result), args[0], .string(group == 0 ? "" : "\(group)")])
                LoomTransaction.flush()
            }
        }
        action(libraries, "discussion.inactiveChannels") { [weak self] _ in self.map { $0.admin.modals.info(text: $0.strings("Channel.TooMuchOwned", fallback: "You are in too many groups and channels.")) } }
        action(libraries, "discussion.openLinkedChat") { [weak self] args in Int64(Self.text(args, 0)).map { self?.admin.onOpenChat?($0) } }
        // The new group's page closes itself.
        action(libraries, "navigate.back") { _ in }
    }

    private func peer(_ id: Int64) -> Value {
        let name = admin.username(id)
        return .record(["title": .string(admin.title(id)), "fallbackTitle": .null, "avatar": .string(admin.avatar(id, 60)), "addressName": name.isEmpty ? .null : .string(name)])
    }

    /// Links (or with 0 unlinks) and says what the document should do next.
    @MainActor private func link(_ channel: Int64, _ group: Int64, history: Bool) async -> (String, Int64) {
        var group = group
        do {
            if group != 0 {
                group = try await account.supergroupChat(group)
                if history { try await account.setAllHistory(group, true) }
            }
            try await account.setDiscussion(channel: channel, group: group)
            await admin.reload(chat)
            if group != 0 { await admin.load([group]) }
            admin.onChanged?(chat)
            update()
            return ("applied", group)
        } catch {
            let message = (error as? TDError)?.message ?? ""
            if message.contains("PREHISTORY_HIDDEN") || message.contains("history") { return ("privateHistory", group) }
            if message.contains("CHANNELS_TOO_MUCH") { return ("channelLimit", group) }
            return (message.contains("ADMIN_REQUIRED") || message.contains("ot enough rights") ? "noPermission" : "error", group)
        }
    }
}

/// The group's own stickers (channel.groupstickerset.loom).
public final class AdminStickersPage: AdminPage {
    private var installed: [TDObject] = [], known: [String: TDObject] = [:], initial: TDObject?
    private var ready = false

    init(_ admin: Admin, _ chat: Int64) {
        super.init(admin, chat, "channel.groupstickerset", ["groupStickerSet", "groupEmojiPack", "stickerPreview"])
        state = ["urlPrefix": .string("https://t.me/"), "urlDisplayPrefix": .string("t.me/")]
    }

    override func start() {
        run { [self] in
            let id = full?.int("sticker_set_id") ?? 0
            if id != 0 { initial = try? await account.stickerSet(id) }
            ready = true
            update()
            installed = (try? await account.installedStickerSets()) ?? []
            update()
        }
    }

    private func pack(_ set: TDObject, own: Bool = false) -> Value {
        let first = set.object("thumbnail") == nil ? (set.objects("covers").first ?? set.objects("stickers").first) : nil
        let count = Int(set.int("size") ?? 0), items = count > 0 ? count : set.objects("stickers").count
        let shown = first ?? set.objects("covers").first ?? set.objects("stickers").first
        return .record(["id": .string("\(set.int("id") ?? 0)"), "title": .string(set.string("title") ?? ""), "shortName": .string(set.string("name") ?? ""), "count": .int(items), "itemCount": .int(items),
                        "media": .string(shown.flatMap { admin.onSticker?($0) } ?? ""), "hasFirstItem": own ? .bool(true) : .null])
    }

    /// A set's name out of what was typed or pasted, a link included.
    static func shortName(_ typed: String, prefix: String) -> String {
        var text = typed
        if !prefix.isEmpty, let at = text.range(of: prefix) { text = String(text[at.upperBound...]) }
        return text.trimmingCharacters(in: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_/")).inverted)
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "groupStickerSet.installed") { [unowned self] in .list(installed.map { pack($0, own: true) }) }
        source(libraries, "groupStickerSet.initial") { [unowned self] in .record(["ready": .bool(ready), "pack": initial.map { pack($0) } ?? .null]) }
        libraries.implementSource("groupStickerSet.resolve") { [weak self] args, _, emit in
            let name = Self.text(args, 0)
            guard let self, !name.isEmpty else { emit(.null); return {} }
            emit(.record(["shortName": .string(name), "loading": .bool(true), "pack": .null]))
            var cancelled = false
            Task { @MainActor in
                let set = try? await self.account.stickerSet(named: name)
                guard !cancelled else { return }
                let found = set?.object("sticker_type")?.type == "stickerTypeRegular" ? set : nil
                if let found { self.known["\(found.int("id") ?? 0)"] = found }
                emit(.record(["shortName": .string(name), "loading": .bool(false), "pack": found.map { self.pack($0) } ?? .null]))
                LoomTransaction.flush()
            }
            return { cancelled = true }
        }
        libraries.implement("groupStickerSet.mentionParts") { args in
            let text = Self.text(args, 0) as NSString
            var parts: [Value] = [], start = 0
            for match in (try? NSRegularExpression(pattern: "@([A-Za-z0-9_]+)"))?.matches(in: text as String, range: NSRange(location: 0, length: text.length)) ?? [] {
                parts.append(.record(["text": .string(text.substring(with: NSRange(location: start, length: match.range.location - start)))]))
                parts.append(.record(["mention": .string(text.substring(with: match.range(at: 1)))]))
                start = match.range.location + match.range.length
            }
            return .list(parts + [.record(["text": .string(text.substring(from: start))])])
        }
        libraries.implement("groupEmojiPack.shortName") { args in .string(Self.shortName(Self.text(args, 0), prefix: Self.text(args, 1))) }
        answering(libraries, "groupStickerSet.save") { [weak self] args in
            guard let self, self.rights?.canChangeInfo == true, self.full?.bool("can_set_sticker_set") == true else { return [] }
            await self.admin.change(self.chat) { try await self.account.setGroupStickers(self.chat, Int64(Self.text(args, 1)) ?? 0) }
            return []
        }
        action(libraries, "stickerPreview.openBot") { [weak self] _ in self?.admin.onOpenLink?("https://t.me/stickers") }
    }
}
