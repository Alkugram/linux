import Foundation
import AlkuCore
import AlkuTheme
import LoomCore
import LoomUI
import LoomUICore
import LoomLinux
import TDClient

/// Images the cards draw ("media:cards:…"), made once per name.
var cardImages: [String: LoomCGImage] = [:]

/// What a card puts inside its bubble, in history coordinates: rectangles (optionally with a picture clipped in
/// them), text blocks and images. Becomes the `boxes`, `parts` and `marks` of the Mac's TextBubble.
struct CardDrawing {
    var boxes: [Value] = []
    var parts: [Value] = []
    var marks: [Value] = []

    mutating func box(_ r: CGRect, _ color: RGBA, radius: CGFloat = 0, image: String? = nil) {
        var record: [String: Value] = ["x": .num(r.minX), "y": .num(r.minY), "w": .num(r.width), "h": .num(r.height), "r": .num(radius), "c": .string(color.hex)]
        if let image {
            record["bi"] = .string(image)
            record["bx"] = .num(0); record["by"] = .num(0); record["bw"] = .num(r.width); record["bh"] = .num(r.height)
        }
        boxes.append(.record(record))
    }

    mutating func text(_ s: HostTexts.Shaped, _ x: CGFloat, _ y: CGFloat) {
        parts.append(.record(["s": s.spans, "x": .num(x), "y": .num(y), "f": .null]))
    }

    mutating func image(_ name: String, _ r: CGRect) {
        marks.append(.record(["n": .string(name), "x": .num(r.minX), "y": .num(r.minY), "w": .num(r.width), "h": .num(r.height)]))
    }
}

/// Polls, locations and venues, contacts, gifts and dice.
extension ChatHistoryLibrary {
    func cardMediaRow(_ message: HistoryMessage, _ context: MediaRowContext) -> (CGFloat, Value)? {
        switch message.contentType {
        case "messagePoll", "messageChecklist", "messageLocation", "messageVenue", "messageContact", "messageDice",
             "messageGift", "messageGiftedPremium", "messageGiftedStars", "messagePremiumGiftCode", "messageLiveLocation", "messageStakeDice":
            break
        case "messageCall", "messageGroupCall", "messageInvoice", "messageGiveaway", "messageGiveawayWinners", "messageGame", "messageStory":
            return message.content.flatMap { contentCard(message, context, $0) }
        default:
            return nil
        }
        guard let content = message.content else { return nil }
        switch message.contentType {
        case "messagePoll":
            guard let poll = message.poll else { return nil }
            return pollRow(message, context, poll)
        case "messageChecklist":
            guard let list = message.checklist else { return nil }
            return checklistRow(message, context, list)
        case "messageLocation":
            guard let location = content.object("location") else { return nil }
            return locationRow(message, context, location)
        case "messageLiveLocation":
            guard let location = content.object("location")?.object("location") else { return nil }
            var moved = message
            moved.editDate = 0 // each move is an edit: not worth the word
            return LiveLocations.left(content, date: message.date, now: Int(Date().timeIntervalSince1970)) != 0 ? liveLocationRow(message, context, location) : locationRow(moved, context, location)
        case "messageVenue":
            guard let venue = content.object("venue") else { return nil }
            return venueRow(message, context, venue)
        case "messageContact":
            guard let contact = content.object("contact") else { return nil }
            return contactRow(message, context, contact)
        case "messageDice", "messageStakeDice":
            return diceRow(message, content, context)
        default:
            return giftRow(message, content)
        }
    }

    // MARK: - The bubble around a card

    /// ChatCompactRowGeometry for a bubble whose content is `contentWidth` × `contentHeight`: the sender's name on
    /// top in groups, the time at the bottom right (beside the last line when `lastLine` leaves room for it, else on
    /// a line of its own), reactions under the content, the avatar beside the last bubble of a series.
    func cardBubble(_ message: HistoryMessage, _ context: MediaRowContext, contentWidth: CGFloat, contentHeight: CGFloat,
                    lastLine: CGFloat?, minWidth: CGFloat = 0,
                    draw: (_ origin: CGPoint, _ bubble: CGRect, _ drawing: inout CardDrawing) -> Void) -> (CGFloat, Value) {
        let incoming = message.isIncoming, listed = message.listed == true
        let leftInset: CGFloat = listed ? listX : 13 + (context.group && incoming ? avatarRoom : 0)
        let innerInset: CGFloat = 28, topOffset: CGFloat = listed ? 6 : 10
        let stamp = bubbleStamp(message), right = stamp.right
        let block = cardBlockWidth(message, context) - (listed ? right.width : 0)
        let header = rowHeader(message, showsName: context.showsName, media: false, mergedAbove: context.neighbors.mergedAbove, maxWidth: max(40, block))
        let headerHeight = header.map { $0.height + (listed && $0.name != nil ? 2 : 0) } ?? 0
        let chips = reactionChips(message, incoming: incoming, maxWidth: max(40, block))

        // Whether the time has a line of its own (ChatCompactCardGeometry.init).
        let dated = right.width + 10, content = max(contentWidth, listed ? 0 : right.width)
        var below = lastLine.map { $0 + dated > content } ?? true, inner = content
        if let chips {
            below = chips.oneLine ? leftInset + chips.lastLine + dated > block
                : max(content, header?.forwardWidth ?? 0, (header?.nameWidth ?? 0) - 8) < chips.lastLine + dated
            if !below, chips.oneLine { inner = max(inner, chips.lastLine + dated) }
            inner = max(inner, chips.width)
        }
        // A reply stands over the card as over a text (ChatCompactRowGeometry).
        let reply = replyBlock(message, incoming: incoming, maxWidth: max(200, block))
        let bubbleWidth = max(inner, header?.width ?? 0, minWidth, reply?.width ?? 0) + innerInset
        let contentTop = topOffset + headerHeight + (reply != nil ? Reply.contentInset : 0)
        let reactionsTop = contentHeight + (chips != nil ? 7 : 0)
        let height = contentTop + reactionsTop + (chips?.height ?? 0) + topOffset + (below && !listed ? 16 : 0)

        let bubble = CGRect(x: incoming || listed ? leftInset : width - bubbleWidth - 13, y: 2, width: bubbleWidth, height: height - 4)
        let contentX = listed ? leftInset : bubble.minX + 11 + (incoming ? 6 : 0)
        let stampX = listed ? width - right.width - 12 : bubble.maxX - right.width - 11 - (incoming ? 0 : 6)
        let stampY = listed ? topOffset : bubble.maxY - 16 - 6

        var drawing = CardDrawing()
        let placed = placeStamp(stamp, CGPoint(x: stampX, y: stampY), state: false)
        drawing.parts += placed.parts.dropFirst() // (the time has a field of its own)
        drawing.marks += placed.marks
        if let header { drawing.parts += placeHeader(header, message, x: contentX, top: topOffset, right: listed ? nil : bubble.maxX - 11) }
        let replyRecord = reply.map {
            placeReply($0, message, CGRect(x: contentX, y: Reply.top(headerHeight: headerHeight) - (listed ? 4 : 0), width: listed ? $0.width : bubbleWidth - innerInset, height: Reply.height))
        }
        draw(CGPoint(x: contentX, y: contentTop), bubble, &drawing)

        var record: [String: Value] = [
            "x": .num(bubble.minX), "y": .num(bubble.minY), "w": .num(bubble.width), "h": .num(bubble.height),
            "reactions": .list(chips.map { $0.records(x: contentX, y: contentTop + reactionsTop) } ?? []),
            "list": .bool(listed), "direct": .bool(true), "hosted": .bool(false),
            "fill": .string(incoming ? "bubble:incoming" : "bubble:outgoing"), "fm": .string("stretch"),
            "mask": .string(BubbleMask.name(incoming: incoming, neighbors: context.neighbors)),
            "slice": .string(BubbleMask.slice(incoming: incoming)), "assetScale": .num(Double(scale)),
            "boxes": .list(drawing.boxes), "marks": .list(drawing.marks), "parts": .list(drawing.parts),
            "hb": .bool(!listed), "text": .list([]), "tx": .num(contentX), "ty": .num(contentTop), "tf": .null,
            "time": stamp.time.spans, "dx": .num(stampX + right.date.minX), "dy": .num(stampY + right.date.minY),
            "dim": .bool(message.isDimmed),
        ]
        if let replyRecord { record["reply"] = replyRecord }
        if let state = right.state {
            record["state"] = .string(message.delivery == .pending ? "icon.bubbleSending" : "icon.bubbleSent")
            record["sx"] = .num(stampX + state.minX); record["sy"] = .num(stampY + state.minY)
            record["sw"] = .num(state.width); record["sh"] = .num(state.height)
        }
        if let readFrame = right.read {
            record["read"] = .string("icon.bubbleRead")
            record["rx"] = .num(stampX + readFrame.minX); record["ry"] = .num(stampY + readFrame.minY)
            record["rw"] = .num(readFrame.width); record["rh"] = .num(readFrame.height)
        }
        if context.showsAvatar { record["chrome"] = avatarChrome(message, y: listed ? 6 : ceil(height) - 36) }
        return (height, .record(record))
    }

    func avatarChrome(_ message: HistoryMessage, y: CGFloat) -> Value {
        let image = senderAvatar(message)
        return .record([
            "sx": .num(0),
            "av": .list([.record(["n": .string(image), "p": .num(Double(message.senderId)), "x": .num(avatarX), "y": .num(y),
                                  "w": .num(36), "h": .num(36), "bw": .num(0), "bc": .null])]),
        ])
    }

    /// The text column of a bubble (ChatCompactRowGeometry.blockWidth).
    func cardBlockWidth(_ message: HistoryMessage, _ context: MediaRowContext) -> CGFloat {
        if message.listed == true { return max(120, min(800, width) - listX - 44) }
        let avatarInset: CGFloat = context.group && message.isIncoming ? avatarRoom : 0
        return max(120, min(width - avatarInset - (message.isIncoming ? 0 : topicRoom) - 13 - 28 - 36 - 20 - (shareMessage != nil ? Self.shareRoom : 0), 450))
    }

    // MARK: - Locations

    /// ChatCompactLocationItem for a point: the map (320 × 120, fitted to the column) in the bubble's edge as a picture is, the
    /// time in a pill over it. No map tiles are fetched: a neutral drawn map with the pin stands in.
    func locationRow(_ message: HistoryMessage, _ context: MediaRowContext, _ location: TDObject, foot: PictureFoot? = nil) -> (CGFloat, Value) {
        let w = min(320, blockWidth(message, inGroup: context.group)), size = CGSize(width: w, height: (120 * w / 320).rounded())
        let map = Picture(size: size) { origin, corners in
            let frame = CGRect(origin: origin, size: size)
            if let latitude = location.double("latitude"), let longitude = location.double("longitude") {
                self.pendingHits.append(HistoryHit(rect: frame, target: "map:\(latitude):\(longitude)"))
            }
            let pin = CGRect(x: frame.minX + ((w - 26) / 2).rounded(), y: frame.minY + (size.height / 2).rounded() - 34, width: 26, height: 34)
            return PictureDrawing(
                cells: [self.plainCell("map\(message.id)", frame, corners(Self.everySide), image: "media:cards:map:\(Int(w)):\(Int(size.height)):\(self.palette.isDark ? "d" : "l")")],
                marks: [.record(["n": .string("media:cards:pin:\(self.palette["accent"].hex)"), "x": .num(pin.minX), "y": .num(pin.minY), "w": .num(pin.width), "h": .num(pin.height)])])
        }
        return pictureRow([message], map, neighbors: context.neighbors, showsAvatar: context.showsAvatar, inGroup: context.group, showsName: context.showsName, foot: foot)
    }

    /// A location still being shared: "Live Location" in bold and when it last moved under the map, with how much of its time
    /// is left (ChatCompactLocationItem.live).
    func liveLocationRow(_ message: HistoryMessage, _ context: MediaRowContext, _ location: TDObject) -> (CGFloat, Value) {
        let side = message.isIncoming ? "incoming" : "outgoing", key = "\(message.chatId):\(message.id)"
        let w = min(320, blockWidth(message, inGroup: context.group))
        let minutes = max(0, Int(Date().timeIntervalSince1970) - max(message.date, message.editDate)) / 60
        let updated = minutes == 0 ? strings("Chat.LiveLocation.UpdatedNow", fallback: "Updated just now") : strings.plural("Chat.LiveLocation.Updated", minutes)
        let text = texts.shape("ll\(key)", [TextPiece(strings("Chat.LiveLocation", fallback: "Live Location") + "\n", LoomShapedFont.systemFont(ofSize: 13, weight: .bold), palette["textBubble_\(side)"]),
                                            TextPiece(updated, bodyFont, palette["grayTextBubble_\(side)"])], maxWidth: w - 22)
        // How much of its time is left, in sixtieths (ChatLoomVisualBubble.liveTimer).
        let period = max(1, Int(message.content?.object("location")?.int("live_period") ?? 1))
        let left = message.content.flatMap { LiveLocations.left($0, date: message.date, now: Int(Date().timeIntervalSince1970)) }
        let share = left.map { min(60, max(1, ($0 * 60 + period - 1) / period)) } ?? 60
        var shown = message
        shown.editDate = 0 // each move is an edit: not worth the word
        return locationRow(shown, context, location, foot: PictureFoot(height: 56) { origin in
            PictureDrawing(parts: [.record(["k": .string("live"), "s": text.spans, "x": .num(origin.x), "y": .num(origin.y + 7), "f": .record([:])])],
                           marks: [.record(["n": .string("media:cards:left:\(share):\(self.palette["textBubble_\(side)"].hex)"),
                                            "x": .num(origin.x - 11 + w - 25 - 10), "y": .num(origin.y + 12), "w": .num(25), "h": .num(25)])])
        })
    }

    /// A venue: a 60-point map square with the pin, then the title and the address in grey beside it.
    func venueRow(_ message: HistoryMessage, _ context: MediaRowContext, _ venue: TDObject) -> (CGFloat, Value) {
        let incoming = message.isIncoming
        let key = "\(message.chatId):\(message.id)"
        let textColor = palette[incoming ? "textBubble_incoming" : "textBubble_outgoing"]
        let gray = palette[incoming ? "grayTextBubble_incoming" : "grayTextBubble_outgoing"]
        let available = cardBlockWidth(message, context) - 70
        let title = texts.shape("vt\(key)", [TextPiece(venue.string("title") ?? "", bodyFont, textColor)], maxWidth: available)
        let address = texts.shape("va\(key)", [TextPiece(venue.string("address") ?? "", bodyFont, gray)], maxWidth: available)
        let textHeight = title.size.height + address.size.height
        let contentWidth = 70 + max(title.size.width, address.size.width)
        let contentHeight = max(60, textHeight)
        return cardBubble(message, context, contentWidth: contentWidth, contentHeight: contentHeight, lastLine: 70 + address.lastLine) { origin, _, d in
            let thumb = CGRect(x: origin.x, y: origin.y, width: 60, height: 60)
            d.box(thumb, .clear, radius: 8, image: "media:cards:map:60:60:\(palette.isDark ? "d" : "l")")
            d.image("media:cards:pin:\(palette["accent"].hex)", CGRect(x: thumb.midX - 9, y: thumb.midY - 22, width: 18, height: 24))
            if let place = venue.object("location"), let latitude = place.double("latitude"), let longitude = place.double("longitude") {
                self.pendingHits.append(HistoryHit(rect: CGRect(x: origin.x, y: origin.y, width: contentWidth, height: contentHeight), target: "map:\(latitude):\(longitude)"))
            }
            let ty = origin.y + ((contentHeight - textHeight) / 2).rounded()
            d.text(title, origin.x + 70, ty)
            d.text(address, origin.x + 70, ty + title.size.height)
        }
    }

    // MARK: - Contacts

    /// ChatCompactContactCard + ChatLoomDrawnContact: a box in the name colour at 10%, a 3-point bar at its left, the
    /// 40-point avatar at (10, 8), the name in 13 medium and the phone at x 60, then "Send Message" (Telegram users)
    /// or "View Contact" (a vCard) centred in a 30-point row under a hairline.
    func contactRow(_ message: HistoryMessage, _ context: MediaRowContext, _ contact: TDObject) -> (CGFloat, Value) {
        let incoming = message.isIncoming
        let key = "\(message.chatId):\(message.id)"
        let textColor = palette[incoming ? "textBubble_incoming" : "textBubble_outgoing"]
        let userId = contact.int("user_id") ?? 0
        let user = userId != 0 ? account.store.users[userId] : nil
        let first = contact.string("first_name") ?? "", last = contact.string("last_name") ?? ""
        let digits = (contact.string("phone_number") ?? "").filter { $0.isNumber }
        let phone = Self.formatPhone(digits)
        var displayName = (first + (first.isEmpty ? "" : " ") + last).trimmingCharacters(in: .whitespaces)
        if displayName.isEmpty { displayName = phone.isEmpty ? strings("VoiceOver.Chat.Contact", fallback: "Contact") : phone }

        // contactActivity: the contact's own colours, as a link preview has its author's.
        let accent = Int(user?.raw.int("accent_color_id") ?? (userId % 7))
        let tones = activityTones(userId == 0 ? nil : userId, incoming: incoming), main = tones.main
        let available = cardBlockWidth(message, context) - 50
        let name = texts.shape("cnm\(key)", [TextPiece(Self.oneLine(displayName, nameFont, available), nameFont, userId != 0 ? main : textColor)], maxWidth: 10_000)
        let phoneLine = phone.isEmpty ? nil : texts.shape("cph\(key)", [TextPiece(Self.oneLine(phone, bodyFont, available), bodyFont, textColor)], maxWidth: 10_000)
        let actionText: String? = userId != 0 ? strings("Chat.Contact.SendMessage", fallback: "Send Message")
            : ((contact.string("vcard") ?? "").isEmpty ? nil : strings("Chat.ViewContact", fallback: "View Contact"))
        let action = actionText.map { texts.shape("cac\(key)", [TextPiece($0, nameFont, main)], maxWidth: 10_000) }
        let size = CGSize(width: max(max(name.size.width, phoneLine?.size.width ?? 0) + 70, (action?.size.width ?? 0) + 40),
                          height: 8 + 40 + (action != nil ? 40 : 8))
        let avatar = user.map { avatars.name(forUser: $0, id: userId, size: 40) }
            ?? "avatar:letters:40:\(accent):\(Avatars.initials(first.isEmpty && last.isEmpty ? "?" : first + " " + last))"
        return cardBubble(message, context, contentWidth: size.width, contentHeight: size.height + 7, lastLine: phoneLine.map { $0.size.width + 50 } ?? 0) { origin, _, d in
            let box = CGRect(origin: origin, size: size)
            d.boxes.append(tones.box(box))
            let face = CGRect(x: box.minX + 10, y: box.minY + 8, width: 40, height: 40)
            // The card opens the profile (or the contact card), its button the chat.
            let detailed = !(contact.string("vcard") ?? "").isEmpty
            let open = userId != 0 ? "peer:\(userId)" : detailed ? "vcard:\(key)" : "phone:\(phone)"
            self.pendingHits.append(HistoryHit(rect: CGRect(x: box.minX, y: box.minY, width: box.width, height: 56), target: open))
            if action != nil {
                self.pendingHits.append(HistoryHit(rect: CGRect(x: box.minX, y: box.minY + 56, width: box.width, height: 32), target: userId != 0 ? "user:\(userId)" : "vcard:\(key)"))
            }
            d.image(avatar, face)
            d.text(name, box.minX + 60, face.minY + 3)
            if let phoneLine { d.text(phoneLine, box.minX + 60, face.minY + 3 + name.size.height + 1) }
            if let action {
                let buttonY = face.maxY + 8
                if userId != 0 { d.box(CGRect(x: box.minX + 10, y: buttonY, width: size.width - 20, height: 1), main.withAlpha(0.1)) }
                d.text(action, box.minX + ((size.width - action.size.width) / 2).rounded(), buttonY + ((30 - action.size.height) / 2).rounded(.down))
            }
        }
    }

    public static func formatPhone(_ digits: String) -> String { PhoneNumbers.formatted(digits) }

    // MARK: - Gifts

    /// The attributes under a collectible's name (GiftData.UniqueAttributes.giftAttributes).
    private static let giftParts = [("model", "Gift.Unique.Model"), ("symbol", "Gift.Unique.Symbol"), ("backdrop", "Gift.Unique.Backdrop")]

    /// ChatCompactGiftCardItem: the service line ("X sent you a gift for 50 Stars") in a pill, under it a 220-point
    /// card with 24-point corners holding the gift's sticker, the title, the info line and a "View"
    /// button 34 tall. Drawn as service layers, without a bubble.
    func giftRow(_ message: HistoryMessage, _ content: TDObject) -> (CGFloat, Value)? {
        let key = "\(message.chatId):\(message.id)"
        let incoming = message.isIncoming
        let sender = account.store.users[message.senderId]?.name ?? account.store.chats[message.senderId]?.title
            ?? strings("Chat.Service.Premium.Unknown", fallback: "Unknown user")
        let chatTitle = account.store.chats[message.chatId]?.title ?? ""
        var sticker = content.object("sticker"), unique: TDObject?
        var pillText: String
        var titleText: String
        var info: String
        func stars(_ n: Int64) -> String { ServiceText.stars(n) }
        switch message.contentType {
        case "messageGift":
            let gift = content.object("gift")
            let price = gift?.int("star_count") ?? 0
            sticker = gift?.object("sticker")
            pillText = incoming
                ? strings("Chat.Service.StarGift.Sent", fallback: "%1$@ sent you a gift for %2$@").replacingOccurrences(of: "%1$@", with: sender).replacingOccurrences(of: "%2$@", with: stars(price))
                : strings("Chat.Service.StarGift.SentYou", fallback: "You sent a gift for %@").replacingOccurrences(of: "%@", with: stars(price))
            titleText = incoming
                ? strings("Chat.Service.StarGift.From", fallback: "Gift from %@").replacingOccurrences(of: "%@", with: sender)
                : strings("Chat.Service.StarGift.For", fallback: "Gift for %@").replacingOccurrences(of: "%@", with: chatTitle)
            let convert = content.int("sell_star_count") ?? gift?.int("default_sell_star_count") ?? 0
            if let text = content.object("text")?.string("text"), !text.isEmpty {
                info = text
            } else if content.bool("was_refunded") {
                info = strings("Chat.Service.StarGift.Refunded", fallback: "This gift cannot be converted to Stars because the payment related to it was refunded.")
            } else if content.bool("is_saved") {
                info = incoming ? strings("Stars.StarGift.Text.KeptOnPage.Incoming", fallback: "You added this gift to your profile.")
                    : strings("Stars.StarGift.Text.KeptOnPage.Outgoing", fallback: "%1$@ added this gift to their profile.").replacingOccurrences(of: "%1$@", with: chatTitle)
            } else if content.bool("was_converted") {
                info = incoming ? strings("Stars.StarGift.Text.Converted.Incoming", fallback: "You converted this gift to %1$@.").replacingOccurrences(of: "%1$@", with: stars(convert))
                    : strings("Stars.StarGift.Text.Converted.Outgoing", fallback: "%1$@ converted this gift to %2$@.").replacingOccurrences(of: "%1$@", with: chatTitle).replacingOccurrences(of: "%2$@", with: stars(convert))
            } else {
                info = incoming ? strings("Stars.StarGift.Text.Incoming", fallback: "You can keep this gift on your Profile or convert it to %1$@.").replacingOccurrences(of: "%1$@", with: stars(convert))
                    : strings("Stars.StarGift.Text.Outgoing", fallback: "%1$@ can add this gift to their profile or convert it to %2$@.").replacingOccurrences(of: "%1$@", with: chatTitle).replacingOccurrences(of: "%2$@", with: stars(convert))
            }
        case "messageUpgradedGift":
            guard let gift = content.object("gift") else { return nil }
            unique = gift
            sticker = gift.object("model")?.object("sticker")
            pillText = serviceWords(message).map(\.text).joined()
            titleText = incoming
                ? strings("Chat.Service.StarGift.From", fallback: "Gift from %@").replacingOccurrences(of: "%@", with: sender)
                : strings("Chat.Service.StarGift.For", fallback: "Gift for %@").replacingOccurrences(of: "%@", with: chatTitle)
            info = content.object("text")?.string("text") ?? ""
        case "messageGiftedPremium", "messagePremiumGiftCode":
            let months = Int(content.int("month_count") ?? 0)
            let price = Self.price(content.int("amount") ?? 0, currency: content.string("currency") ?? "USD")
            pillText = incoming
                ? strings("Chat.Service.PremiumGift.Sent", fallback: "%1$@ sent you a gift for %2$@").replacingOccurrences(of: "%1$@", with: sender).replacingOccurrences(of: "%2$@", with: price)
                : strings("Chat.Service.PremiumGift.SentYou", fallback: "You sent a gift for %@").replacingOccurrences(of: "%@", with: price)
            let lines = strings.plural("Chat.Service.PremiumGift.Info", months).replacingOccurrences(of: "**", with: "").split(separator: "\n", maxSplits: 1)
            titleText = lines.first.map(String.init) ?? "Telegram Premium"
            info = lines.count > 1 ? String(lines[1]) : ""
            if let text = content.object("text")?.string("text"), !text.isEmpty { info += "\n" + text }
        case "messageGiftedStars":
            let count = content.int("star_count") ?? 0
            let price = Self.price(content.int("amount") ?? 0, currency: content.string("currency") ?? "USD")
            pillText = incoming
                ? strings("Chat.Service.PremiumGift.Sent", fallback: "%1$@ sent you a gift for %2$@").replacingOccurrences(of: "%1$@", with: sender).replacingOccurrences(of: "%2$@", with: price)
                : strings("Chat.Service.PremiumGift.SentYou", fallback: "You sent a gift for %@").replacingOccurrences(of: "%@", with: price)
            titleText = stars(count)
            info = strings("Stars.Gift.ServiceInfo", fallback: "Use Stars to unlock content and services on Telegram.")
        default:
            return nil
        }

        // A collectible's words are white over its backdrop, the others and the pill's in the wallpaper's own colours.
        let ink = unique == nil ? serviceText : RGBA(1, 1, 1)
        var layers: [Value] = []
        func fill(_ k: String, _ r: CGRect, _ c: RGBA, _ radius: CGFloat) {
            layers.append(.record(["t": .string("fill"), "k": .string(k), "x": .num(r.minX), "y": .num(r.minY), "w": .num(r.width), "h": .num(r.height),
                                   "c": .string(c.hex), "r": .num(radius)]))
        }
        func text(_ k: String, _ s: HostTexts.Shaped, _ x: CGFloat, _ y: CGFloat) {
            layers.append(.record(["t": .string("text"), "k": .string(k), "s": s.spans, "x": .num(x), "y": .num(y)]))
        }
        let pill = texts.shape("gp\(key)", [TextPiece(pillText, serviceFont, serviceText)], maxWidth: max(60, min(width - 80, 400)), centered: true)
        let pillW = pill.size.width + 16, pillH = pill.size.height + 6
        let pillX = ((width - pillW) / 2).rounded(.down) + topicRoom / 2
        fill("pill", CGRect(x: pillX, y: 6, width: pillW, height: pillH), serviceFill, min(pillH / 2, 10))
        text("pillText", pill, pillX + 8, 9)

        let cardW: CGFloat = 220
        let cardX = ((width - cardW) / 2).rounded(.down) + topicRoom / 2
        let cardY = 6 + pillH + 4
        let side: CGFloat = ["messageGift", "messageUpgradedGift"].contains(message.contentType) ? 120 : 150
        let title = texts.shape("gt\(key)", [TextPiece(titleText, LoomShapedFont.systemFont(ofSize: 14, weight: .medium), unique == nil ? ink : ink.withAlpha(0.8))], maxWidth: cardW - 20, centered: true)
        let infoShaped = info.isEmpty ? nil : texts.shape("gi\(key)", [TextPiece(info, bodyFont, ink)], maxWidth: cardW - 24, centered: true)
        let button = texts.shape("gb\(key)", [TextPiece(strings("Chat.Service.Gift.View", fallback: "View"), serviceFont, ink)], maxWidth: 1000)
        // A collectible: its name and what it is made of, unless its giver wrote something.
        let name = unique.map { texts.shape("gn\(key)", [TextPiece("\($0.string("title") ?? "") #\($0.int("number") ?? 0)", LoomShapedFont.systemFont(ofSize: 15, weight: .medium), ink.withAlpha(0.8))], maxWidth: cardW - 20, centered: true) }
        let parts = unique.map { gift in
            info.isEmpty ? Self.giftParts.compactMap { part, label -> (HostTexts.Shaped, HostTexts.Shaped)? in
                guard let value = gift.object(part)?.string("name") else { return nil }
                return (texts.shape("ga\(part)\(key)", [TextPiece(strings(label, fallback: part), LoomShapedFont.systemFont(ofSize: 13), ink.withAlpha(0.8))], maxWidth: 100),
                        texts.shape("gv\(part)\(key)", [TextPiece(value, serviceFont, ink)], maxWidth: cardW - 110))
            } : []
        } ?? []
        let partsH = name.map { 5 + $0.size.height + 5 + parts.reduce(0) { $0 + $1.1.size.height + 6 } + 5 } ?? 0
        var cardH = 10 + side + 10 + partsH + title.size.height + 15 + 38
        if let infoShaped { cardH += 4 + infoShaped.size.height }
        fill("card", CGRect(x: cardX, y: cardY, width: cardW, height: cardH), serviceFill, 24)
        let stickerTop = cardY + 10
        func image(_ k: String, _ name: String, _ r: CGRect, _ kind: String = "img") {
            layers.append(.record(["t": .string(kind), "k": .string(k), "s": .string(kind == "img" ? "media:gifts:" + name : name), "x": .num(r.minX), "y": .num(r.minY), "w": .num(r.width), "h": .num(r.height)]))
        }
        if let gifts, let unique {
            let name = gifts.art.backdrop(unique, .message, width: cardW - 8, height: cardH - 8, centerY: 6 + side / 2 + 32, radius: 20)
            if !name.isEmpty { image("backdrop", name, CGRect(x: cardX + 4, y: cardY + 4, width: cardW - 8, height: cardH - 8)) }
        }
        if let gifts, let sticker, sticker.object("sticker") != nil {
            gifts.emoji.register("giftSticker:m\(key)", sticker, play: .chat)
            image("sticker", "giftSticker:m\(key)", CGRect(x: cardX + ((cardW - side) / 2).rounded(.down), y: stickerTop, width: side, height: side), "media")
        } else {
            // The sticker isn't known: the round place it takes, never the font's emoji.
            fill("sticker", CGRect(x: cardX + ((cardW - side) / 2).rounded(.down), y: stickerTop, width: side, height: side), palette["grayForeground"], side / 2)
        }
        let titleY = stickerTop + side + 10
        text("title", title, cardX + ((cardW - title.size.width) / 2).rounded(.down), titleY)
        if let name {
            var y = titleY + title.size.height + 10
            text("name", name, cardX + ((cardW - name.size.width) / 2).rounded(.down), y)
            y += name.size.height + 5
            let left = parts.map(\.0.size.width).max() ?? 0, right = parts.map(\.1.size.width).max() ?? 0
            let x = cardX + ((cardW - left - 6 - right) / 2).rounded(.down)
            for (i, part) in parts.enumerated() {
                text("part\(i)", part.0, x + left - part.0.size.width, y)
                text("value\(i)", part.1, x + left + 6, y)
                y += part.1.size.height + 6
            }
        }
        if let infoShaped {
            text("info", infoShaped, cardX + ((cardW - infoShaped.size.width) / 2).rounded(.down), titleY + title.size.height + 4 + partsH)
        }
        let bw = button.size.width.rounded(.up) + 38, bh: CGFloat = 34
        let bx = cardX + ((cardW - bw) / 2).rounded(.down), by = cardY + cardH - 10 - bh
        fill("button", CGRect(x: bx, y: by, width: bw, height: bh), palette.isDark && unique == nil ? RGBA(1, 1, 1, 0.12) : RGBA(0, 0, 0, 0.12), bh / 2)
        text("buttonText", button, bx + ((bw - button.size.width) / 2).rounded(.down), by + ((bh - button.size.height) / 2).rounded(.down))
        if let unique, case let .record(ribbon) = GiftArt.ribbon(strings("Chat.Service.Gift.Ribbon.Gift", fallback: "gift"), GiftArt.Look(unique).map { GiftArt.ribbonColors(edge: $0.edge) } ?? GiftArt.ribbonColors("blue", dark: palette.isDark)) {
            for part in ["art", "text"] { image("ribbon." + part, ribbon[part]?.asString ?? "", CGRect(x: cardX + cardW - 58, y: cardY, width: 58, height: 58)) }
        }
        if ["messageGift", "messageUpgradedGift"].contains(message.contentType) {
            pendingHits.append(HistoryHit(rect: CGRect(x: cardX, y: cardY, width: cardW, height: cardH), target: "gift:\(message.chatId):\(message.id)"))
        }
        return (cardY + cardH + 3 + 4, .record(["svc": .bool(true), "kind": .string("gift"), "layers": .list(layers)]))
    }

    static func price(_ amount: Int64, currency: String) -> String { ServiceText.money(amount, currency) }

    // MARK: - Link previews

    /// WPArticleLayout: the site name in 13 medium in the activity colour, the title in 13 medium, the description
    /// in 13, one block of at most 10 lines, inset (8, 3, 6, 5) in a box of the colour at 10% with a 3-point bar at
    /// its left; 7 under the message text. A picture shows as a 54-point thumbnail in the top right corner (the text
    /// cut out around it, the content 300 wide), or large under the text, aspect-fitted in 300 (a square 300 when
    /// narrower than 200), corners 4.
    struct LinkPreview {
        var text: HostTexts.Shaped
        var tones: BarTones
        var color: RGBA { tones.main }
        /// The symbols behind it (ReplyPattern): their images and frames in the box.
        var pattern: [(name: String, frame: CGRect)] = []
        /// Under a picture that comes first.
        var textTop: CGFloat = 3
        var duration: HostTexts.Shaped?
        var size: CGSize
        /// The picture's image name and frame in the box.
        var image: (name: String?, frame: CGRect, pixels: CGSize)?
        /// A large picture under the text: the time goes under it.
        var large = false
        /// The button under it ("INSTANT VIEW", "VIEW CHANNEL"…): its text and icon, 36 high.
        var action: (text: HostTexts.Shaped, icon: String?)?
        /// The site whose player can show it (ExternalVideo.swift): its button lies on a large picture.
        var video: ExternalVideo.Site?
        static let actionHeight: CGFloat = 36
        /// The button's place in the box.
        var actionFrame: CGRect? {
            action == nil ? nil : CGRect(x: 8, y: size.height - Self.actionHeight, width: size.width - 14, height: Self.actionHeight)
        }

        /// ChatLoomDrawnWebpage.addAction: a line, then the icon and the text in the middle.
        func drawAction(x: CGFloat, y: CGFloat, boxes: inout [Value], parts: inout [Value]) {
            guard let action, let frame = actionFrame?.offsetBy(dx: x, dy: y) else { return }
            boxes.append(.record(["x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(1), "r": .num(0), "c": .string(color.withAlpha(0.1).hex)]))
            var left = frame.minX + ((frame.width - action.text.size.width) / 2).rounded(), top = frame.minY + floor((frame.height - action.text.size.height) / 2)
            if let icon = action.icon {
                let side = Self.iconSize
                let at = frame.minX + ((frame.width - action.text.size.width - side.width - 6) / 2).rounded()
                boxes.append(.record(["x": .num(at), "y": .num(frame.minY + ((frame.height - side.height) / 2).rounded()), "w": .num(side.width), "h": .num(side.height),
                                      "r": .num(0), "c": .string("#00000000"), "bi": .string(icon), "bw": .num(side.width), "bh": .num(side.height), "bx": .num(0), "by": .num(0)]))
                left = at + side.width + 6
                top = frame.minY + ((frame.height - action.text.size.height) / 2).rounded() - 1
            }
            parts.append(.record(["s": action.text.spans, "x": .num(left), "y": .num(top), "f": .null]))
        }
        static let iconSize = CGSize(width: 6.5, height: 10)

        func draw(x: CGFloat, y: CGFloat, boxes: inout [Value], parts: inout [Value]) {
            boxes.append(tones.box(CGRect(x: x, y: y, width: size.width, height: size.height)))
            for symbol in pattern {
                let frame = symbol.frame.offsetBy(dx: x, dy: y)
                boxes.append(.record(["x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(frame.height), "r": .num(0), "c": .string("#00000000"),
                                      "bi": .string(symbol.name), "bw": .num(frame.width), "bh": .num(frame.height), "bx": .num(0), "by": .num(0)]))
            }
            if let image {
                let frame = image.frame.offsetBy(dx: x, dy: y)
                var box: [String: Value] = ["x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(frame.height), "r": .num(4),
                                            "c": .string(color.withAlpha(0.15).hex)]
                if let name = image.name {
                    // Aspect-filled into the frame, as chatWebpageSnippetPhoto crops it.
                    let p = image.pixels
                    let k = max(frame.width / max(1, p.width), frame.height / max(1, p.height))
                    let w = ceil(p.width * k), h = ceil(p.height * k)
                    box["bi"] = .string(name)
                    box["bw"] = .num(w); box["bh"] = .num(h)
                    box["bx"] = .num(floor((frame.width - w) / 2)); box["by"] = .num(floor((frame.height - h) / 2))
                }
                boxes.append(.record(box))
                if let video, large {
                    let side = CGSize(width: 51, height: 36)
                    boxes.append(.record(["x": .num(frame.minX + floor((frame.width - side.width) / 2)), "y": .num(frame.minY + floor((frame.height - side.height) / 2)), "w": .num(side.width), "h": .num(side.height), "r": .num(0),
                                          "c": .string("#00000000"), "bi": .string(video == .youTube ? "icon.youTubePlay" : "icon.vimeoPlay"), "bw": .num(side.width), "bh": .num(side.height), "bx": .num(0), "by": .num(0)]))
                }
            }
            if let duration, let frame = image?.frame.offsetBy(dx: x, dy: y) {
                let badge = CGRect(x: frame.maxX - duration.size.width - 20, y: frame.maxY - duration.size.height - 16, width: duration.size.width + 10, height: duration.size.height + 6)
                boxes.append(.record(["x": .num(badge.minX), "y": .num(badge.minY), "w": .num(badge.width), "h": .num(badge.height), "r": .num(4), "c": .string(RGBA(0, 0, 0, 0.8).hex)]))
                parts.append(.record(["s": duration.spans, "x": .num(badge.minX + 5), "y": .num(badge.minY + 3), "f": .null]))
            }
            if text.size.height > 0 {
                parts.append(.record(["s": text.spans, "x": .num(x + 8), "y": .num(y + textTop), "f": .null]))
            }
            drawAction(x: x, y: y, boxes: &boxes, parts: &parts)
        }
    }

    /// The preview's picture: its photo, or a video's or an animation's thumbnail or cover.
    static func previewPicture(_ type: TDObject?) -> (fileId: Int64, path: String?, size: CGSize)? {
        guard let type else { return nil }
        var sizes = type.object("photo")?.objects("sizes") ?? type.object("cover")?.objects("sizes") ?? []
        // A site's player (linkPreviewTypeEmbedded…Player) has a photo as its thumbnail.
        if sizes.isEmpty { sizes = type.object("thumbnail")?.objects("sizes") ?? [] }
        if sizes.isEmpty {
            for key in ["video", "animation", "document"] {
                if let thumbnail = type.object(key)?.object("thumbnail") {
                    sizes = [TDObject("photoSize", ["width": thumbnail.int("width") ?? 0, "height": thumbnail.int("height") ?? 0,
                                                    "photo": thumbnail.object("file")?.fields ?? [:]])]
                    break
                }
            }
        }
        guard let size = sizes.filter({ ($0.int("width") ?? 0) <= 800 }).max(by: { ($0.int("width") ?? 0) < ($1.int("width") ?? 0) }) ?? sizes.last,
              let file = size.object("photo"), let id = file.int("id") else { return nil }
        let local = file.object("local")
        let path = local?.bool("is_downloading_completed") == true ? local?.string("path") : nil
        return (id, path, CGSize(width: CGFloat(size.int("width") ?? 0), height: CGFloat(size.int("height") ?? 0)))
    }

    /// The words of a preview's button (WPLayout.action_text) by what the link leads to.
    static func previewAction(_ preview: TDObject) -> (key: String, fallback: String, instant: Bool)? {
        if let button = preview.string("ad_button") { return button.isEmpty ? nil : ("", button, false) }
        if (preview.int("instant_view_version") ?? 0) > 0 { return ("Chat.InstantView", "INSTANT VIEW", true) }
        let type = preview.object("type")
        switch type?.type {
        case "linkPreviewTypeChat"?:
            return type?.object("type")?.type == "inviteLinkChatTypeChannel" ? ("Chat.Message.ViewChannel", "VIEW CHANNEL", false) : ("Chat.Message.ViewGroup", "VIEW GROUP", false)
        case "linkPreviewTypeUser"?: return ("Chat.Message.SendMessage", "SEND MESSAGE", false)
        case "linkPreviewTypeStory"?, "linkPreviewTypeLiveStory"?: return ("Chat.Message.OpenStory", "VIEW STORY", false)
        case "linkPreviewTypeChannelBoost"?, "linkPreviewTypeSupergroupBoost"?: return ("ChatMessage.BoostChannel", "BOOST", false)
        case "linkPreviewTypeShareableChatFolder"?: return ("ChatMessage.ViewChatList", "VIEW CHAT LIST", false)
        case "linkPreviewTypeBackground"?: return ("Chat.ViewBackground", "VIEW WALLPAPER", false)
        case "linkPreviewTypeGroupCall"?: return ("Chat.JoinGroupCall", "JOIN CALL", false)
        case "linkPreviewTypeUpgradedGift"?: return ("Chat.ViewCollectible", "VIEW COLLECTIBLE", false)
        case "linkPreviewTypeGiftAuction"?: return ("Chat.JoinAuction", "JOIN", false)
        case "linkPreviewTypeBotInvite"?: return ("WP.Layout.ViewBotInvitation", "View Bot Invitation", false)
        case "linkPreviewTypeWebApp"?: return ("ChatMessage.OpenApp", "Launch", false)
        default: return nil
        }
    }

    /// The preview with its button under it: 39 more, at least 160 wide for an article's.
    func linkPreview(_ message: HistoryMessage, incoming: Bool, maxWidth: CGFloat) -> LinkPreview? {
        guard var shown = plainPreview(message, incoming: incoming, maxWidth: maxWidth), let preview = message.content?.object("link_preview"),
              let action = Self.previewAction(preview) else {
            var shown = plainPreview(message, incoming: incoming, maxWidth: maxWidth)
            shown?.video = message.content?.object("link_preview").flatMap(ExternalVideo.init)?.site
            if let known = shown { shown?.pattern = previewPattern(message, known) }
            return shown
        }
        shown.video = ExternalVideo(preview)?.site
        let label = texts.shape("lpa\(message.chatId):\(message.id)", [TextPiece(strings(action.key, fallback: action.fallback), LoomShapedFont.systemFont(ofSize: 14, weight: .medium), shown.color)], maxWidth: 1000)
        let icon = action.instant ? "icon.chatIV.\(incoming ? "incoming" : "outgoing")" : nil
        shown.action = (label, icon)
        let wanted = max(action.instant ? 160 : 0, label.size.width + (icon == nil ? 0 : LinkPreview.iconSize.width + 6))
        shown.size = CGSize(width: max(shown.size.width, min(maxWidth, wanted + 14)), height: shown.size.height + 39)
        // The symbols keep to the box's right.
        shown.pattern = previewPattern(message, shown)
        return shown
    }

    private func plainPreview(_ message: HistoryMessage, incoming: Bool, maxWidth: CGFloat) -> LinkPreview? {
        guard message.contentType == "messageText", let preview = message.content?.object("link_preview"), !Lockdown.waits(message, account.store) else { return nil }
        let site = preview.string("site_name") ?? ""
        let title = preview.string("title").flatMap { $0.isEmpty ? nil : $0 } ?? preview.string("author") ?? ""
        let description = preview.object("description")?.string("text") ?? ""
        let picture = Self.previewPicture(preview.object("type"))
        guard !site.isEmpty || !title.isEmpty || !description.isEmpty || picture != nil else { return nil }
        let tones = activityTones(message.isSponsored ? nil : message.senderId, incoming: incoming)
        let textColor = palette[incoming ? "textBubble_incoming" : "textBubble_outgoing"]
        var pieces: [TextPiece] = []
        func add(_ more: [TextPiece]) {
            if !pieces.isEmpty { pieces.append(TextPiece("\n", bodyFont, textColor)) }
            pieces += more
        }
        if !site.isEmpty { add([TextPiece(site, nameFont, tones.main)]) }
        if !title.isEmpty { add([TextPiece(title, nameFont, textColor)]) }
        if !description.isEmpty {
            let styled = MessageText(palette: palette, incoming: incoming, font: bodyFont, copyLabel: "")
            add(styled.pieces(description, entities: preview.object("description")?.objects("entities") ?? []))
        }
        let id = "lp\(message.chatId):\(message.id)", maxw = max(40, min(maxWidth - 14, 300)), lines = 10
        guard let picture, picture.size.width > 0, picture.size.height > 0 else {
            // As wide as one with a picture, however short its text.
            let text = texts.shape(id, pieces, maxWidth: maxw, maxLines: lines)
            return LinkPreview(text: text, tones: tones, size: CGSize(width: maxw + 14, height: text.size.height + 8))
        }
        let path = photoPath(fileId: picture.fileId, local: picture.path)
        let name = path.map { "photo:\(picture.fileId):" + $0 }
        let duration = (preview.object("type")?.int("duration")).flatMap { $0 > 0 ? Int($0) : nil }
            .map { texts.shape("lpd\(message.chatId):\(message.id)", [TextPiece(Self.duration($0), bodyFont, .white)], maxWidth: 200) }
        // isFullImageSize: TDLib's show_large_media stands for the Mac's forceLargeMedia; a preview without text is large too.
        let large = preview.bool("show_large_media") || pieces.isEmpty
        if large {
            var fitted = Self.aspectFitted(picture.size, CGSize(width: maxw, height: maxw))
            if fitted.width < 200 { fitted = CGSize(width: maxw, height: maxw) }
            fitted = CGSize(width: floor(fitted.width), height: floor(fitted.height))
            let text = pieces.isEmpty ? HostTexts.Shaped(spans: .list([]), size: .zero, lastLine: 0, lines: 0) : texts.shape(id, pieces, maxWidth: fitted.width, maxLines: lines)
            let leads = preview.bool("show_media_above_description"), gap: CGFloat = pieces.isEmpty ? 0 : 3
            let frame = CGRect(x: 8, y: leads ? 3 : 3 + text.size.height + gap, width: fitted.width, height: fitted.height)
            return LinkPreview(text: text, tones: tones, textTop: leads ? frame.maxY + gap : 3, duration: duration,
                               size: CGSize(width: fitted.width + 14, height: 3 + text.size.height + gap + fitted.height + 5), image: (name, frame, picture.size), large: true)
        }
        let thumb: CGFloat = 54
        let text = texts.shape(id, pieces, maxWidth: maxw, cutout: CGSize(width: thumb + 16, height: thumb + 10), maxLines: lines)
        let frame = CGRect(x: 8 + maxw - thumb, y: 3 + 3, width: thumb, height: thumb)
        return LinkPreview(text: text, tones: tones, size: CGSize(width: maxw + 14, height: max(text.size.height, thumb + 8) + 8),
                           image: (name, frame, picture.size))
    }

    /// webPreviewActivity: the author's own colours on the left of a coloured theme, else the theme's, with faint dashes where
    /// the author's have more than one.
    func activityTones(_ peer: Int64?, incoming: Bool) -> BarTones {
        let own = peer.flatMap(nameTones)
        if incoming, !palette.isMonochrome, let own { return own }
        let color = palette[incoming ? "webPreviewActivityBubble_incoming" : "webPreviewActivityBubble_outgoing"]
        return BarTones(main: color, secondary: own?.secondary == nil ? nil : color.withAlpha(0.2), tertiary: own?.tertiary == nil ? nil : color.withAlpha(0.2))
    }

    /// The emoji the author chose for the background of replies, eight times at the right, left of a small picture.
    private func previewPattern(_ message: HistoryMessage, _ preview: LinkPreview) -> [(name: String, frame: CGRect)] {
        guard !message.isSponsored, let emoji = replyMarks(author: message.senderId).pattern else { return [] }
        let right = preview.size.width - (preview.image != nil && !preview.large ? 59 : 0)
        return Self.patternSpots.compactMap { spot in
            let side = spot.size / 3
            guard let name = emojiMark(emoji, preview.color.withAlpha(0.3 * (1 - spot.x / 400) * preview.color.a)) else { return nil }
            let frame = CGRect(x: right - spot.x / 3 - side / 2, y: spot.y / 3 - side / 2, width: side, height: side)
            return frame.minX >= 0 && frame.maxY <= preview.size.height ? (name, frame) : nil
        }
    }

    static func aspectFitted(_ size: CGSize, _ box: CGSize) -> CGSize {
        let k = min(box.width / size.width, box.height / size.height)
        return CGSize(width: size.width * k, height: size.height * k)
    }

    // MARK: - Images

    func cardImage(_ name: String) -> LoomCGImage? {
        if let image = cardImages[name] { return image }
        if name == "media:cards:veil" { return LoomCGImage.bgra([0, 0, 0, 0x80], width: 1, height: 1) }
        if name.hasPrefix("media:cards:dust:") {
            let source = String(name.dropFirst("media:cards:dust:".count))
            let picture = source == "none" ? nil : image(source)
            guard source == "none" || picture != nil, let made = Self.dustedImage(picture) else { return nil }
            cardImages[name] = made
            return made
        }
        if name.hasPrefix("media:cards:blur:") {
            guard let source = image(String(name.dropFirst("media:cards:blur:".count))), let made = Self.blurredImage(source) else { return nil }
            cardImages[name] = made
            return made
        }
        if name.hasPrefix("media:cards:round:") {
            // Another picture, cut to a circle.
            guard let source = image(String(name.dropFirst("media:cards:round:".count))), let made = Self.roundImage(source) else { return nil }
            cardImages[name] = made
            return made
        }
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count >= 3 else { return nil }
        let s = Double(scale)
        var made: LoomCGImage?
        switch parts[2] {
        case "map" where parts.count == 6:
            guard let w = Int(parts[3]), let h = Int(parts[4]) else { return nil }
            made = Self.drawMap(width: w, height: h, dark: parts[5] == "d", scale: s)
        case "story" where parts.count == 5:
            made = Self.drawStoryRing(unseen: parts[3] == "u", RGBA(parts[4]) ?? RGBA(0.5, 0.5, 0.5), scale: s)
        case "pin" where parts.count == 4:
            made = Self.drawPin(RGBA(parts[3]) ?? RGBA(0.2, 0.5, 0.9), scale: s)
        case "solid" where parts.count == 4:
            let c = RGBA(parts[3]) ?? RGBA(0.5, 0.5, 0.5)
            made = LoomCGImage.bgra([c.b, c.g, c.r, 1].map { UInt8(($0 * 255).rounded()) }, width: 1, height: 1)
        case "fcarrow" where parts.count == 5: made = Self.drawFactArrow(RGBA(parts[3]) ?? RGBA(0.5, 0.5, 0.5), up: parts[4] == "u", scale: s)
        case "fcmask" where parts.count == 6: made = Self.drawFactMask(width: Int(parts[3]) ?? 0, height: Int(parts[4]) ?? 0, line: Int(parts[5]) ?? 0)
        case "left" where parts.count == 5: made = Self.drawTimeLeft(Double(parts[3]).map { $0 / 60 } ?? 1, RGBA(parts[4]) ?? RGBA(0.5, 0.5, 0.5), scale: s)
        case "ring" where parts.count == 4, "square" where parts.count == 4:
            made = Self.drawRing(RGBA(parts[3]) ?? RGBA(0.5, 0.5, 0.5), square: parts[2] == "square", scale: s)
        case "chosen" where parts.count == 5:
            made = Self.drawChosen(RGBA(parts[3]) ?? RGBA(0.2, 0.5, 0.9), square: parts[4] == "square", scale: s)
        case "close" where parts.count == 4:
            made = Self.drawClose(RGBA(parts[3]) ?? RGBA(0.5, 0.5, 0.5), scale: s)
        case "check" where parts.count == 4:
            made = Self.drawCheck(RGBA(parts[3]) ?? RGBA(0.2, 0.5, 0.9), scale: s)
        default:
            return nil
        }
        if let made { cardImages[name] = made }
        return made
    }

    /// A plain street map: a neutral ground, two blocks of park, wide and narrow streets.
    static func drawMap(width w: Int, height h: Int, dark: Bool, scale s: Double) -> LoomCGImage? {
        let pw = Int(Double(w) * s), ph = Int(Double(h) * s)
        guard let canvas = Canvas(width: pw, height: ph) else { return nil }
        let ground = dark ? RGBA(0.16, 0.18, 0.21) : RGBA(0.925, 0.918, 0.894)
        let park = dark ? RGBA(0.17, 0.24, 0.2) : RGBA(0.80, 0.90, 0.78)
        let water = dark ? RGBA(0.13, 0.19, 0.27) : RGBA(0.70, 0.83, 0.93)
        let road = dark ? RGBA(0.27, 0.29, 0.33) : RGBA(1, 1, 1)
        canvas.clear(ground.canvas)
        let W = Double(pw), H = Double(ph)
        func rect(_ x: Double, _ y: Double, _ rw: Double, _ rh: Double, _ c: RGBA) {
            let p = PathBuilder(); p.rect(x * W, y * H, rw * W, rh * H); canvas.fillPath(p, false, c.canvas)
        }
        rect(0.05, 0.08, 0.16, 0.30, park)
        rect(0.66, 0.55, 0.22, 0.45, park)
        let river = PathBuilder()
        river.moveTo(0, H * 0.78); river.cubicTo(W * 0.3, H * 0.62, W * 0.45, H * 1.05, W * 0.62, H * 0.9)
        river.lineTo(W * 0.62, H); river.lineTo(0, H); river.close()
        canvas.fillPath(river, false, water.canvas)
        func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ width: Double) {
            let p = PathBuilder(); p.moveTo(x0 * W, y0 * H); p.lineTo(x1 * W, y1 * H)
            canvas.strokePath(p, road.canvas, Canvas.StrokeStyle(width: width * s, cap: .butt, join: .miter, miter: 4, dashes: [], phase: 0), Matrix(1, 0, 0, 1, 0, 0))
        }
        line(0, 0.45, 1, 0.38, 5)
        line(0.28, 0, 0.36, 1, 5)
        line(0.74, 0, 0.6, 1, 3)
        line(0, 0.18, 1, 0.12, 2)
        line(0.52, 0, 0.5, 1, 2)
        line(0.88, 0, 0.92, 1, 2)
        line(0, 0.72, 1, 0.66, 2)
        line(0.1, 0, 0.14, 1, 1.5)
        return LoomCGImage.bgra(canvas.pixels(), width: pw, height: ph)
    }

    /// The location pin: a drop in the colour with a white centre and a soft shadow under its tip (26 × 34).
    static func drawPin(_ color: RGBA, scale s: Double) -> LoomCGImage? {
        let pw = Int(26 * s), ph = Int(34 * s)
        guard let canvas = Canvas(width: pw, height: ph) else { return nil }
        let shadow = PathBuilder()
        let sx = 13 * s, sy = 32 * s, rx = 5 * s, ry = 1.8 * s
        shadow.moveTo(sx + rx, sy); shadow.cubicTo(sx + rx, sy + ry, sx - rx, sy + ry, sx - rx, sy); shadow.cubicTo(sx - rx, sy - ry, sx + rx, sy - ry, sx + rx, sy); shadow.close()
        canvas.fillPath(shadow, false, RGBA(0, 0, 0, 0.25).canvas)
        let r = 11 * s, cx = 13 * s, cy = 12 * s
        let drop = PathBuilder()
        drop.moveTo(cx, 32 * s)
        drop.cubicTo(cx - 3 * s, 26 * s, cx - r, cy + 7 * s, cx - r, cy)
        drop.cubicTo(cx - r, cy - r * 0.56, cx - r * 0.56, cy - r, cx, cy - r)
        drop.cubicTo(cx + r * 0.56, cy - r, cx + r, cy - r * 0.56, cx + r, cy)
        drop.cubicTo(cx + r, cy + 7 * s, cx + 3 * s, 26 * s, cx, 32 * s)
        drop.close()
        canvas.setShadow(0, 1 * s, 2 * s, RGBA(0, 0, 0, 0.3).canvas)
        canvas.fillPath(drop, false, color.canvas)
        canvas.setShadow(0, 0, 0, nil)
        let d = 9 * s
        let circle = PathBuilder()
        let ox = cx - d / 2, oy = cy - d / 2, k = 0.5522847498 * d / 2
        circle.moveTo(ox + d, oy + d / 2)
        circle.cubicTo(ox + d, oy + d / 2 + k, ox + d / 2 + k, oy + d, ox + d / 2, oy + d)
        circle.cubicTo(ox + d / 2 - k, oy + d, ox, oy + d / 2 + k, ox, oy + d / 2)
        circle.cubicTo(ox, oy + d / 2 - k, ox + d / 2 - k, oy, ox + d / 2, oy)
        circle.cubicTo(ox + d / 2 + k, oy, ox + d, oy + d / 2 - k, ox + d, oy + d / 2)
        circle.close()
        canvas.fillPath(circle, false, RGBA(1, 1, 1).canvas)
        return LoomCGImage.bgra(canvas.pixels(), width: pw, height: ph)
    }

    /// The unselected poll option: a ring (a rounded square for multiple answers), 22 points, 1.33 wide.
    static func drawRing(_ color: RGBA, square: Bool, scale s: Double) -> LoomCGImage? {
        let side = Int(22 * s)
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        let stroke = 1.33 * s
        let p = PathBuilder()
        let inset = 1.5 * s, d = Double(side) - inset * 2
        if square {
            let r = 6 * s
            p.moveTo(inset + r, inset); p.lineTo(inset + d - r, inset); p.quadTo(inset + d, inset, inset + d, inset + r)
            p.lineTo(inset + d, inset + d - r); p.quadTo(inset + d, inset + d, inset + d - r, inset + d)
            p.lineTo(inset + r, inset + d); p.quadTo(inset, inset + d, inset, inset + d - r)
            p.lineTo(inset, inset + r); p.quadTo(inset, inset, inset + r, inset); p.close()
        } else {
            let k = 0.5522847498 * d / 2, c = inset + d / 2
            p.moveTo(inset + d, c); p.cubicTo(inset + d, c + k, c + k, inset + d, c, inset + d)
            p.cubicTo(c - k, inset + d, inset, c + k, inset, c); p.cubicTo(inset, c - k, c - k, inset, c, inset)
            p.cubicTo(c + k, inset, inset + d, c - k, inset + d, c); p.close()
        }
        canvas.strokePath(p, color.canvas, Canvas.StrokeStyle(width: stroke, cap: .round, join: .round, miter: 4, dashes: [], phase: 0), Matrix(1, 0, 0, 1, 0, 0))
        return LoomCGImage.bgra(canvas.pixels(), width: side, height: side)
    }

    /// A ring of 25 points with what is left as a pie of 15 in it, from twelve o'clock.
    static func drawTimeLeft(_ share: Double, _ color: RGBA, scale s: Double) -> LoomCGImage? {
        let side = Int(25 * s), c = 12.5 * s
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        func arc(_ radius: Double, _ share: Double, pie: Bool) -> PathBuilder {
            let p = PathBuilder(), steps = max(2, Int(72 * share))
            if pie { p.moveTo(c, c) }
            for i in 0...steps {
                // What is gone goes from the start, clockwise.
                let a = 2 * Double.pi * (1 - share + share * Double(i) / Double(steps)), x = c + sin(a) * radius, y = c - cos(a) * radius
                if i == 0, !pie { p.moveTo(x, y) } else { p.lineTo(x, y) }
            }
            p.close()
            return p
        }
        canvas.strokePath(arc(11.5 * s, 1, pie: false), color.canvas, Canvas.StrokeStyle(width: 2 * s, cap: .round, join: .round, miter: 4, dashes: [], phase: 0), Matrix(1, 0, 0, 1, 0, 0))
        canvas.fillPath(arc(7.5 * s, share, pie: share < 1), false, color.canvas)
        return LoomCGImage.bgra(canvas.pixels(), width: side, height: side)
    }

    /// The chosen option's mark: a 12-point disc in the vote colour with a tick readable on it (white on colours).
    static func drawCheck(_ color: RGBA, scale s: Double) -> LoomCGImage? {
        let side = Int(12 * s)
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        let disc = PathBuilder()
        Avatars.ellipse(disc, Double(side))
        canvas.fillPath(disc, false, color.canvas)
        let tick = PathBuilder()
        tick.moveTo(3.3 * s, 6.2 * s); tick.lineTo(5.2 * s, 8 * s); tick.lineTo(8.8 * s, 4.2 * s)
        canvas.strokePath(tick, Palette.onFillColor(color).canvas, Canvas.StrokeStyle(width: 1.4 * s, cap: .round, join: .round, miter: 4, dashes: [], phase: 0), Matrix(1, 0, 0, 1, 0, 0))
        return LoomCGImage.bgra(canvas.pixels(), width: side, height: side)
    }
}
