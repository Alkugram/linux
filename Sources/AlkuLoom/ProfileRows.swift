import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The records of the Mac's peer.info.page.loom: its header (PeerInfoProfileHeader), the cards of rows (the Mac's
/// TextAndLabelRowItem, PersonalChannelRowItem, ProfileBusinessHours, GeneralInteractedRowItem) and what their clicks do.
/// The geometry is the Mac's; texts are laid out by HostTexts, as rows need their sizes.
extension ProfileLibrary {
    static let regular13 = LoomShapedFont.systemFont(ofSize: 13)
    static let regular14 = LoomShapedFont.systemFont(ofSize: 14)
    static let medium13 = LoomShapedFont.systemFont(ofSize: 13, weight: .medium)

    /// A row of a card: what it shows and what a click does.
    struct Row {
        enum Kind { case text, about, note, birthday, hours, location, channel, action, footer }
        var id: String
        var kind = Kind.text
        var label = ""
        var value = ""
        /// What Copy copies, when it is not the value.
        var copy: String?
        /// Every occurrence of a link in the value is found; this makes the whole value one.
        var link: String?
        var button = ""
        var qr = false
        var destructive = false
        /// An action's picture at the left; with one, the row leads on (its value and an arrow at the right).
        var icon = ""
    }
    struct Card {
        var key: String
        var rows: [Row]
    }

    // MARK: - Which rows

    /// The cards, in the Mac's order (UserInfoEntries, GroupInfoEntries, ChannelInfoEntries).
    func cards() -> [Card] {
        var channel: [Row] = [], info: [Row] = [], actions: [Row] = [], verified: Row?
        if let userId {
            let raw = userRaw
            if personalChannel != nil { channel.append(Row(id: "channel", kind: .channel)) }
            if LocalSettings.shared.bool("alkugram.showProfileIdRow") {
                info.append(Row(id: "id", label: "ID", value: ProfileId.text(userId, raw: raw, actionBar: chat?.raw.object("action_bar"), russian: russian) + (usesAlkuGram ? " · AlkuGram" : ""), copy: "\(userId)", button: "copy"))
            }
            if let phone = raw?.string("phone_number"), !phone.isEmpty {
                info.append(Row(id: "phone", label: phone.hasPrefix("888") ? string("PeerInfo.AnonymousPhone", "anonymous phone") : string("PeerInfo.Phone", "phone"), value: ChatHistoryLibrary.formatPhone(phone), copy: "+" + phone, button: "copy"))
            } else if isContact, kind == .user {
                info.append(Row(id: "hiddenPhone", label: string("PeerInfo.Phone", "phone"), value: string("NewContact.Phone.Hidden", "Hidden")))
            }
            // The real number: LARP's own is nobody's.
            if let phone = account.store.users[userId]?.raw.string("phone_number"), phone == raw?.string("phone_number"),
               let owner = market?.numberRow(phone, usernames: raw?.object("usernames")?["active_usernames"] as? [String] ?? []) {
                info.append(Row(id: "numberOwner", label: owner.label, value: owner.value, copy: owner.copy, button: "copy"))
            }
            if let name = Self.username(raw) ?? account.store.users[userId]?.username, !name.isEmpty {
                info.append(Row(id: "username", label: string("PeerInfo.username", "username"), value: usernamesText(name), copy: "@" + name, link: "usernames", qr: true))
            }
            if let birthdate = fullInfo?.object("birthdate"), let text = birthdayText(birthdate) {
                info.append(Row(id: "birthday", kind: .birthday, label: string("PeerInfo.birthday", "birthday"), value: text, button: isBirthdayNear(birthdate) && peerInfo().canGift ? "gift" : ""))
            }
            let bio = kind == .bot ? fullInfo?.object("bot_info")?.string("short_description") : fullInfo?.object("bio")?.string("text")
            if let bio, !bio.isEmpty {
                info.append(Row(id: "about", kind: .about, label: kind == .bot ? string("PeerInfo.about", "about") : string("PeerInfo.bio", "bio"), value: bio))
            }
            if let note = fullInfo?.object("note")?.string("text"), !note.isEmpty {
                info.append(Row(id: "note", kind: .note, label: string("PeerInfo.NotesLabel", "notes") + " (" + string("PeerInfo.NotesDescription", "only visible to you") + ")", value: note))
            }
            if let business = fullInfo?.object("business_info") {
                if (business.object("local_opening_hours") ?? business.object("opening_hours"))?.objects("opening_hours").isEmpty == false {
                    info.append(Row(id: "hours", kind: .hours))
                }
                if let address = business.object("location")?.string("address"), !address.isEmpty {
                    info.append(Row(id: "location", kind: .location, label: string("PeerInfo.Business.Location", "location"), value: address))
                }
            }
            if kind == .user {
                if !isContact { actions.append(Row(id: "addContact", kind: .action, label: string("PeerInfo.AddContact", "Add Contact"))) }
                if isContact { actions.append(Row(id: "contactPhoto", kind: .action, label: string("UserInfo.SetPhoto.Title", "Set Photo"))) }
                if secretKey != nil { actions.append(Row(id: "secretKey", kind: .action, label: string("PeerInfo.EncryptionKey", "Encryption Key"))) }
                if !isContact || isBlocked {
                    actions.append(isBlocked ? Row(id: "unblock", kind: .action, label: string("PeerInfo.UnblockUser", "Unblock"))
                                             : Row(id: "block", kind: .action, label: string("PeerInfo.BlockUser", "Block User"), destructive: true))
                }
                // The Mac shows it on the contact's editing page, which here is a modal without it.
                if isSecretChat { actions.append(Row(id: "deleteSecret", kind: .action, label: string("PeerInfo.DeleteSecretChat", "Delete Secret Chat"), destructive: true)) }
                if isContact { actions.append(Row(id: "deleteContact", kind: .action, label: string("PeerInfo.DeleteContact", "Delete Contact"), destructive: true)) }
                if let bot = fullInfo?.object("bot_verification") { verified = verification(bot) }
            } else if kind == .bot {
                if let bot = fullInfo?.object("bot_verification") { verified = verification(bot) }
                actions.append(Row(id: isBlocked ? "unblock" : "block", kind: .action,
                                   label: isBlocked ? string("PeerInfo.UnblockUser", "Unblock") : string("Chat.HeaderController.BlockBot", "Block Bot"), destructive: !isBlocked))
            }
        } else {
            if let about = fullInfo?.string("description"), !about.isEmpty {
                info.append(Row(id: "about", kind: .about, label: string("PeerInfo.info", "info"), value: about))
            }
            if let name = Self.username(group) {
                info.append(Row(id: "link", label: string("PeerInfo.sharelink", "share link"), value: usernamesText(name), copy: "@" + name, link: "usernames", button: "copy", qr: true))
            } else if let link = fullInfo?.object("invite_link")?.string("invite_link"), !link.isEmpty {
                info.append(Row(id: "link", label: string("PeerInfo.sharelink", "share link"), value: link.replacingOccurrences(of: "https://", with: ""),
                                copy: link, link: "copy", button: "copy", qr: true))
            }
            if let bot = fullInfo?.object("bot_verification") {
                verified = verification(bot)
            } else if group?.object("verification_status")?.bool("is_verified") == true {
                verified = Row(id: "verified", kind: .footer, value: kind == .channel ? string("PeerInfo.VerificationInfo.Channel", "This channel is verified as official by Telegram.")
                    : string("PeerInfo.VerificationInfo.Group", "This group is verified as official by Telegram."))
            }
            if LocalSettings.shared.bool("alkugram.showProfileIdRow"), let id = chat?.id {
                info.append(Row(id: "id", label: "PEER ID", value: "\(id)", copy: "\(id)", button: "copy"))
            }
            // A channel's own administrators have its pages here; a group's are behind Edit.
            if kind == .channel, isAdmin {
                func manage(_ id: String, _ key: String, _ english: String, _ icon: String, _ count: Int64?) {
                    actions.append(Row(id: "manage:" + id, kind: .action, label: string(key, english), value: count.map { $0 > 0 ? "\($0)" : "" } ?? "", icon: "icon.admin." + icon))
                }
                manage("admins", "PeerInfo.Administrators", "Administrators", "admins", fullInfo?.int("administrator_count"))
                manage("members", "PeerInfo.Subscribers", "Subscribers", "members", fullInfo?.int("member_count"))
                if fullInfo?.bool("can_get_statistics") == true { manage("stats", "PeerInfo.StatAndBoosts", "Statistics", "stats", nil) }
                manage("removed", "PeerInfo.RemovedUsers", "Removed Users", "removed", fullInfo?.int("banned_count"))
                manage("log", "PeerInfo.RecentActions", "Recent Actions", "log", nil)
            }
        }
        if let verified { if info.isEmpty || userId != nil && !actions.isEmpty { actions.append(verified) } else { info.append(verified) } }
        return [Card(key: "channel", rows: channel), Card(key: "info", rows: info), Card(key: "actions", rows: actions)].filter { !$0.rows.isEmpty }
    }

    /// Who vouched for them, with that organization's emoji: the line under the card.
    private func verification(_ bot: TDObject) -> Row {
        Row(id: "verified", kind: .footer, value: bot.object("custom_description")?.string("text") ?? "", icon: "\(bot.int("icon_custom_emoji_id") ?? 0)")
    }

    var personalChannel: ChatSummary? {
        guard let id = fullInfo?.int("personal_chat_id"), id != 0 else { return nil }
        return account.store.chats[id]
    }

    /// TelegramBirthday.formattedYears: "15 March 1990 (36 years old)", or "15 March" without the year; on the day itself
    /// with a cake.
    func birthdayText(_ birthdate: TDObject) -> String? {
        guard let day = birthdate.int("day"), let month = birthdate.int("month"), (1...12).contains(month) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: strings.language)
        let year = birthdate.int("year") ?? 0
        formatter.setLocalizedDateFormatFromTemplate(year > 0 ? "dMMMMy" : "dMMMM")
        var parts = DateComponents()
        parts.day = Int(day)
        parts.month = Int(month)
        parts.year = year > 0 ? Int(year) : 2000
        guard let date = Calendar(identifier: .gregorian).date(from: parts) else { return nil }
        let text = formatter.string(from: date), now = Date(), calendar = Calendar(identifier: .gregorian)
        guard year > 0, let years = calendar.dateComponents([.year], from: date, to: now).year, years > 0 else { return text }
        let today = calendar.dateComponents([.day, .month], from: now)
        return (today.day == Int(day) && today.month == Int(month) ? "🎂 " : "") + text + " (" + strings.plural("Birthday.YearsOld", years) + ")"
    }

    /// Yesterday, today or tomorrow: the Mac offers a gift then.
    func isBirthdayNear(_ birthdate: TDObject) -> Bool {
        let calendar = Calendar(identifier: .gregorian)
        return (-1...1).contains { shift in
            let date = calendar.dateComponents([.day, .month], from: calendar.date(byAdding: .day, value: shift, to: Date()) ?? Date())
            return Int64(date.day ?? 0) == birthdate.int("day") && Int64(date.month ?? 0) == birthdate.int("month")
        }
    }

    func peerInfo() -> ProfileModel.Peer {
        var peer = ProfileModel.Peer(kind: kind)
        peer.fromChat = current?.fromChat ?? false
        peer.muted = chat?.muted ?? false
        if let userId {
            peer.isSelf = userId == account.store.myId
            // The Mac shows a call once the full info allows it, so that no button leaves again.
            peer.canCall = fullInfo?.bool("can_be_called") ?? false
            peer.canVideo = fullInfo?.bool("supports_video_calls") ?? false
            peer.isContact = isContact
            peer.isSecretChat = isSecretChat
            peer.isBlocked = isBlocked
            peer.isPublic = Self.username(userRaw) != nil
            peer.canGift = kind == .user && onGift != nil && !Self.refusesGifts(fullInfo?.object("gift_settings")?.object("accepted_gift_types"))
        } else {
            let rights = chat.flatMap { account.chatRights($0.id) }
            peer.isPublic = Self.username(group) != nil
            peer.isSupergroup = supergroupId != nil
            peer.isCreator = memberStatus == "chatMemberStatusCreator"
            peer.canEdit = rights?.has("changeInfo") == true
            peer.canAddMembers = kind == .group && (rights?.has("inviteUsers") == true || rights?.permissions.contains("addMembers") == true && rights?.isMember == true)
            peer.canSeeStats = fullInfo?.bool("can_get_statistics") == true
            peer.canGift = kind == .channel && onGift != nil && fullInfo?.bool("can_send_gift") == true
            peer.hasDiscussion = kind == .channel && (fullInfo?.int("linked_chat_id") ?? 0) != 0
            peer.isMember = !(memberStatus == "chatMemberStatusLeft" || memberStatus == "chatMemberStatusBanned")
            peer.isAdmin = isAdmin
            peer.canVideoChat = rights?.has("manageCalls") == true
        }
        return peer
    }

    static func refusesGifts(_ types: TDObject?) -> Bool {
        guard let types else { return false }
        return !["unlimited_gifts", "limited_gifts", "upgraded_gifts", "premium_subscription"].contains { types.bool($0) }
    }

    // MARK: - The page

    static let sectionGap = 16.0
    /// PeerInfoCardAppearance.cardWidth: 20 from the edges, at most 674.
    public var cardWidth: Double { min(674, width - 40) }
    static let barHeight = 64.0
    /// The search field's and tabs' strip over the shared media.
    static let stripHeight = 64.0

    struct Page {
        var rows: [Value] = []
        var header: Value = .null
        /// Heights: the header, everything above the shared media, and all of it.
        var headerHeight = 0.0
        var pillsTop = 0.0
        var mediaTop = 0.0
        var height = 0.0
    }

    func header() -> (record: Value, height: Double, actions: [ProfileModel.Action], more: [ProfileModel.Action]) {
        let (shown, more) = ProfileModel.actions(peerInfo(), fit: ProfileModel.buttonsThatFit(bandWidth: width))
        let row = ProfileModel.actionRow(bandWidth: min(width, 706), count: shown.count)
        let actionsY = statusCenter + 27 + pillsHeight
        let height = shown.isEmpty ? actionsY + 20 - Self.sectionGap + 8 : actionsY + 99 - Self.sectionGap
        let p = palette()
        let buttons: [Value] = shown.enumerated().map { index, action in
            let title = string(action.key, action.fallback)
            let text = measure(title.lowercased(), Self.regular13)
            return .record([
                "animation": .string(action.icon), "label": .string(title), "icon": .string(action.id == "more" ? "icon.chatActionsText" : "icon.profile." + action.icon), "iconW": .num(action.id == "more" ? 30 : 24), "iconH": .num(action.id == "more" ? 30 : 24),
                "captionX": .num(((row.column - min(text.width, row.column)) / 2).rounded(.down)), "textW": .num(min(text.width, row.column)), "textH": .num(text.height),
                "subItems": .list(action.id != "more" ? [] : more.map { item in
                    .record(["text": .string(string(item.key, item.fallback)), "animation": .string(item.icon), "destruct": .bool(item.destructive)])
                }),
            ])
        }
        let background = look?.control ?? p["background"]
        let record: Value = .record([
            "media": .string("peerHeader"), "width": .num(width), "height": .num(height), "blockWidth": .num(width), "scale": .num(1), "top": .num(0),
            "profile": .bool(true), "actionsY": .num(actionsY), "bodyHeight": .num(height), "topicBottom": .num(0), "editing": .bool(false),
            "actions": .record([
                "buttons": .list(buttons), "columnWidth": .num(row.column), "inset": .num(row.gap), "h": .num(ProfileModel.actionsHeight),
                "ink": .string("text"), "tint": .string(background.withAlpha(1).hex), "tintAlpha": .num(look == nil ? 0.4 : 0.84),
            ]),
        ])
        return (record, height, shown, more)
    }

    func page(viewport: Double) -> Page {
        var page = Page()
        guard current != nil else { return page }
        let head = header()
        page.headerHeight = head.height
        page.pillsTop = statusCenter + 27
        page.rows.append(.record(["id": .string("header"), "media": .string("peerHeader"), "height": .num(head.height), "x": .num(0)]))
        var y = head.height
        func gap(_ id: String, _ height: Double = Self.sectionGap) {
            page.rows.append(.record(["id": .string("gap:" + id), "media": .string("gap:" + id), "height": .num(height), "gap": .bool(true), "x": .num(0)]))
            y += height
        }
        for card in cards() {
            gap(card.key)
            let (record, height) = cardRecord(card)
            page.rows.append(.record([
                "id": .string("card:" + card.key), "media": .string("card:" + card.key), "height": .num(height), "x": .num((width - cardWidth) / 2), "viewportWidth": .num(width), "backingScale": .num(2), "card": record,
            ]))
            y += height
        }
        if !availableTabs.isEmpty {
            gap("media")
            page.mediaTop = y
            // As tall as the window under the bar, so that it fills it when scrolled to; its own lists scroll in it.
            let height = max(200, viewport - Self.barHeight)
            page.rows.append(.record(["id": .string("media"), "media": .string("peerMedia"), "height": .num(height), "x": .num(0)]))
            y += height
        } else {
            page.mediaTop = y
            gap("end", 20)
        }
        page.height = y
        guard case var .record(header) = head.record else { return page }
        header["viewportH"] = .num(viewport)
        page.header = .record(header)
        return page
    }

    // MARK: - The name and status

    /// The header's name, status and photo.
    func who() -> (title: String, status: String, online: Bool) {
        if let userId {
            let summary = account.store.users[userId]
            if userId == account.store.myId, current?.fromChat == true { return (strings("Peer.SavedMessages"), "", false) }
            let title = summary?.name ?? ""
            let status: (String, Bool) = kind == .bot ? (strings("Presence.bot"), false)
                : userId == account.store.myId ? (strings("Peer.Status.online"), true)
                : PeerStatus.presence(account.store.statuses[userId], strings: strings)
            return (title, status.0, status.1)
        }
        guard let chat else { return ("", "", false) }
        let type = chat.raw.object("type")
        let count = Int(fullInfo?.int("member_count") ?? group?.int("member_count") ?? 0)
        let known = account.store.memberCounts[(type?.type == "chatTypeBasicGroup" ? "b" : "s") + "\(type?.int("supergroup_id") ?? type?.int("basic_group_id") ?? 0)"] ?? 0
        let status = PeerStatus.members(known > 0 ? known : count, online: account.store.onlineCounts[chat.id] ?? 0, channel: kind == .channel, strings: strings)
        return (chat.title, status, false)
    }

    /// The photo's image name, `size` points across.
    func avatarName(_ size: Int) -> String {
        if let userId {
            if userId == account.store.myId, current?.fromChat == true { return "avatar:saved:\(size)" }
            return avatars.name(forUser: account.store.users[userId], id: userId, size: size)
        }
        return chat.map { avatars.name(for: $0, size: size) } ?? ""
    }

    /// The mark after the name: an emoji status' picture, Telegram's check, or the Premium star.
    func badge() -> (image: String, label: String, tappable: Bool, isMedia: Bool)? {
        let raw = userId != nil ? userRaw : group
        let marks = PeerMarks(userId ?? 0, raw: raw, status: "")
        // A custom emoji or a collectible, moving.
        let worn = marks.isScam || marks.isFake || kind == .saved && current?.fromChat == true ? "" : CustomEmoji.status(raw)
        if !worn.isEmpty { return (worn, string("VoiceOver.Common.EmojiStatus", "Emoji status"), true, true) }
        if !marks.trust.isEmpty, !marks.icon.isEmpty { return (marks.icon, string(marks.trust, marks.isVerified ? "Verified" : marks.isScam ? "Scam" : "Fake"), false, false) }
        // The star of whoever has Premium and wears nothing, as in the chat list.
        if marks.isPremium, marks.trust.isEmpty { return (marks.icon, string("VoiceOver.Common.Premium", "Premium"), false, false) }
        if usesAlkuGram, userId != account.store.myId { return ("icon.peerAlk", alkuL("Пользуется AlkuGram", "Uses AlkuGram"), false, false) }
        return nil
    }

    /// AlkuGram's registry has this person (alkuGramUserIdText's "· AlkuGram").
    private var usesAlkuGram: Bool { kind != .bot && userId != nil && PeerMarks.usesAlkuGram(userId ?? 0) }

    /// The emoji an organization verified them with, before the name.
    var verifierImage: String {
        let id = userId == nil ? 0 : userRaw?.object("verification_status")?.int("bot_verification_icon_custom_emoji_id") ?? 0
        return id == 0 ? "" : "\(CustomEmoji.statusPrefix)\(id)"
    }

    private static let nameBadge = 20.0
    static func badgeSize(_ badge: (image: String, label: String, tappable: Bool, isMedia: Bool)?) -> (width: Double, height: Double) {
        guard let badge else { return (0, 0) }
        return badge.image == "icon.peerAlk" ? (Double(PeerMarks.alkuWidth), 16) : (nameBadge, nameBadge)
    }

    func shapedName(size: Double) -> HostTexts.Shaped {
        let limit = min(width, 706) - 80 - (badge() == nil ? 0 : Self.badgeSize(badge()).width + 5) - (verifierImage.isEmpty ? 0 : 22)
        var title = who().title
        let font = LoomShapedFont.systemFont(ofSize: CGFloat(size), weight: .medium)
        func shape() -> HostTexts.Shaped {
            texts.shape(size == 18 ? "profile.name" : "profile.name.bar", [TextPiece(title, font, isPhotoOpen ? .white : palette()["text"])], maxWidth: CGFloat(limit), centered: true)
        }
        var shaped = shape()
        // Two lines at most.
        while shaped.lines > 2, title.count > 10 {
            title = String(title.dropLast(max(2, title.count / 10))).trimmingCharacters(in: .whitespaces) + "…"
            shaped = shape()
        }
        return shaped
    }
    var nameLines: Int { shapedName(size: 18).lines }

    /// The middle of the name in the header.
    var nameCenter: Double { statusCenter - 24 - extraName / 2 }
    private var extraName: Double { nameLines > 1 ? 22 : 0 }
    /// The middle of the status (PeerInfoHeaderStack): under the round photo, or on the lower edge of the large one.
    var statusCenter: Double {
        let closed = Self.barHeight / 2 + 165 + extraName
        return closed + (bigPhotoHeight - 39 - closed) * photoOpening
    }
    /// expandedAvatarHeight.
    var bigPhotoHeight: Double {
        max(min((width * 0.75).rounded(.down), viewport > 0 ? (viewport * 0.6).rounded(.down) : .infinity), Self.barHeight / 2 + 165 + extraName + 39)
    }

    /// The place of the photo on its way there: twice its middle, from the round one's (82).
    var openedHeight: Double { 164 + (bigPhotoHeight - 164) * photoOpening }

    private static func pinnedTop(title: Double, status: Double) -> Double { ((barHeight - title - (status > 0 ? status + 2 : 0)) / 2).rounded(.down) }
    /// PeerInfoHeaderStack.navigationBackdropAlpha: the bar's backdrop comes in over 72 points.
    func backdropAlpha(offset: Double) -> Double {
        let title = measure("A", LoomShapedFont.systemFont(ofSize: 14, weight: .medium)).height, status = who().status.isEmpty ? 0 : measure("A", Self.regular13).height
        let top = nameCenter - offset - Double(shapedName(size: 18).size.height) / 2
        return 1 - min(1, max(0, top - Self.pinnedTop(title: title, status: status)) / 72)
    }

    /// The name and status at a scroll offset: they shrink and stop in the bar (headerIdentityGeometry's progress).
    func identity(offset: Double, subtitle: Subtitle = Subtitle()) -> Value {
        guard current != nil else { return .null }
        var info = who()
        let p = palette()
        if let text = subtitle.text { info.status = text; info.online = false }
        let full = shapedName(size: 18)
        let nameHeight = Double(full.size.height)
        let status = texts.shape("profile.status", [TextPiece(info.status, Self.regular13, look?.status ?? (isPhotoOpen ? RGBA.white.withAlpha(0.8) : info.online ? p["accent"] : p["grayText"]))], maxWidth: CGFloat(width - 40))
        let hasStatus = !info.status.isEmpty
        let statusHeight = hasStatus ? Double(status.size.height) : 0
        let titleHeight = measure("A", LoomShapedFont.systemFont(ofSize: 14, weight: .medium)).height
        let nameY = nameCenter, top = -offset
        let inlineTop = top + nameY - nameHeight / 2
        let pinnedTop = Self.pinnedTop(title: titleHeight, status: statusHeight)
        // Over the large photo the name does not stop in the bar.
        let progress = isPhotoOpen ? 0 : 1 - min(1, max(0, inlineTop - pinnedTop) / 36)
        let name = progress > 0 ? shapedName(size: ((18 - 4 * progress) * 4).rounded() / 4) : full
        let mark = badge()
        func text(_ shaped: HostTexts.Shaped, _ label: String) -> Value {
            .record(["spans": shaped.spans, "w": .num(Double(shaped.size.width)), "h": .num(Double(shaped.size.height)), "label": .string(label)])
        }
        let badgeSize = Self.badgeSize(mark), badgeWidth = badgeSize.width
        let verifier = verifierImage.isEmpty ? 0 : 20.0, level = ratingImage.isEmpty ? 0 : 26.0 // PeerRating.swift
        return .record([
            "name": text(name, info.title), "status": hasStatus ? text(status, info.status) : .null,
            "top": .num(top), "cx": .num(width / 2), "nameY": .num(nameY), "statusY": .num(statusCenter), "scale": .num(1),
            "inlineNameW": .num(Double(full.size.width) + (mark == nil ? 0 : badgeWidth + 5) + (verifier > 0 ? verifier + 2 : 0)), "inlineNameH": .num(nameHeight), "inlineStatusH": .num(statusHeight),
            "navY": .num(0), "navH": .num(isPhotoOpen ? 0 : Self.barHeight), "navTitleH": .num(titleHeight), "hugeFont": .num(18), "titleFont": .num(14),
            "leftW": .num(verifier), "leftH": .num(verifier), "rightW": .num(badgeWidth), "rightH": .num(badgeSize.height),
            "rightArt": mark?.isMedia == true ? .null : mark.map { .record(["image": .string($0.image), "w": .num(badgeWidth), "h": .num(badgeSize.height), "y": .num(0),
                                            "tappable": .bool($0.tappable), "label": .string($0.label)]) } ?? .null,
            "ratingW": .num(level), "ratingH": .num(level), "subtitleOffset": .num(subtitle.offset), "subtitleAlpha": .num(subtitle.opacity), "selectStatus": .bool(false), "topicTap": .bool(false),
            "show": .null, "slide": subtitle.old.map { old in
                let shaped = texts.shape("profile.status.old", [TextPiece(old, Self.regular13, look?.status ?? p["grayText"])], maxWidth: CGFloat(width - 40))
                return .record(["old": text(shaped, old), "direction": .num(subtitle.direction), "serial": .int(subtitle.serial), "snapshot": .null])
            } ?? .null,
        ])
    }

    /// The story ring round the photo, by the Mac's HeaderStoryRing.
    func avatarRecord(scale: Double = 1, loading: Bool = false) -> Value {
        let peer = mediaChatId ?? userId ?? 0
        guard let ring = account.storyRing(peer) else { return .null }
        let p = palette()
        return .record([
            "w": .num(120), "h": .num(120), "x": .num((width - 120) / 2), "y": .num(22), "scale": .num(scale), "photo": .record(["size": .num(0)]),
            "ring": .record([
                "ring": .num(120), "ringVisible": .bool(true), "animated": .bool(false), "loading": .bool(loading),
                "story": .record([
                    "count": .num(Double(ring.total)), "unseen": .num(Double(ring.unseen)), "active": .bool(ring.unseen > 0 || ring.live), "close": .bool(ring.closeFriends),
                    "live": .bool(ring.live), "rounded": .bool(false), "lineWidth": .num(2), "seenWidth": .num(1), "dark": .bool(p.isDark),
                    "dimmedGray": .string(p["grayText"].withAlpha(0.5).hex), "monochrome": .bool(p.isMonochrome), "accent": .string(p["accent"].hex), "muted": .string(p["darkGrayText"].hex),
                ]),
            ]),
        ])
    }
    /// canExpandAvatar: there is a photo, and no stories round it.
    var canOpenPhoto: Bool { largePhoto != nil && !hasRing && !(kind == .saved && current?.fromChat == true) && current != nil }
    /// The photo's menu: with stories round it, a click opens those.
    public var canOpenPhotoMenu: Bool { hasRing && largePhoto != nil }
    /// The file of a photo that moves, once it is here.
    var photoVideo: String? {
        guard kind != .saved || current?.fromChat != true else { return nil }
        let photo = ["personal_photo", "photo", "public_photo"].lazy.compactMap { self.fullInfo?.object($0) }.first
        return photo?.object("animation")?.object("file").flatMap { avatars.path($0) }
    }
    /// The large photo's file.
    var largePhoto: TDObject? { (userId != nil ? userRaw?.object("profile_photo") : chat?.photo)?.object("big") }
    var hasRing: Bool { account.storyRing(mediaChatId ?? userId ?? 0) != nil }

    // MARK: - Cards

    func measure(_ text: String, _ font: LoomShapedFont) -> (width: Double, height: Double) {
        let line = LoomTextLine(text, style: LoomTextStyle(font: font, ink: .color(RGBA.clear.loom)))
        return (Double(ceil(line.trimmedWidth)) + 1, Double(ceil(font.ascent + font.descent)))
    }

    func cardRecord(_ card: Card) -> (Value, Double) {
        var records: [Value] = [], height = 0.0
        for (index, row) in card.rows.enumerated() {
            let (fields, h) = rowRecord(row, card.key, last: index == card.rows.count - 1)
            var record = fields
            record["id"] = .string(row.id)
            record["index"] = .num(Double(index))
            record["card"] = .string(card.key)
            record["height"] = .num(h)
            record["border"] = .bool(index < card.rows.count - 1 && card.rows[index + 1].kind != .footer)
            records.append(.record(record))
            height += h
        }
        return (.record([
            "key": .string(card.key), "width": .num(cardWidth), "fill": .string("card"), "separator": .string("separator"), "icon": .string(""), "resizeDuration": .num(0),
            "rows": .list(records), "resizeAnimation": .record(["requested": .bool(false)]),
        ]), height)
    }

    private func rowRecord(_ row: Row, _ card: String, last: Bool) -> ([String: Value], Double) {
        switch row.kind {
        case .action: return actionRecord(row)
        case .hours: return hoursRecord()
        case .location: return locationRecord(row)
        case .channel: return channelRecord()
        case .footer: return footerRecord(row)
        default: return textRecord(row, card)
        }
    }

    /// A field of a business or channel row: text at a place.
    func field(_ text: String, _ size: Double = 13, _ color: String, x: Double, y: Double, width: Double? = nil, medium: Bool = false) -> Value {
        let m = measure(text, LoomShapedFont.systemFont(ofSize: CGFloat(size), weight: medium ? .medium : .regular))
        return .record(["text": .string(text), "size": .num(size), "color": .string(color), "width": .num(width ?? m.width), "height": .num(m.height + 2), "x": .num(x), "y": .num(y)])
    }

    /// PeerInfoSectionTextItem: a line under the card, with a picture before it.
    private func footerRecord(_ row: Row) -> ([String: Value], Double) {
        let color = look?.label ?? palette()["listGrayText"]
        let emoji = row.icon.isEmpty ? CustomEmoji.picturePrefix + "icon.profile.verifiedTelegram" : CustomEmoji.name(Int64(row.icon) ?? 0, alt: "🤡")
        let pieces = [TextPiece("🤡", Self.regular13, color, emoji: emoji), TextPiece(" ", Self.regular13, color)] + linked(row.value, Self.regular13, color)
        let shaped = texts.shape("profile.footer.\(row.id)", pieces, maxWidth: CGFloat(cardWidth - 28), clickable: true)
        let height = Double(shaped.size.height)
        return (["kind": .string("footer"), "spans": shaped.spans, "tint": .string(color.hex), "hosted": .bool(false), "fontSize": .num(13), "spoken": .string(row.value),
                 "textX": .num(14), "textY": .num(7), "textWidth": .num(max(1, Double(shaped.size.width))), "textHeight": .num(height), "codeHeaders": .list([])], height + 7)
    }

    private func textRecord(_ row: Row, _ card: String) -> ([String: Value], Double) {
        let p = palette()
        let available = cardWidth - 28 - (row.button.isEmpty ? 0 : 30) - (row.qr ? 30 : 0)
        let color = row.link != nil ? p["link"] : row.id == "hiddenPhone" ? p["grayText"] : p["text"]
        let pieces = row.link == "usernames" ? usernamePieces(row, (p["link"], p["text"])) : row.link != nil ? [TextPiece(row.value, Self.regular14, color, link: row.link)]
            : row.kind == .about || row.kind == .note ? linked(row.value, Self.regular14, color) : [TextPiece(row.value, Self.regular14, color)]
        let shaped = texts.shape("profile.row.\(card).\(row.id)", pieces, maxWidth: CGFloat(available), clickable: true)
        let label = measure(row.label.lowercased(), Self.regular13)
        let lineHeight = Double(shaped.size.height) / Double(max(1, shaped.lines))
        let collapsed = (row.kind == .about || row.kind == .note) && shaped.lines > 4 && !expanded.contains(row.id)
        let shown = collapsed ? (lineHeight * 3).rounded(.up) : Double(shaped.size.height)
        let height = label.height + 4 + shown + 20
        let labelY = 9.0
        var record: [String: Value] = [
            "kind": .string(row.kind == .about ? "about" : row.kind == .note ? "notes" : row.kind == .birthday ? "birthday" : row.id == "id" ? "peerId" : "text"),
            "label": .string(row.label.lowercased()), "labelColor": .string("secondary"), "labelHeight": .num(label.height), "labelY": .num(labelY), "textY": .num(labelY + label.height + 4),
            "spans": shaped.spans, "textWidth": .num(max(1, Double(shaped.size.width))), "textHeight": .num(shown), "plain": .string(row.value),
            "isTextSelectable": .bool(row.link == nil), "canCopy": .bool(true), "selectAll": .bool(false), "button": .string(row.button), "qr": .bool(row.qr), "desc": .string(""),
            "hasMenu": .bool(row.kind == .note || row.kind == .about || row.id == "id"), "fontSize": .num(14), "textColor": .string("text"), "launchOnly": .bool(false), "hasLaunch": .bool(false),
            "more": .bool(collapsed), "accessibilityLabel": .string(row.label),
        ]
        let side = 24.0, x = cardWidth - side - 14, y = ((height - side) / 2).rounded(.down)
        if !row.button.isEmpty {
            record.merge(["buttonX": .num(x), "buttonY": .num(y), "buttonW": .num(side), "buttonH": .num(side),
                          "buttonLabel": .string(row.button == "gift" ? string("PeerInfo.Action.SendGift", "Send a Gift") : russian ? "Копировать" : "Copy")]) { $1 }
        }
        if row.qr { record.merge(["qrX": .num(row.button.isEmpty ? x : x - side - 4), "qrY": .num(y), "qrW": .num(side), "qrH": .num(side)]) { $1 } }
        if collapsed {
            let title = russian ? "ещё" : "more"
            let text = texts.shape("profile.more.\(card).\(row.id)", [TextPiece(title, Self.regular14, p["link"], link: "more:\(row.id)")], maxWidth: 200, clickable: true)
            let w = Double(text.size.width), h = Double(text.size.height)
            record.merge(["moreSpans": text.spans, "moreW": .num(w + 10), "moreH": .num(h), "moreX": .num(cardWidth - w - 24), "moreY": .num(height - 9 - h),
                          "shadowX": .num(cardWidth - 114), "shadowY": .num(height - 9 - 20), "moreLeadingInset": .num(10)]) { $1 }
        }
        return (record, height)
    }

    /// A text's addresses, @names and #tags as links (a bio comes without entities for them here).
    func linked(_ text: String, _ font: LoomShapedFont, _ color: RGBA) -> [TextPiece] {
        guard let pattern = try? NSRegularExpression(pattern: "https?://[^\\s]+|\\b(?:t\\.me|telegram\\.me)/[^\\s]+|(?<![\\w@])@[A-Za-z][A-Za-z0-9_]{3,31}") else { return [TextPiece(text, font, color)] }
        let source = text as NSString
        var pieces: [TextPiece] = [], at = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            if match.range.location > at { pieces.append(TextPiece(source.substring(with: NSRange(location: at, length: match.range.location - at)), font, color)) }
            let found = source.substring(with: match.range)
            let target = found.hasPrefix("@") ? "https://t.me/" + found.dropFirst() : found.contains("://") ? found : "https://" + found
            pieces.append(TextPiece(found, font, palette()["link"], link: target))
            at = match.range.location + match.range.length
        }
        if at < source.length { pieces.append(TextPiece(source.substring(from: at), font, color)) }
        return pieces
    }

    private func actionRecord(_ row: Row) -> ([String: Value], Double) {
        let m = measure(row.label, Self.regular14)
        let key = row.id == "secretKey" ? secretKey : nil
        if !row.icon.isEmpty {
            // PeerInfoActionRowItem: the picture, the title, how many, and an arrow.
            let value = measure(row.value, Self.regular14), arrow = cardWidth - 14 - 7
            return ([
                "kind": .string("action"), "title": .list([.record(["text": .string(row.label), "size": .num(14), "color": .string("text")])]),
                "titleX": .num(52), "titleW": .num(m.width + 2), "titleH": .num(m.height + 2), "titleY": .num(((40 - m.height - 2) / 2).rounded(.down)), "pressColor": .string("highlight"),
                "leadingIcon": .record(["image": .string(row.icon), "width": .num(24), "height": .num(24), "x": .num(14), "y": .num(8)]), "borderWidth": .num(cardWidth - 52 - 14),
                "value": row.value.isEmpty ? .null : field(row.value, 14, "secondary", x: arrow - 8 - value.width, y: ((40 - value.height) / 2).rounded(.down)),
                "next": .record(["image": .string("next"), "width": .num(7), "height": .num(12), "x": .num(arrow), "y": .num(14)]),
            ], 40)
        }
        return ([
            // SecretChatKeyIdenticon.rowSide: the key's picture, small, at the right.
            "valueImage": key.map { .record(["image": .string(SecretKeyImage.name($0, points: 24)), "width": .num(24), "height": .num(24), "x": .num(cardWidth - 24 - 14), "y": .num(8)]) } ?? .null,
            "kind": .string("action"), "title": .list([.record(["text": .string(row.label), "size": .num(14), "color": .string(row.destructive ? "red" : "accent")])]),
            "titleW": .num(m.width + 2), "titleH": .num(m.height + 2), "titleY": .num(((40 - m.height - 2) / 2).rounded(.down)), "pressColor": .string("highlight"),
        ], 40)
    }

    private func locationRecord(_ row: Row) -> ([String: Value], Double) {
        let label = measure(row.label, Self.regular13)
        let address = texts.shape("profile.address", [TextPiece(row.value, Self.regular14, palette()["text"])], maxWidth: CGFloat(cardWidth - 28 - 60))
        let h = Double(address.size.height), height = max(68, label.height + 4 + h + 20)
        return ([
            "kind": .string("location"), "title": field(row.label, "secondary", x: 14, y: 9),
            "address": .record(["text": .string(row.value), "spans": address.spans, "width": .num(Double(address.size.width)), "height": .num(h), "x": .num(14), "y": .num(13 + label.height)]),
            "map": .string("icon.menu.menu_location"), "mapW": .num(24), "mapH": .num(24), "mapX": .num(cardWidth - 38), "mapY": .num(((height - 24) / 2).rounded(.down)),
            "pin": .string(""), "pinSize": .num(0), "pinX": .num(0), "pinY": .num(0), "pressColor": .string("highlight"),
            "accessibilityLabel": .string(row.label), "accessibilityValue": .string(row.value),
        ], height)
    }
    private func field(_ text: String, _ color: String, x: Double, y: Double) -> Value { field(text, 13, color, x: x, y: y) }

    // MARK: Personal channel

    private func channelRecord() -> ([String: Value], Double) {
        guard let chat = personalChannel else { return (["kind": .string("personalChannel")], 0) }
        let p = palette()
        let supergroup = chat.raw.object("type")?.int("supergroup_id") ?? 0
        let count = account.store.memberCounts["s\(supergroup)"] ?? 0
        let caption = string("PeerInfo.PersonalChannel.Title", "CHANNEL")
        let subscribers = count > 0 ? strings.plural("Peer.Status.Subscribers", count, separated: true) : ""
        let subscribersWidth = measure(subscribers, Self.regular13).width
        let message = chat.lastMessage.map(HistoryMessage.init)
        let date = message.map { dateText($0.date) } ?? ""
        let dateWidth = measure(date, Self.regular13).width
        func spans(_ id: String, _ text: String, _ font: LoomShapedFont, _ color: RGBA, _ width: Double, x: Double, y: Double, lines: Int = 1) -> Value {
            var text = text.replacingOccurrences(of: "\n", with: " ")
            var shaped = texts.shape("profile.channel." + id, [TextPiece(text, font, color)], maxWidth: CGFloat(width))
            while shaped.lines > lines, text.count > 4 {
                text = String(text.dropLast(max(2, text.count / 10))) + "…"
                shaped = texts.shape("profile.channel." + id, [TextPiece(text, font, color)], maxWidth: CGFloat(width))
            }
            return .record(["spans": shaped.spans, "width": .num(Double(shaped.size.width)), "height": .num(Double(shaped.size.height)), "x": .num(x), "y": .num(y)])
        }
        return ([
            "kind": .string("personalChannel"), "radius": .num(26), "cardY": .num(29), "cardHeight": .num(69), "background": .string("card"), "pressColor": .string("highlight"),
            "header": field(caption, "secondary", x: 14, y: 6),
            "subscribers": subscribers.isEmpty ? .null : field(subscribers, "secondary", x: cardWidth - subscribersWidth - 14, y: 6),
            "avatar": .record(["image": .string(avatars.name(for: chat, size: 50)), "width": .num(50), "height": .num(50), "x": .num(12), "y": .num(10)]),
            "title": spans("title", chat.title, Self.medium13, p["text"], cardWidth - 72 - dateWidth - 22, x: 72, y: 10),
            "preview": spans("preview", message?.text ?? "", Self.regular13, p["grayText"], cardWidth - 72 - 14, x: 72, y: 28, lines: 2),
            "date": date.isEmpty ? .null : spans("date", date, Self.regular13, p["grayText"], dateWidth + 4, x: cardWidth - dateWidth - 11, y: 10),
        ], 98)
    }

    // MARK: Business hours

    /// Minutes from Monday 00:00 → each day's hours; an interval over midnight stays with the day it starts.
    static func days(_ hours: TDObject?) -> [[(Int, Int)]] {
        var days = [[(Int, Int)]](repeating: [], count: 7)
        for interval in hours?.objects("opening_hours") ?? [] {
            guard let start = interval.int("start_minute").map(Int.init), var end = interval.int("end_minute").map(Int.init), end > start else { continue }
            var at = start
            // A stretch over several whole days (open round the clock).
            while end - at > 1440 || at % 1440 == 0 && end - at == 1440 {
                let next = (at / 1440 + 1) * 1440
                days[(at / 1440) % 7].append((at % 1440, 1440))
                at = next
                if at >= end { break }
            }
            if at < end { end = min(end, at + 1440); days[(at / 1440) % 7].append((at % 1440, end - (at / 1440) * 1440)) }
        }
        return days.map { $0.sorted { $0.0 < $1.0 } }
    }

    static func isOpen(_ days: [[(Int, Int)]], day: Int, minute: Int) -> Bool {
        days[day].contains { $0.0 <= minute && minute < $0.1 } || days[(day + 6) % 7].contains { minute < $0.1 - 1440 }
    }

    /// The day of the week (Monday 0) and the minute in a time zone.
    static func now(_ zone: TimeZone, _ date: Date = Date()) -> (day: Int, minute: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        return (((parts.weekday ?? 2) + 5) % 7, (parts.hour ?? 0) * 60 + (parts.minute ?? 0))
    }

    private func hoursRecord() -> ([String: Value], Double) {
        let business = fullInfo?.object("business_info"), own = business?.object("opening_hours")
        let zone = own?.string("time_zone_id").flatMap(TimeZone.init(identifier:)) ?? .current
        let differs = zone.secondsFromGMT() != TimeZone.current.secondsFromGMT()
        let theirs = differs && expanded.contains("zone")
        let days = Self.days(theirs ? own : business?.object("local_opening_hours") ?? own)
        let (today, minute) = Self.now(theirs ? zone : .current)
        let open = Self.isOpen(days, day: today, minute: minute), revealed = expanded.contains("hours")
                let names = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
        func lines(_ day: Int) -> [String] {
            let list = days[day]
            if list.isEmpty { return [string("PeerInfo.Business.Hours.Closed", "closed")] }
            if list.contains(where: { $0.0 == 0 && $0.1 >= 1440 }) { return [string("PeerInfo.Business.Hours.Opens24Hours", "open 24 hours")] }
            func clock(_ m: Int) -> String { String(format: "%d:%02d", (m / 60) % 24, m % 60) }
            return list.map { clock($0.0) + " – " + clock($0.1) }
        }
        let label = string("PeerInfo.Business.Hours", "business hours")
        let status = open ? string("PeerInfo.Business.Hours.Current.Open", "Open") : string("PeerInfo.Business.Hours.Current.Closed", "Closed")
        let line = measure("A", Self.regular13).height, value = measure(status, Self.regular14)
        let statusY = 9 + line + 4, todayText = lines(today).joined(separator: "\n")
        let todayLines = Double(lines(today).count), right = cardWidth - 14 - 16
        let base = max(statusY + value.height, statusY + todayLines * (line + 2)) + 11
        let todayWidth = lines(today).map { measure($0, Self.regular13).width }.max() ?? 0
        var y = 0.0
        let list: [Value] = !revealed ? [] : (1...6).map { offset in
            let day = (today + offset) % 7, texts = lines(day), height = 8 + Double(texts.count) * (line + 4)
            defer { y += height }
            return .record([
                "id": .string(names[day]), "y": .num(y), "height": .num(height), "name": field(string("Weekday." + names[day], names[day]), "text", x: 14, y: 4),
                "lines": .list(texts.enumerated().map { i, text in
                    guard case var .record(f) = field(text, "secondary", x: right - measure(text, Self.regular13).width, y: 4 + Double(i) * (line + 4)) else { return .null }
                    f["id"] = .num(Double(i))
                    return .record(f)
                }),
            ])
        }
        let zoneTitle = theirs ? string("PeerInfo.Business.Hours.local", "local time") : string("PeerInfo.Business.Hours.my", "my time")
        let zoneWidth = measure(zoneTitle, LoomShapedFont.systemFont(ofSize: 11)).width + 12
        return ([
            "kind": .string("hours"), "title": field(label, "secondary", x: 14, y: 9), "status": field(status, 14, open ? "green" : "red", x: 14, y: statusY),
            "today": .record(["text": .string(todayText), "size": .num(13), "color": .string("secondary"), "width": .num(todayWidth + 2), "height": .num(todayLines * (line + 3)),
                              "x": .num(right - todayWidth - 2), "y": .num(statusY)]),
            "arrow": .string(revealed ? "icon.profileHoursUp" : "icon.profileHoursDown"), "arrowW": .num(16), "arrowH": .num(16), "arrowX": .num(cardWidth - 11 - 16), "arrowY": .num(statusY),
            "zone": !differs ? .null : .record([
                "id": .num(1), "label": field(zoneTitle, 11, "accent", x: 6, y: 1), "width": .num(zoneWidth), "height": .num(18), "x": .num(cardWidth - 14 - zoneWidth), "y": .num(8),
                "background": .string(palette()["accent"].withAlpha(0.15).hex), "exiting": .bool(false),
            ]),
            "days": .list(list), "daysWidth": .num(cardWidth), "daysX": .num(0), "daysY": .num(base), "daysHeight": .num(y), "pressColor": .string("highlight"),
            "accessibilityLabel": .string(label), "accessibilityValue": .string(status + ", " + todayText),
        ], base + y)
    }

    // MARK: - Clicks

    /// `peerRows.button(index, kind, card)`.
    func tapRow(_ index: Int, _ what: String, _ key: String) {
        guard let row = cards().first(where: { $0.key == key })?.rows, row.indices.contains(index) else { return }
        let item = row[index]
        switch (item.kind, what) {
        case (.text, "copy") where item.id == "phone", (.text, "row") where item.id == "phone": openNumber(item)
        case (.birthday, "gift"): perform("gift")
        case (_, "copy"): onCopy?(item.copy ?? item.value)
        case (_, "qr"): perform("qr")
        case (.hours, "zone"): toggle("zone")
        case (.hours, _): toggle("hours")
        case (.channel, _): if let id = personalChannel?.id { onAction?("openChat", id) }
        case (.location, _): perform("location")
        case (.action, _): perform(item.id)
        case (.note, "menu"): perform("noteMenu")
        case (_, "menu"): onCopy?(item.copy ?? item.value)
        case (.birthday, _): onCopy?(item.value)
        case (.text, "row"): if item.id != "hiddenPhone" { onCopy?(item.copy ?? item.value) }
        default: break
        }
    }

    private func toggle(_ id: String) {
        if expanded.remove(id) == nil { expanded.insert(id) }
        publishNow()
    }

    /// `peerRows.link(id)`: a link in a row.
    func openRowLink(_ id: String) {
        if id.hasPrefix("more:") { toggle(String(id.dropFirst(5))); return }
        if id == "copy" {
            // A group's or channel's public link; a bought name's opens its card.
            if userId == nil, let name = Self.username(group) { openUsername(name, copies: shareLink() ?? "") } else { onCopy?(shareLink() ?? "") }
            return
        }
        if id.hasPrefix("username:") { openUsername(String(id.dropFirst(9)), copies: "@" + id.dropFirst(9)); return }
        onOpenLink?(id)
    }

    func dateText(_ time: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: strings.language)
        formatter.setLocalizedDateFormatFromTemplate("dMMMyy")
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(time)))
    }
}
