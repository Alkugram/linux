import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// The records news.post.loom draws a post from, measured as the Mac's NewsPostRowItem and NewsExpandedPostLayout.
struct NewsRowBuilder {
    let account: Account, strings: Strings, avatars: Avatars, history: ChatHistoryLibrary, texts: HostTexts
    var palette: Palette { history.palette }

    /// What of a row is not the post itself.
    struct Look: Equatable {
        var key = 0, width: CGFloat = 0
        /// In the chat's column (news.reader.loom): bars, reactions and actions.
        var reader = false
        var expanded = false
        /// "Show more" was pressed.
        var opened = false
        var active = false, liked = false, fading = false, forYou = false
        var hidesLine = false
        var avatar = "own", avatarY: Double = 0
        var burst: Burst?, pulse: Pulse?
        var appearAt: Double = 0, fadeAt: Double = 0
        /// Just came with a refresh: washed with the accent for a while.
        var freshAt: Double = 0, freshDelay: Double = 0
        var now = 0
        struct Burst: Equatable { var kind: String, at: Double }
        struct Pulse: Equatable { var id: String, at: Double }
    }

    static let inset: CGFloat = 14, top: CGFloat = 12, avatar: CGFloat = 18, thumb: CGFloat = 72
    /// The expanded post's text column begins here.
    static let column: CGFloat = 60

    // MARK: Text

    func timeText(_ date: Int, now: Int) -> String {
        let delta = max(0, now - date), day = 86400
        switch delta {
        case 0: return strings("News.PostRowItem.Now")
        case ..<60: return strings.plural("News.PostRowItem.Seconds", delta)
        case ..<3600: return strings.plural("News.PostRowItem.Minutes", delta / 60)
        case ..<day: return strings.plural("News.PostRowItem.Hours", delta / 3600)
        case ..<(7 * day): return strings.plural("News.PostRowItem.Days", delta / day)
        default:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: strings.language)
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
            return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(date)))
        }
    }

    static func lineHeight(_ font: LoomShapedFont) -> CGFloat { ceil(font.ascent + font.descent) }
    static func width(_ text: String, _ font: LoomShapedFont) -> CGFloat {
        ceil(LoomTextLine(text, style: LoomTextStyle(font: font, ink: .color(RGBA.white.loom))).trimmedWidth)
    }

    /// The words of a compact row: the post's own, else what it holds ("Photo").
    func compactText(_ post: NewsPost) -> String {
        let text = post.message.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return text.count > 1000 ? String(text.prefix(1000)) : text
    }
    /// The words of an open post; a post of pictures alone has none.
    static func ownText(_ message: HistoryMessage) -> String {
        if !message.caption.isEmpty { return message.caption }
        let written = ["messageText", "messageRichMessage", "messageAnimatedEmoji", "messagePoll", "messageLocation", "messageVenue", "messageContact", "messageGiveaway", "messageGame", "messageInvoice"]
        return written.contains(message.contentType) || (message.photo == nil && NewsFile.list([message], strings: nil).isEmpty && !isPicture(message)) ? message.text : ""
    }

    // MARK: Media

    static func isPicture(_ message: HistoryMessage) -> Bool { ["messagePhoto", "messageVideo", "messageAnimation"].contains(message.contentType) }
    static func pictures(_ post: NewsPost) -> [HistoryMessage] { post.messages.filter(isPicture) }

    func isProtected(_ post: NewsPost) -> Bool { account.store.chats[post.chatId]?.raw.bool("has_protected_content") ?? false }

    /// "news:<name>": NewsImages gives the picture, and "news:<name>/blur" the blurred one behind it.
    private func image(_ message: HistoryMessage) -> String { history.pictureImage(message).map { NewsImages.prefix + $0 } ?? "" }
    private func duration(_ message: HistoryMessage) -> String {
        guard message.contentType == "messageVideo", let seconds = message.content?.object("video")?.int("duration"), seconds > 0 else { return "" }
        return NewsFile.duration(Int(seconds))
    }
    private func mediaLabel(_ message: HistoryMessage) -> String { MessagePreview.text(TDObject("message", ["content": message.content?.fields ?? [:]])) }

    // MARK: Record

    func record(_ post: NewsPost, _ look: Look) -> (value: Value, height: CGFloat) {
        let chat = account.store.chats[post.chatId], message = post.message
        let marks = PeerMarks(post.chatId, account.store)
        let name = chat?.title ?? "", time = timeText(message.date, now: look.now)
        let text = compactText(post)
        var fields: [String: Value] = [
            "key": .int(look.key), "kind": .string("post"), "mode": .string(look.expanded ? "expanded" : "compact"), "width": .num(look.width),
            "avatar": .string(chat.map { avatars.name(for: $0, size: 36) } ?? avatars.name(letters: "?")), "name": .string(name), "time": .string(time), "date": .int(message.date),
            "identity": .string(post.identity), "active": .bool(look.active), "selected": .bool(look.active), "hides": .bool(look.hidesLine),
            "leading": .list([]), "trailing": .list([]), "fading": .bool(look.fading), "fadeAt": .double(look.fadeAt), "appearAt": .double(look.appearAt), "appearDelay": .double(0.08),
            "label": .string(name + ", " + time), "value": .string(text), "motion": NewsMotion.post, "morph": .record(["duration": .double(0)]), "quiet": .bool(false),
            "switches": .int(0), "cascade": .null, "reader": .bool(look.reader), "cardMatch": look.reader ? .string("news_card_\(look.key)") : .null,
            "text": .list([]), "textPH": .double(0), "fontSize": .double(ChatFont.size),
            "status": .string(marks.mark), "statusIcon": .string(marks.mark.isEmpty ? marks.badge : ""),
            "statusW": .int(marks.any.isEmpty ? 0 : marks.width), "statusH": .int(marks.any.isEmpty ? 0 : 16),
            "thumb": .string(""), "thumbDuration": .string(""), "thumbProtected": .bool(isProtected(post)), "thumbLabel": .string(""), "thumbMatch": .string("news_media_\(look.key)"),
            "files": .list([]), "fresh": .null,
        ]
        if !look.reader {
            fields["leading"] = .list([swipe("displayMode", look.expanded ? "News.PostRowItem.Collapse" : "News.PostRowItem.Expand", look.expanded ? "icon.newsCompact" : "icon.newsExpanded", "gray")])
            if look.forYou {
                fields["trailing"] = .list([swipe("interesting", "News.PostRowItem.Interesting", "icon.newsInteresting", "accent"),
                                            swipe("notInterested", "News.PostRowItem.NotInterested", "icon.newsNotInterested", "red", removes: true)])
            }
        }
        if look.freshAt > 0 {
            fields["fresh"] = .record(["at": .double(look.freshAt), "delay": .double(look.freshDelay), "top": .double(14), "bottom": .double(14), "firstInset": .double(3), "lastInset": .double(3),
                                       "kind": .string(look.reader ? "landing" : "fresh")])
        }
        let height: CGFloat
        if look.expanded { height = expand(post, look, marks, &fields) } else { height = compact(post, look, text, &fields) }
        fields["height"] = .num(height)
        return (.record(LoomRecord(fields)), height)
    }

    private func swipe(_ id: String, _ title: String, _ icon: String, _ color: String, removes: Bool = false) -> Value {
        let tint = color == "gray" ? palette["grayForeground"] : palette[color == "red" ? "redUI" : "accent"]
        return .record(["id": .string(id), "title": .string(strings(title)), "icon": .string(icon), "color": .string(tint.hex), "iconColor": .string(color == "accent" ? palette.underSelectedColor.hex : "#ffffff"),
                        "textColor": .string(palette["grayText"].hex), "destructive": .bool(false), "fill": .bool(removes)])
    }

    private func compact(_ post: NewsPost, _ look: Look, _ text: String, _ fields: inout [String: Value]) -> CGFloat {
        let header = max(Self.avatar, Self.lineHeight(.systemFont(ofSize: 13, weight: .medium)))
        fields["header"] = .num(header)
        let picture = Self.pictures(post).first
        if let picture {
            let name = image(picture)
            // Without its picture yet, the surface behind it shows.
            fields["thumb"] = .string(name.isEmpty ? "clear" : name)
            fields["thumbDuration"] = .string(duration(picture))
            fields["thumbLabel"] = .string(mediaLabel(picture))
        }
        var height = header
        if !text.isEmpty {
            let room = max(30, look.width - Self.inset * 2 - (picture == nil ? 0 : Self.thumb + 12))
            let font = LoomShapedFont.systemFont(ofSize: ChatFont.size)
            let shaped = texts.shape("nc\(look.key)", [TextPiece(text, font, palette["text"])], maxWidth: room)
            fields["text"] = .list([.record(["text": .string(text)])])
            height += 4 + ceil(shaped.size.height / CGFloat(max(1, shaped.lines)) * CGFloat(min(3, shaped.lines)))
        }
        let files = NewsFile.list(post.messages, strings: strings)
        if !files.isEmpty {
            fields["files"] = .list(files.enumerated().map { $1.record($0) })
            height += 4 + 20
        }
        if picture != nil { height = max(height, Self.thumb) }
        return height + Self.top * 2
    }

    // MARK: Expanded

    private func expand(_ post: NewsPost, _ look: Look, _ marks: PeerMarks, _ fields: inout [String: Value]) -> CGFloat {
        let message = post.message, columnW = max(30, min(660, look.width - 74)), x = Self.column
        let nameH = Self.lineHeight(.systemFont(ofSize: 15, weight: .semibold))
        let headerBottom = 12 + nameH
        fields["header"] = .num(nameH)
        var bottom = headerBottom, placed = false
        var out: [String: Value] = [
            "nameH": .num(nameH), "columnW": .num(columnW), "hasMore": .bool(false), "moreTitle": .string(strings("News.ExpandedPostView.ShowMore")), "moreY": .double(0), "moreClip": .double(0),
            "statusW": fields["statusW"]!, "moreInline": .null, "username": .null, "body": .null, "preview": .null, "files": .null, "reactions": .null, "actions": .null, "bar": .null,
            "tiles": .list([]), "grid": .bool(false), "gridW": .double(0), "galleryY": .double(0), "galleryH": .double(0), "galleryW": .double(0),
            "avatarMode": .string(look.avatar), "avatarX": .double(0),
        ]
        if look.reader, let username = username(post.chatId) { out["username"] = .string(username) }

        // The text, folded while it is long: ten lines, in the reader three of more than four.
        let string = Self.ownText(message)
        if !string.isEmpty {
            let font = LoomShapedFont.systemFont(ofSize: look.reader ? 15 : ChatFont.size)
            var style = MessageText(palette: palette, incoming: true, font: font, copyLabel: strings("Text.Context.Copy.Code", fallback: "copy"))
            style.text = palette["text"]
            style.link = palette["link"]
            let shaped = texts.shape("nb\(look.key)", style.pieces(string, entities: MessageText.entities(message, shown: string)), maxWidth: columnW, clickable: true)
            let bodyTop = headerBottom - 4, ty: CGFloat = 4
            let limit = look.reader ? (more: 4, shown: 3) : (more: 10, shown: 10)
            var height = ty + ceil(shaped.size.height)
            var more: CGFloat = 0
            if !look.opened, shaped.lines > limit.more, let end = shaped.geometry?.end(ofLine: limit.shown - 1) {
                height = ty + ceil(end.bottom)
                out["hasMore"] = .bool(true)
                out["moreY"] = .num(bodyTop + height)
                let title = "… " + strings("News.ExpandedPostView.ShowMore"), width = Self.width(title, .systemFont(ofSize: 15))
                if look.reader, end.x + 4 + width <= columnW {
                    out["moreInline"] = .record(["x": .num(end.x), "y": .num(ty + end.baseline), "w": .num(width), "title": .string(title)])
                } else {
                    more = 22
                    out["moreClip"] = .double(26)
                }
            }
            out["body"] = .record(["s": shaped.spans, "tx": .double(0), "ty": .num(ty), "y": .num(bodyTop), "w": .num(columnW), "h": .num(height)])
            bottom = bodyTop + height + more
            placed = true
        }
        if let preview = linkPreview(message, key: look.key, width: columnW) {
            let y = placed ? bottom + 6 : bottom
            out["preview"] = preview.record(y)
            bottom = y + preview.height
            placed = true
        }

        let pictures = Self.pictures(post)
        if !pictures.isEmpty {
            let sizes = pictures.map { history.pictureSize($0) }
            let grid = look.reader ? NewsGallery.grid(sizes, width: columnW) : nil
            let place = grid ?? NewsGallery.strip(sizes, width: columnW)
            let y = placed ? bottom + 6 : bottom
            let size = grid == nil ? CGSize(width: max(look.width, place.size.width + 74), height: place.size.height) : place.size
            out["grid"] = .bool(grid != nil)
            out["gridW"] = .num(size.width); out["galleryW"] = .num(size.width); out["galleryH"] = .num(size.height); out["galleryY"] = .num(y)
            out["tiles"] = .list(zip(pictures, zip(place.frames, sizes)).enumerated().map { index, item in
                let (picture, (frame, own)) = item, name = image(picture)
                var tile: [String: Value] = [
                    "id": .int(index), "x": .num(grid == nil ? x + frame.minX : frame.minX), "w": .num(frame.width), "h": .num(frame.height), "image": .string(name.isEmpty ? "clear" : name),
                    "duration": .string(duration(picture)), "protected": .bool(isProtected(post)), "label": .string(mediaLabel(picture)), "match": .string("news_tile_\(look.key)_\(index)"),
                ]
                if grid != nil { tile["y"] = .num(frame.minY) }
                // One picture of another shape than its place stands whole over itself blurred.
                if look.reader, pictures.count == 1, !name.isEmpty, abs(own.width / own.height - frame.width / frame.height) > 0.01 { tile["blur"] = .string(name + "/blur") }
                return .record(LoomRecord(tile))
            })
            bottom = y + size.height
            placed = true
        }

        let files = NewsFile.list(post.messages, strings: strings)
        if !files.isEmpty {
            let y = placed ? bottom + 6 : bottom
            out["files"] = .record(["y": .num(y), "rows": .list(files.enumerated().map { $1.record($0, progress: progress($1.message)) })])
            bottom = y + CGFloat(files.count) * 44 + CGFloat(files.count - 1) * 4
            placed = true
        }

        guard look.reader else {
            fields["x"] = .record(LoomRecord(out))
            return max(48, bottom) + 12
        }
        let shareable = !isProtected(post), burst = look.burst.map { Value.record(["kind": .string($0.kind), "at": .double($0.at)]) } ?? .null
        out["bar"] = .record(["share": .bool(shareable), "feedback": .bool(look.forYou), "liked": .bool(look.liked), "views": count(message.channel?.views), "forwards": count(message.channel?.forwards),
                              "burst": burst, "motion": .bool(true)])
        if let reactions = reactions(message, look, width: columnW) {
            let y = placed ? bottom + 8 : bottom
            out["reactions"] = reactions.record(y)
            bottom = y + reactions.height
            placed = true
        }
        let actionsY = placed ? bottom + 4 : bottom
        out["actions"] = .record([
            "y": .num(actionsY), "comments": .bool(message.channel?.replies != nil), "commentCount": count(message.channel?.replies), "forward": .bool(shareable), "forwards": count(message.channel?.forwards),
            "views": count(message.channel?.views), "feedback": .bool(look.forYou), "liked": .bool(look.liked),
        ])
        fields["x"] = .record(LoomRecord(out))
        return max(48, actionsY + 30) + 6
    }

    func username(_ chat: Int64) -> String? {
        account.store.chats[chat]?.raw.object("type")?.int("supergroup_id").flatMap { account.store.supergroups[$0] }?.object("usernames")?.string("editable_username").flatMap { $0.isEmpty ? nil : $0 }
            ?? account.store.chats[chat]?.raw.object("type")?.int("supergroup_id").flatMap { account.store.supergroups[$0]?.object("usernames")?.fields["active_usernames"] as? [String] }?.first
    }

    private func count(_ n: Int?) -> Value { n.flatMap { $0 > 0 ? .string(ChatHistoryLibrary.pretty($0)) : nil } ?? .null }
    /// How much of a file is here while it loads; -1 when it is not loading.
    private func progress(_ message: HistoryMessage) -> Double {
        guard case let state = account.files.state(message.file), state.isActive else { return -1 }
        return state.progress
    }

    private func reactions(_ message: HistoryMessage, _ look: Look, width: CGFloat) -> (record: (CGFloat) -> Value, height: CGFloat)? {
        guard !message.reactions.isEmpty else { return nil }
        let accent = palette["accent"], gold = RGBA(hex: 0xffac04), surface = palette["background"]
        var chips: [Value] = [], x: CGFloat = 0, rows: CGFloat = 1
        for reaction in message.reactions {
            let stars = reaction.paid == true, tint = stars ? gold : accent, count = ChatHistoryLibrary.pretty(reaction.count)
            let w = 9 + 20 + 6 + Self.width(count, .systemFont(ofSize: 13)) + 11
            if x > 0, x + w > width { x = 0; rows += 1 }
            x += w + 6
            var chip: [String: Value] = [
                "id": .string(stars ? "s" : reaction.key ?? ""), "count": .string(count), "chosen": .bool(reaction.chosen), "w": .num(w), "h": .double(28), "stars": .bool(stars), "emoji": .null, "file": .null,
                "selection": .string(tint.hex), "fgSelected": .string(stars ? "#ffffff" : palette.underSelectedColor.hex),
                "chipBg": .string(surface.mixed(with: tint, stars ? 0.2 : 0.15).hex), "chipFg": .string((stars ? gold : palette.isDark ? palette["text"] : accent).hex),
            ]
            if stars { chip["starIcon"] = .string("icon.newsReactionStar") }
            else if let id = reaction.customEmojiId { chip["file"] = .string(CustomEmoji.media(id)) }
            else { chip["emoji"] = .string(reaction.emoji) }
            chips.append(.record(LoomRecord(chip)))
        }
        let pulse = look.pulse.map { Value.record(["id": .string($0.id), "at": .double($0.at)]) } ?? .null
        return ({ .record(["y": .num($0), "pulse": pulse, "motion": .bool(true), "chips": .list(chips), "canReact": .bool(true), "canAdd": .bool(false), "add": .list([])]) }, rows * 28 + (rows - 1) * 6)
    }

    // MARK: Link preview

    private func linkPreview(_ message: HistoryMessage, key: Int, width: CGFloat) -> (record: (CGFloat) -> Value, height: CGFloat)? {
        guard message.contentType == "messageText", let page = message.content?.object("link_preview") else { return nil }
        let accent = palette["accent"], ink = palette["text"], room = width - 11 - 9
        var pieces: [TextPiece] = []
        func add(_ text: String?, _ weight: LoomShapedFont.Weight, _ color: RGBA) {
            guard let text, !text.isEmpty else { return }
            pieces.append(TextPiece((pieces.isEmpty ? "" : "\n") + text, .systemFont(ofSize: 13, weight: weight), color))
        }
        add(page.string("site_name"), .medium, accent)
        add(page.string("title"), .medium, ink)
        add(page.object("description")?.string("text").map { $0.count > 280 ? String($0.prefix(280)) + "…" : $0 }, .regular, ink)
        guard !pieces.isEmpty else { return nil }
        let shaped = texts.shape("np\(key)", pieces, maxWidth: room)
        let h = 6 + ceil(shaped.size.height) + 7
        func box(_ id: String, _ x: CGFloat, _ w: CGFloat, _ color: RGBA, _ corner: (Double, Double)) -> Value {
            .record(["k": .string("r"), "i": .string(id), "x": .num(x), "y": .double(0), "w": .num(w), "h": .num(h), "u": .bool(true), "cv": .bool(false), "c": .string(color.hex), "a": .double(1), "bc": .string("clear"), "bw": .double(0),
                     "r": .double(0), "tl": .double(corner.0), "bl": .double(corner.0), "tr": .double(corner.1), "br": .double(corner.1)])
        }
        let under: [Value] = [box("np\(key)box", 3, width - 3, accent.withAlpha(0.1), (0, 5)), box("np\(key)bar", 0, 3, accent, (3, 0))]
        let record: (CGFloat) -> Value = { y in
            .record(["parts": .list([.record(["s": shaped.spans, "x": .double(11), "y": .double(6)])]), "under": .list(under), "over": .list([]), "ox": .double(0), "oy": .double(0), "y": .num(y), "w": .num(width), "h": .num(h),
                     "anchors": .list([.record(["id": .string("page"), "x": .double(0), "y": .double(0), "w": .num(width), "h": .num(h)])])])
        }
        return (record, h)
    }
}

/// A file, song or voice message of a post (NewsPostFile).
struct NewsFile {
    var message: HistoryMessage, kind: String, name: String, sub: String, badge = ""

    static func duration(_ seconds: Int) -> String { String(format: "%d:%02d", max(0, seconds) / 60, max(0, seconds) % 60) }

    static func list(_ messages: [HistoryMessage], strings: Strings?) -> [NewsFile] {
        Array(messages.compactMap { message -> NewsFile? in
            guard ["messageDocument", "messageAudio", "messageVoiceNote"].contains(message.contentType) else { return nil }
            guard let strings else { return NewsFile(message: message, kind: "", name: "", sub: "") }
            let content = message.content, file = message.file
            let bytes = file?.int("size").flatMap { $0 > 0 ? $0 : nil } ?? file?.int("expected_size") ?? 0
            let size = bytes > 0 ? SettingsLibrary.size(bytes) : nil
            func own(_ text: String?) -> String? { text.flatMap { $0.isEmpty ? nil : $0 } }
            switch message.contentType {
            case "messageVoiceNote":
                return NewsFile(message: message, kind: "voice", name: strings("News.File.VoiceMessage"), sub: [duration(Int(content?.object("voice_note")?.int("duration") ?? 0)), size].compactMap { $0 }.joined(separator: " · "))
            case "messageAudio":
                let audio = content?.object("audio"), seconds = Int(audio?.int("duration") ?? 0)
                return NewsFile(message: message, kind: "music", name: own(audio?.string("title")) ?? own(audio?.string("file_name")) ?? strings("News.File.Default"),
                                sub: [own(audio?.string("performer")), seconds > 0 ? duration(seconds) : nil].compactMap { $0 }.joined(separator: " · "))
            default:
                let name = own(content?.object("document")?.string("file_name")), ext = name.map { ($0 as NSString).pathExtension.uppercased() } ?? ""
                return NewsFile(message: message, kind: "document", name: name ?? strings("News.File.Default"), sub: size ?? "", badge: String(ext.prefix(4)))
            }
        }.prefix(10))
    }

    func record(_ id: Int, progress: Double = -1) -> Value {
        .record(["id": .int(id), "kind": .string(kind), "name": .string(name), "sub": .string(sub), "badge": .string(badge), "thumb": .string(""), "progress": .double(progress)])
    }
}

/// Where a post's pictures lie (NewsGalleryGeometry): in the reader one to four fill a block, otherwise they stand in a strip
/// 270 high.
enum NewsGallery {
    private static func aspect(_ s: CGSize) -> CGFloat { s.width > 0 && s.height > 0 ? s.width / s.height : 1 }

    static func strip(_ sizes: [CGSize], width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        let column = max(1, width)
        guard !sizes.isEmpty else { return ([], .zero) }
        if sizes.count == 1 {
            let ratio = aspect(sizes[0]), w = max(min(column, floor(270 * ratio)), min(column, 120))
            let rect = CGRect(x: 0, y: 0, width: w, height: min(270, floor(w / ratio)))
            return ([rect], rect.size)
        }
        var frames: [CGRect] = [], x: CGFloat = 0
        for size in sizes {
            let w = min(column, max(120, floor(270 * aspect(size))))
            frames.append(CGRect(x: x, y: 0, width: w, height: 270))
            x += w + 4
        }
        return (frames, CGSize(width: x - 4, height: 270))
    }

    static func grid(_ sizes: [CGSize], width: CGFloat) -> (frames: [CGRect], size: CGSize)? {
        let column = floor(max(1, width)), gap: CGFloat = 2, cap = floor(min(column * 0.75, 420))
        if sizes.count == 1 {
            let ratio = aspect(sizes[0]), h = floor(min(column / ratio, cap)), w = ratio > 1 ? column : floor(min(column, h * ratio))
            return ([CGRect(x: 0, y: 0, width: w, height: h)], CGSize(width: w, height: h))
        }
        let h = floor(min(column * 0.5625, cap)), half = floor((column - gap) / 2), top = floor((h - gap) / 2), right = half + gap, rest = column - half - gap, low = top + gap
        let frames: [CGRect]
        switch sizes.count {
        case 2: frames = [CGRect(x: 0, y: 0, width: half, height: h), CGRect(x: right, y: 0, width: rest, height: h)]
        case 3: frames = [CGRect(x: 0, y: 0, width: half, height: h), CGRect(x: right, y: 0, width: rest, height: top), CGRect(x: right, y: low, width: rest, height: h - low)]
        case 4: frames = [CGRect(x: 0, y: 0, width: half, height: top), CGRect(x: right, y: 0, width: rest, height: top), CGRect(x: 0, y: low, width: half, height: h - low), CGRect(x: right, y: low, width: rest, height: h - low)]
        default: return nil
        }
        return (frames, CGSize(width: column, height: h))
    }
}

/// "news:<a picture's name in the history>", and the same with "/blur" for the blurred one behind a video or a picture
/// that does not fill its place.
public enum NewsImages {
    static let prefix = "news:"
    nonisolated(unsafe) private static var blurred: [String: LoomCGImage] = [:]

    public static func image(_ name: String, from history: ChatHistoryLibrary) -> LoomCGImage? {
        guard name.hasPrefix(prefix) else { return nil }
        let own = String(name.dropFirst(prefix.count))
        guard own.hasSuffix("/blur") else { return history.image(own) }
        if let image = blurred[own] { return image }
        guard let source = history.image(String(own.dropLast(5))), let made = ChatHistoryLibrary.blurredImage(source) else { return nil }
        if blurred.count > 32 { blurred.removeAll() }
        blurred[own] = made
        return made
    }
}
