import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// Calls, invoices, giveaways, games, stories and what this version cannot show.
extension ChatHistoryLibrary {
    /// Content drawn in a bubble of its own (`cardBubble`), which carries its reactions.
    static let bubbleCards: Set<String> = [
        "messagePoll", "messageChecklist", "messageVenue", "messageContact", "messageCall", "messageGroupCall", "messageInvoice", "messageGiveaway", "messageGiveawayWinners",
        "messageGame", "messageStory", "messageChecklist",
    ]

    func contentCard(_ message: HistoryMessage, _ context: MediaRowContext, _ content: TDObject) -> (CGFloat, Value)? {
        switch message.contentType {
        case "messageCall", "messageGroupCall": return callRow(message, context, content)
        case "messageInvoice": return invoiceRow(message, context, content)
        case "messageGiveaway", "messageGiveawayWinners": return giveawayRow(message, context, content)
        case "messageGame": return gameRow(message, context, content)
        case "messageStory": return content.bool("via_mention") ? storyMentionRow(message, content) : storyRow(message, context, content)
        default: return nil
        }
    }

    /// The row draws its message's reactions itself, in its bubble.
    static func hasOwnReactions(_ message: HistoryMessage) -> Bool {
        bubbleCards.contains(message.contentType) || (message.contentType == "messageLiveLocation" && (message.content?.int("expires_in") ?? 0) > 0)
    }

    /// What a bubble says for content without a drawing of its own: never the type's name.
    static func unsupportedText(_ message: HistoryMessage, _ strings: Strings) -> String? {
        let known: Set<String> = ["messageText", "messageRichMessage", "messagePhoto", "messageVideo", "messageAnimation", "messageAudio", "messageVoiceNote",
                                  "messageVideoNote", "messageDocument", "messageSticker", "messageAnimatedEmoji", "messagePoll", "messageChecklist", "messagePaidMedia",
                                  "messageLocation", "messageLiveLocation", "messageVenue", "messageContact", "messageDice", "messageStakeDice", ""]
        guard !known.contains(message.contentType), !message.isService else { return nil }
        // A bot's widget where it cannot be drawn (no WebKitGTK; else Widgets/): what it is and its caption, unless they are
        // switched off (ChatCompactWidgetMediaItem on the Mac), when it is a message like any this version cannot show.
        if message.contentType == "messageWidget", !AlkuGramSwitch.disableBotWidgets.isOn {
            let caption = message.content?.object("caption")?.string("text") ?? ""
            return "🧩 " + strings("TextUtils.Widget", fallback: "Widget") + (caption.isEmpty ? "" : "\n" + caption)
        }
        return strings("Chat.Message.UnsupportedNew", fallback: "This message is not supported in your version of Telegram. Please update to the latest version.")
    }

    private func colors(_ message: HistoryMessage) -> (text: RGBA, gray: RGBA, activity: RGBA, side: String) {
        let side = message.isIncoming ? "incoming" : "outgoing"
        return (palette["textBubble_\(side)"], palette["grayTextBubble_\(side)"], palette["webPreviewActivityBubble_\(side)"], side)
    }

    // MARK: - Calls

    /// "32 sec", "5 min" (String.stringForShortCallDurationSeconds).
    func shortDuration(_ seconds: Int) -> String {
        seconds < 60 ? strings.plural("Call.ShortSeconds", seconds) : strings.plural("Call.ShortMinutes", seconds / 60)
    }

    /// ChatCompactCallCard: the phone (a camera for a video call) at the left, the title in 13 medium at 46 and under
    /// it an arrow with the duration, or why there was none.
    func callRow(_ message: HistoryMessage, _ context: MediaRowContext, _ content: TDObject) -> (CGFloat, Value) {
        let (text, gray, _, side) = colors(message)
        let key = "\(message.chatId):\(message.id)"
        let outgoing = message.isOutgoing, group = message.contentType == "messageGroupCall"
        let video = content.bool("is_video") && !group
        let duration = Int(content.int("duration") ?? 0)
        let direction = strings("Chat.\(video ? "VideoCall" : "Call").\(outgoing ? "Outgoing" : "Incoming")", fallback: outgoing ? "Outgoing Call" : "Incoming Call")
        var title = direction, subtitle: String, failed = false
        if group {
            if content.bool("was_missed") {
                title = strings("Chat.Service.DeclinedGroupCall", fallback: "Declined Group Call")
            } else if duration == 0, !content.bool("is_active"), message.date < Int(Date().timeIntervalSince1970) - 30 {
                title = strings("Chat.Service.MissedGroupCall", fallback: "Missed Group Call")
            } else {
                title = outgoing ? strings("Chat.Service.OutgoingGroupCall", fallback: "Outgoing Group Call") : strings("Chat.Service.IncomingGroupCall", fallback: "Incoming Group Call")
            }
            subtitle = direction + (duration > 0 ? ", " + shortDuration(duration) : "")
        } else if duration > 0 {
            subtitle = shortDuration(duration)
        } else {
            subtitle = outgoing ? strings("Chat.Service.Call.Cancelled", fallback: "Cancelled") : strings("Chat.Service.Call.Missed", fallback: "Missed")
            failed = true
        }
        let available = cardBlockWidth(message, context) - 46
        let titleLine = texts.shape("clt\(key)", [TextPiece(Self.oneLine(title, nameFont, available), nameFont, text)], maxWidth: 10_000)
        let subtitleLine = texts.shape("cls\(key)", [TextPiece(Self.oneLine(subtitle, bodyFont, available - 20), bodyFont, gray)], maxWidth: 10_000)
        let arrow = CGSize(width: 9, height: 9)
        let last = 46 + arrow.width + 4 + subtitleLine.size.width, dated = last + bubbleStamp(message).right.width + 10
        var width = max(46 + titleLine.size.width, last)
        // ChatCompactCardGeometry.call: widened for the time to stand beside the last line.
        if message.listed != true, dated <= cardBlockWidth(message, context) { width = max(width, dated) }
        return cardBubble(message, context, contentWidth: width, contentHeight: 36, lastLine: last) { origin, _, d in
            d.image("icon.callCard\(video ? "Video" : "").\(side)", CGRect(x: origin.x, y: origin.y + 3, width: 30, height: 30))
            d.text(titleLine, origin.x + 46, origin.y)
            let y = origin.y + titleLine.size.height + 3
            d.image(failed ? (outgoing ? "icon.callArrowCancelled" : "icon.callArrowMissed") : "icon.callArrow",
                    CGRect(x: origin.x + 46, y: origin.y + 36 - 4 - arrow.height, width: arrow.width, height: arrow.height))
            d.text(subtitleLine, origin.x + 46 + arrow.width + 4, y)
            // A group call that is over cannot be joined.
            if group, duration > 0 { return }
            self.pendingHits.append(HistoryHit(rect: CGRect(x: origin.x, y: origin.y, width: width, height: 36), target: "call:\(message.chatId):\(message.id)"))
        }
    }

    // MARK: - Invoices and games

    /// ChatCompactInvoiceCard: the product's picture (200 high at most), its title in the link colour, the price with
    /// "INVOICE" (or "RECEIPT" once paid) and the description.
    func invoiceRow(_ message: HistoryMessage, _ context: MediaRowContext, _ content: TDObject) -> (CGFloat, Value) {
        let (text, _, _, side) = colors(message)
        let info = content.object("product_info"), currency = content.string("currency") ?? ""
        let link = palette["linkBubble_\(side)"]
        var pieces = [TextPiece(info?.string("title") ?? "", nameFont, link)]
        let test = content.bool("is_test") ? " (Test)" : ""
        if (content.int("receipt_message_id") ?? 0) != 0 {
            pieces.append(TextPiece("\n" + strings("Checkout.Receipt.Title", fallback: "Receipt").uppercased() + test, nameFont, text))
        } else {
            pieces.append(TextPiece("\n" + ServiceText.money(content.int("total_amount") ?? 0, currency) + " " + strings("Message.InvoiceLabel", fallback: "Invoice").uppercased() + test, nameFont, text))
        }
        let description = info?.object("description")?.string("text") ?? ""
        if !description.isEmpty { pieces.append(TextPiece("\n" + description, bodyFont, text)) }
        return pictureCard(message, context, id: "iv", pieces, photo: info?.object("photo"), maxHeight: 200)
    }

    /// A game: its picture, title and what it is about (WPGameLayout).
    func gameRow(_ message: HistoryMessage, _ context: MediaRowContext, _ content: TDObject) -> (CGFloat, Value) {
        let (text, _, activity, _) = colors(message)
        let game = content.object("game")
        var pieces = [TextPiece(game?.string("title") ?? "", nameFont, activity)]
        let words = game?.object("text")?.string("text").flatMap { $0.isEmpty ? nil : $0 } ?? game?.string("description") ?? ""
        if !words.isEmpty { pieces.append(TextPiece("\n" + words, bodyFont, text)) }
        return pictureCard(message, context, id: "gm", pieces, photo: game?.object("photo"), maxHeight: 200)
    }

    /// A picture over a few lines of text, in one bubble.
    private func pictureCard(_ message: HistoryMessage, _ context: MediaRowContext, id: String, _ pieces: [TextPiece], photo: TDObject?, maxHeight: CGFloat,
                             target: String? = nil) -> (CGFloat, Value) {
        let room = cardBlockWidth(message, context)
        var size: CGSize?, image: String?
        if let picture = Self.previewPicture(photo.map { TDObject("photoHolder", ["photo": $0.fields]) }), picture.size.width > 0, picture.size.height > 0 {
            let fitted = Self.aspectFitted(picture.size, CGSize(width: min(320, room), height: maxHeight))
            size = CGSize(width: floor(fitted.width), height: floor(fitted.height))
            image = photoPath(fileId: picture.fileId, local: picture.path).map { "photo:\(picture.fileId):" + $0 }
                ?? photo.flatMap { visualThumbnail($0, key: "\(message.chatId):\(message.id)") }
        }
        let body = texts.shape("\(id)\(message.chatId):\(message.id)", pieces, maxWidth: max(200, size?.width ?? room))
        let top = size.map { $0.height + 7 } ?? 0
        return cardBubble(message, context, contentWidth: max(size?.width ?? 0, body.size.width), contentHeight: top + body.size.height, lastLine: body.lastLine) { origin, _, d in
            if let size {
                let frame = CGRect(origin: origin, size: size)
                d.box(frame, self.palette["grayText"].withAlpha(0.2), radius: 6, image: image)
                if let target { self.pendingHits.append(HistoryHit(rect: frame, target: target)) }
            }
            d.text(body, origin.x, origin.y + top)
        }
    }

    // MARK: - Giveaways

    /// ChatCompactGiveawayCard: the gift with its badge, then centred texts: the prizes, who takes part (the channels
    /// as chips) and when the winners are drawn; or the winners.
    func giveawayRow(_ message: HistoryMessage, _ context: MediaRowContext, _ content: TDObject) -> (CGFloat, Value) {
        let (text, gray, activity, _) = colors(message)
        let key = "\(message.chatId):\(message.id)"
        let maxWidth = min(cardBlockWidth(message, context), 260)
        let boldFont = nameFont
        func shaped(_ id: String, _ pieces: [ServiceText.Piece], _ width: CGFloat? = nil, bold: Bool = false) -> HostTexts.Shaped {
            texts.shape("gw\(id)\(key)", pieces.map { TextPiece($0.text, bold || $0.bold ? boldFont : bodyFont, $0.link == nil ? text : activity, link: $0.link) },
                        maxWidth: width ?? maxWidth, centered: true)
        }
        func plural(_ key: String, _ count: Int, _ more: ServiceText.Piece...) -> [ServiceText.Piece] {
            ServiceText.fill(strings.pluralTemplate(key, count), [ServiceText.Piece("\(count)")] + more)
        }
        let prize = content.object("prize")
        let stars = prize?.type == "giveawayPrizeStars" ? Int(prize?.int("star_count") ?? 0) : nil
        let count = Int(content.int("winner_count") ?? 0), months = Int(prize?.int("month_count") ?? 0)
        let starWords = stars.map { ServiceText.Piece(strings.plural("Chat.Giveaway.Message.Stars", $0).replacingOccurrences(of: "**", with: ""), bold: true) }

        /// The rows from top to bottom, with the space after each.
        var rows: [(HostTexts.Shaped, CGFloat)] = []
        var chips: [(id: Int64, text: HostTexts.Shaped, frame: CGRect)] = []
        var chipsAfter = 0, chipsHeight: CGFloat = 0, button: HostTexts.Shaped?
        var peers: [Int64]
        if message.contentType == "messageGiveaway" {
            let parameters = content.object("parameters")
            peers = [parameters?.int("boosted_chat_id") ?? 0] + (parameters?.ints("additional_chat_ids") ?? [])
            rows.append((shaped("h", [.init(strings("Chat.Giveaway.Message.PrizeTitle", fallback: "Giveaway Prizes"))], bold: true), 5))
            if let more = parameters?.string("prize_description"), !more.isEmpty {
                rows.append((shaped("d", [.init("\(count)", bold: true), .init(" " + more)]), 3))
                rows.append((texts.shape("gww\(key)", [TextPiece(strings("Giveaway.With", fallback: "with"), bodyFont, gray)], maxWidth: maxWidth, centered: true), 5))
            }
            if let starWords {
                let winners = plural("Chat.Giveaway.Message.StarWinners", count)
                rows.append((shaped("p", ServiceText.fill(strings("Chat.Giveaway.Message.Stars.PrizeText", fallback: "%1$@ will be distributed\n%2$@."), [starWords])
                    .flatMap { $0.text.hasSuffix("\n.") ? [ServiceText.Piece(String($0.text.dropLast(1)))] + winners + [ServiceText.Piece(".")] : $0.text.hasSuffix(" .") ? [ServiceText.Piece(String($0.text.dropLast(1)))] + winners + [ServiceText.Piece(".")] : [$0] }), 10))
            } else {
                rows.append((shaped("p", plural("Chat.Giveaway.Message.Subscriptions", count) + [.init("\n")] + plural("Chat.Giveaway.Message.Months", months)), 10))
            }
            let many = peers.count > 1 ? "Many" : ""
            rows.append((shaped("a", [.init(parameters?.bool("only_new_members") == true
                ? strings("Chat.Giveaway.Message.ParticipantsNew\(many)", fallback: "All users who join this channel after this announcement:")
                : strings("Chat.Giveaway.Message.Participants\(many)", fallback: "All subscribers of this channel:"))]), 5))
            chipsAfter = rows.count
            let countries = (parameters?.fields["country_codes"] as? [String] ?? []).map { code in
                String(String.UnicodeScalarView(code.uppercased().unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) })) + (TimeFormat.locale.localizedString(forRegionCode: code) ?? code)
            }
            if !countries.isEmpty {
                var list = countries.dropLast().joined(separator: strings("Chat.Giveaway.Message.CountriesDelimiter", fallback: ", "))
                if let last = countries.last { list += (list.isEmpty ? "" : strings("Chat.Giveaway.Message.CountriesLastDelimiter", fallback: " and ")) + last }
                rows.append((shaped("c", [.init(strings("Chat.Giveaway.Message.CountriesFrom", fallback: "from %@").replacingOccurrences(of: "%@", with: list))]), 10))
            }
            rows.append((shaped("w", [.init(strings("Chat.Giveaway.Message.DateTitle", fallback: "Winners Selection Date"), bold: true),
                                      .init("\n" + ServiceText.date(parameters?.int("winners_selection_date") ?? 0))]), 0))
            button = texts.shape("gwb\(key)", [TextPiece(strings("Chat.Message.Giveaway.LearnMore", fallback: "LEARN MORE"), nameFont, activity)], maxWidth: maxWidth)
        } else {
            peers = content.ints("winner_user_ids")
            rows.append((shaped("h", plural("Chat.Giveaway.Message.WinnersSelectedTitle", count), bold: true), 5))
            let source = content.int("giveaway_message_id") ?? 0
            let inHere = content.int("boosted_chat_id") == message.chatId && source != 0
            rows.append((shaped("p", plural("Chat.Giveaway.Message.WinnersSelectedText", count).map { ServiceText.Piece($0.text, bold: $0.bold, link: $0.link != nil && inHere ? "reply:\(source)" : nil) }), 10))
            chipsAfter = rows.count
            if let starWords { rows.append((shaped("w", plural("Chat.Giveaway.Message.WinnersInfo.Star", count, starWords)), 0)) }
            else { rows.append((shaped("w", plural("Chat.Giveaway.Message.WinnersInfo", count)), 0)) }
        }
        let width = max(rows.map(\.0.size.width).max() ?? 0, button.map { $0.size.width + 40 } ?? 0, 140)

        // The chips: two in a line at most, each line centred.
        peers.removeAll { $0 == 0 }
        var lines: [[(Int64, HostTexts.Shaped, CGFloat)]] = [[]]
        for peer in peers {
            let name = account.store.chats[peer]?.title ?? account.store.users[peer]?.name ?? strings("Chat.Service.Premium.Unknown", fallback: "Unknown user")
            let label = texts.shape("gwc\(key):\(peer)", [TextPiece(Self.oneLine(name, nameFont, width - 46), nameFont, activity)], maxWidth: 10_000)
            let w = 1 + 18 + 5 + label.size.width + 5
            let used = lines[lines.count - 1].reduce(0) { $0 + $1.2 + 5 }
            if !lines[lines.count - 1].isEmpty, used + w > width || lines[lines.count - 1].count == 2 { lines.append([]) }
            lines[lines.count - 1].append((peer, label, w))
        }
        for (index, line) in lines.enumerated() where !line.isEmpty {
            var x = ((width - line.reduce(-5) { $0 + $1.2 + 5 }) / 2).rounded(.down)
            for (peer, label, w) in line {
                chips.append((peer, label, CGRect(x: x, y: CGFloat(index) * 25, width: w, height: 20)))
                x += w + 5
            }
            chipsHeight = CGFloat(index) * 25 + 20
        }
        let sticker: CGFloat = 90
        let picture = texts.shape("gws\(key)", [TextPiece(message.contentType == "messageGiveaway" ? "🎁" : "🏆", LoomShapedFont.systemFont(ofSize: 68), text)], maxWidth: 1000)
        let badgeColor = stars == nil ? palette["accent"] : RGBA(1, 172 / 255, 4 / 255)
        let badge = texts.shape("gwn\(key)", [TextPiece(stars.map { "\($0)" } ?? "X\(count)", LoomShapedFont.systemFont(ofSize: 11, weight: .bold), Palette.onFillColor(badgeColor))], maxWidth: 1000)
        let height = sticker + 10 + rows.reduce(0) { $0 + $1.0.size.height + $1.1 } + (chips.isEmpty ? 0 : chipsHeight + 10) + (button != nil ? 10 + 30 : 0)
        return cardBubble(message, context, contentWidth: width, contentHeight: height, lastLine: nil) { origin, bubble, d in
            func hit(_ rect: CGRect, _ target: String) { self.pendingHits.append(HistoryHit(rect: rect, target: target)) }
            func centred(_ s: HostTexts.Shaped, _ y: CGFloat) {
                let x = origin.x + ((width - s.size.width) / 2).rounded(.down)
                d.text(s, x, y)
                for link in s.links { hit(link.rect.offsetBy(dx: x, dy: y), link.target) }
            }
            centred(picture, origin.y + ((sticker - picture.size.height) / 2).rounded())
            let bw = max(badge.size.width + 16, badge.size.height + 7), bh = badge.size.height + 7
            let plate = CGRect(x: origin.x + ((width - bw) / 2).rounded(), y: origin.y + sticker - bh + 5, width: bw, height: bh)
            d.box(plate, self.palette[message.isIncoming ? "bubbleBackground_incoming" : "bubbleBackground_outgoing"], radius: bh / 2)
            d.box(plate.insetBy(dx: 2, dy: 2), badgeColor, radius: bh / 2 - 2)
            d.text(badge, plate.minX + ((bw - badge.size.width) / 2).rounded(), plate.minY + ((bh - badge.size.height) / 2).rounded())
            var y = origin.y + sticker + 10
            for (index, row) in rows.enumerated() {
                if index == chipsAfter, !chips.isEmpty {
                    for chip in chips {
                        let frame = chip.frame.offsetBy(dx: origin.x, dy: y)
                        d.box(frame, activity.withAlpha(0.2), radius: 10)
                        d.image(self.avatarName(chip.id, size: 18), CGRect(x: frame.minX + 1, y: frame.minY + 1, width: 18, height: 18))
                        d.text(chip.text, frame.minX + 24, frame.minY + ((20 - chip.text.size.height) / 2).rounded())
                        hit(frame, "peer:\(chip.id)")
                    }
                    y += chipsHeight + 10
                }
                centred(row.0, y)
                y += row.0.size.height + row.1
            }
            if let button {
                let frame = CGRect(x: origin.x, y: y + 10, width: width, height: 30)
                d.box(frame, activity.withAlpha(0.1), radius: 4)
                d.text(button, frame.minX + ((width - button.size.width) / 2).rounded(), frame.minY + ((30 - button.size.height) / 2).rounded(.down))
                hit(frame, "giveaway:\(message.chatId):\(message.id)")
            }
        }
    }

    // MARK: - Stories

    /// The story a message shows, asked for once (`getStory` is a read: nobody learns of it). nil: not here yet;
    /// `.some(nil)`: it is gone.
    func story(_ content: TDObject) -> StoryItem?? {
        guard let poster = content.int("story_poster_chat_id"), let id = content.int("story_id") else { return .some(nil) }
        if let known = account.stories.story(poster, Int(id)) { return .some(StoryItem(known)) }
        let key = "\(poster):\(id)"
        if storiesGone.contains(key) { return .some(nil) }
        guard loadsFromServer else { return .some(nil) }
        if storiesAsked.insert(key).inserted {
            account.client.send(TDObject("getStory", ["story_poster_chat_id": poster, "story_id": id, "only_local": false])) { [weak self] result in
                guard let self else { return }
                if result.type == "story" { self.account.stories.insert(result) } else { self.storiesGone.insert(key) }
                self.setNeedsUpdate()
            }
        }
        return nil
    }

    private func storyPicture(_ story: StoryItem, _ raw: TDObject?, key: String) -> String? {
        let content = raw?.object("content")
        if case let .photo(file?, _, _) = story.media, let id = file.int("id") {
            let local = file.object("local")
            // Demo stories' pictures are the viewer's.
            if let path = local?.string("path"), path.hasPrefix("demo:story:") { return "media:viewer:" + path }
            if let path = photoPath(fileId: id, local: local?.bool("is_downloading_completed") == true ? local?.string("path") : nil) { return "photo:\(id):" + path }
        }
        return (content?.object("video") ?? content?.object("photo")).flatMap { visualThumbnail($0, key: "story:" + key) }
    }

    /// A story sent to the chat: whose it is over its picture (9 to 16, 280 high), a click opens it.
    func storyRow(_ message: HistoryMessage, _ context: MediaRowContext, _ content: TDObject) -> (CGFloat, Value) {
        let (text, _, activity, _) = colors(message)
        let key = "\(message.chatId):\(message.id)"
        let poster = content.int("story_poster_chat_id") ?? 0, id = content.int("story_id") ?? 0
        let found = story(content)
        let name = account.store.chats[poster]?.title ?? account.store.users[poster]?.name ?? ""
        if case .some(.none) = found {
            // Mac: "Expired Story" in place of the picture.
            let line = texts.shape("sx\(key)", [TextPiece(strings("ChatList.Story.Expired", fallback: "Expired Story"), nameFont, activity)] + (name.isEmpty ? [] : [TextPiece("\n" + name, bodyFont, text)]),
                                   maxWidth: cardBlockWidth(message, context) - 20)
            return cardBubble(message, context, contentWidth: line.size.width + 10, contentHeight: line.size.height, lastLine: 10 + line.lastLine) { origin, _, d in
                d.box(CGRect(x: origin.x, y: origin.y, width: 3, height: line.size.height), activity, radius: 1.5)
                d.text(line, origin.x + 10, origin.y)
            }
        }
        let item = found ?? nil
        let head = texts.shape("sh\(key)", [TextPiece(strings("ChatList.Story", fallback: "Story"), nameFont, activity)] + (name.isEmpty ? [] : [TextPiece("\n" + Self.oneLine(name, bodyFont, 170), bodyFont, text)]), maxWidth: 170)
        let size = CGSize(width: 170, height: 302)
        let caption = item?.caption ?? ""
        let below = caption.isEmpty ? nil : texts.shape("sc\(key)", [TextPiece(caption.count > 200 ? caption.prefix(200) + "…" : caption, bodyFont, text)], maxWidth: size.width)
        let picture = item.flatMap { storyPicture($0, account.stories.story(poster, Int(id)), key: key) }
        let top = head.size.height + 6
        return cardBubble(message, context, contentWidth: size.width, contentHeight: top + size.height + (below.map { $0.size.height + 6 } ?? 0), lastLine: below?.lastLine) { origin, _, d in
            d.text(head, origin.x, origin.y)
            let frame = CGRect(x: origin.x, y: origin.y + top, width: size.width, height: size.height)
            d.box(frame, activity.withAlpha(0.15), radius: 8, image: picture)
            if case .video? = item?.media {
                let play = CGRect(x: frame.midX - 20, y: frame.midY - 20, width: 40, height: 40)
                d.box(play, RGBA(0, 0, 0, 0.6), radius: 20)
                d.image("media:visual:play", play.insetBy(dx: 12, dy: 12).offsetBy(dx: 1, dy: 0))
            }
            if let below { d.text(below, origin.x, frame.maxY + 6) }
            self.pendingHits.append(HistoryHit(rect: frame, target: "story:\(poster):\(id)"))
        }
    }

    /// ChatCompactStoryMentionItem: "X mentioned you in a story" under the story in a ring, on a service card; a plain
    /// service line once the story is gone.
    func storyMentionRow(_ message: HistoryMessage, _ content: TDObject) -> (CGFloat, Value) {
        let key = "\(message.chatId):\(message.id)"
        let poster = content.int("story_poster_chat_id") ?? 0, id = content.int("story_id") ?? 0
        let found = story(content)
        if case .some(.none) = found {
            let name = ServiceText.context.name(account.store.chats[message.chatId]?.userId ?? message.chatId, short: true)
            return pill(message.isIncoming ? strings("Chat.Service.StoryExpiredMentionTextIncoming", fallback: "The story you were mentioned in\nis no longer available")
                : strings("Chat.Service.StoryExpiredMentionTextOutgoing", fallback: "The story where you mentioned %@\n is no longer available").replacingOccurrences(of: "%@", with: name),
                id: "sm\(key)", top: 6, rowHeight: 30, key: 0, kind: "service")
        }
        let item = found ?? nil
        let info = texts.shape("sm\(key)", [TextPiece(message.text, bodyFont, serviceText)], maxWidth: 140, centered: true)
        let ring: CGFloat = 80, media: CGFloat = 74
        let card = CGRect(x: ((width - 180) / 2).rounded(.down), y: 4, width: 180, height: 10 + ring + 10 + info.size.height + 10)
        let circle = CGRect(x: card.midX - ring / 2, y: card.minY + 10, width: ring, height: ring)
        let unseen = message.isIncoming && (account.storyRing(poster)?.unseen ?? 0) > 0
        var layers: [Value] = []
        func fill(_ k: String, _ r: CGRect, _ c: RGBA, _ radius: CGFloat) {
            layers.append(.record(["t": .string("fill"), "k": .string(k), "x": .num(r.minX), "y": .num(r.minY), "w": .num(r.width), "h": .num(r.height), "c": .string(c.hex), "r": .num(radius)]))
        }
        fill("card", card, serviceFill, 24)
        layers.append(.record(["t": .string("img"), "k": .string("ring"), "s": .string("media:cards:story:\(unseen ? "u" : "s"):\(palette["grayText"].hex)"),
                               "x": .num(circle.minX), "y": .num(circle.minY), "w": .num(ring), "h": .num(ring)]))
        let picture = item.flatMap { storyPicture($0, account.stories.story(poster, Int(id)), key: key) }
        let face = circle.insetBy(dx: (ring - media) / 2, dy: (ring - media) / 2)
        layers.append(.record(["t": .string("img"), "k": .string("story"), "s": .string(picture.map { "media:cards:round:" + $0 } ?? avatarName(poster, size: Int(media))),
                               "x": .num(face.minX), "y": .num(face.minY), "w": .num(face.width), "h": .num(face.height)]))
        layers.append(.record(["t": .string("text"), "k": .string("info"), "s": info.spans, "x": .num(card.minX + ((180 - info.size.width) / 2).rounded(.down)), "y": .num(circle.maxY + 10)]))
        pendingHits.append(HistoryHit(rect: card, target: "story:\(poster):\(id)"))
        return (card.maxY + 4, .record(["svc": .bool(true), "kind": .string("gift"), "layers": .list(layers)]))
    }

    /// The ring round a mentioned story: 1.5 thick, green to blue while unseen, else grey.
    static func drawStoryRing(unseen: Bool, _ gray: RGBA, scale s: Double) -> LoomCGImage? {
        let side = Int(80 * s)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let c = Double(side) / 2, outer = c, inner = c - 1.5 * s
        for y in 0..<side {
            for x in 0..<side {
                let d = hypot(Double(x) + 0.5 - c, Double(y) + 0.5 - c)
                let a = max(0, min(1, outer - d)) * max(0, min(1, d - inner)) * (unseen ? 1 : 0.5)
                if a <= 0 { continue }
                let t = Double(y) / Double(side)
                let color = unseen ? RGBA(0.204 + (0.239 - 0.204) * t, 0.78 + (0.631 - 0.78) * t, 0.435 + (0.992 - 0.435) * t) : gray
                let i = (y * side + x) * 4
                pixels[i] = UInt8(color.b * a * 255); pixels[i + 1] = UInt8(color.g * a * 255); pixels[i + 2] = UInt8(color.r * a * 255); pixels[i + 3] = UInt8(a * 255)
            }
        }
        return LoomCGImage.bgra(pixels, width: side, height: side)
    }
}
