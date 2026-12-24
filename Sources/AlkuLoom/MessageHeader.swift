import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore

/// Who a message is shown from, and the lines over its content: the sender's name (ChatCompactChrome.Header) and
/// "Forwarded from" (ChatCompactForward).
extension ChatHistoryLibrary {
    /// The history shows the account's own chat.
    func isSaved(_ chatId: Int64) -> Bool { chatId != 0 && chatId == account.store.myId }

    func senderTitle(_ message: HistoryMessage) -> String {
        message.senderName ?? account.store.users[message.senderId]?.name ?? account.store.chats[message.senderId]?.title ?? ""
    }

    /// The image name of a message's sender.
    func senderAvatar(_ message: HistoryMessage, size: Int = 36) -> String {
        if let name = message.senderName { return avatars.name(letters: name, size: size) }
        return avatarName(message.senderId, size: size)
    }

    func avatarName(_ peer: Int64, size: Int) -> String {
        account.store.users[peer] != nil || account.store.chats[peer] == nil
            ? avatars.name(forUser: account.store.users[peer], id: peer, size: size)
            : avatars.name(for: account.store.chats[peer]!, size: size)
    }

    /// ChatCompactChrome.authorHeader: the author's own name colour; a monochrome theme writes names in the text's colour.
    func senderColor(_ message: HistoryMessage) -> RGBA {
        if palette.isMonochrome { return palette[message.isIncoming ? "textBubble_incoming" : "textBubble_outgoing"] }
        // (A hidden author has no colour of their own.)
        if message.senderName == nil, let tones = nameTones(message.senderId) { return tones.main }
        return palette[message.isIncoming ? "linkBubble_incoming" : "linkBubble_outgoing"]
    }

    /// ChatCompactForward.source: who the message was first written by, in the Mac's words.
    struct ForwardSource {
        var title: String
        /// The peer whose 14-point photo stands before the title; none for a hidden author.
        var peer: Int64?
    }

    func forwardSource(_ message: HistoryMessage) -> ForwardSource? {
        guard let forward = message.forward else { return nil }
        if let name = forward.hiddenName { return ForwardSource(title: name, peer: nil) }
        if let user = forward.userId {
            guard let title = account.store.users[user]?.name, !title.isEmpty else { return nil }
            return ForwardSource(title: title, peer: user)
        }
        guard let id = forward.chatId, let title = account.store.chats[id]?.title, !title.isEmpty else { return nil }
        return ForwardSource(title: forward.signature.map { "\(title) (\($0))" } ?? title, peer: id)
    }

    /// "@gif" for a message sent by way of an inline bot.
    func viaBot(_ message: HistoryMessage) -> String? {
        guard let id = message.viaBotId, let name = (account.store.users[id]?.raw.object("usernames")?["active_usernames"] as? [Any])?.first as? String else { return nil }
        return "@" + name
    }

    struct RowHeader {
        /// The sender's name, "via @bot", or both.
        var name: HostTexts.Shaped?
        /// "Forwarded from", under the name.
        var forward: HostTexts.Shaped?
        /// The status, the badge and the rest beside the name.
        var marks: SenderMarks?
        /// The forwarded author's photo, in the forward line's coordinates.
        var face: (peer: Int64, frame: CGRect)?
        /// How much of the name's line opens the sender.
        var clickWidth: CGFloat = 0

        /// Header.nameWidth: the line with its marks, and 8 between the name and the badge.
        var nameWidth: CGFloat { name.map { $0.size.width + 8 + (marks?.width ?? 0) } ?? 0 }
        var forwardWidth: CGFloat { forward?.size.width ?? 0 }
        var width: CGFloat { max(nameWidth, forwardWidth) }
        var height: CGFloat { (name?.size.height ?? 0) + (forward?.size.height ?? 0) }
    }

    /// The sender's name and the forward line over a message's content. `media`: a message with a picture or a file,
    /// which names its first author in Saved Messages too (ChatCompactMediaItem, ChatCompactAttachmentItem); a text
    /// there shows its author as the sender instead (ChatCompactChrome.showsForward).
    /// `mergedAbove`: goes on a series of the same sender's, so the bot is not named again.
    func rowHeader(_ message: HistoryMessage, showsName: Bool, media: Bool, mergedAbove: Bool, maxWidth: CGFloat) -> RowHeader? {
        let incoming = message.isIncoming
        var pieces: [TextPiece] = [], clickWidth: CGFloat = 0, marks: SenderMarks?
        let via = mergedAbove ? nil : viaBot(message)
        let viaText = strings("Chat.Message.Via", fallback: "via") + " "
        let viaWidth = via.map { ChatPaneLibrary.width(viaText + $0, nameFont) } ?? 0
        if showsName, incoming {
            let title = senderTitle(message)
            if !title.isEmpty {
                let color = senderColor(message)
                marks = senderMarks(message, color: color)
                let taken = (marks?.width ?? 0) + (marks?.status == nil ? 0 : 1) // Header.nameLimit
                let shown = Self.oneLine(title, nameFont, max(1, maxWidth - taken - (via == nil ? 0 : viaWidth + 4)))
                clickWidth = ChatPaneLibrary.width(shown, nameFont)
                pieces.append(TextPiece(shown, nameFont, color))
            }
        }
        if let via {
            // ChatCompactChrome.viaBot.
            let side = incoming ? "incoming" : "outgoing"
            pieces.append(TextPiece((pieces.isEmpty ? "" : " ") + viaText, nameFont, palette["grayTextBubble_\(side)"]))
            pieces.append(TextPiece(via, nameFont, palette["linkBubble_\(side)"], link: "via"))
        }
        let id = "\(message.chatId):\(message.id)"
        var header = RowHeader(name: pieces.isEmpty ? nil : texts.shape("hd" + id, pieces, maxWidth: 2000), marks: marks, clickWidth: clickWidth)
        if media || !isSaved(message.chatId), let source = forwardSource(message) {
            let width = max(1, min(maxWidth, 250))
            let font = LoomShapedFont.systemFont(ofSize: 12), bold = LoomShapedFont.systemFont(ofSize: 12, weight: .medium)
            let color = incoming ? palette["linkBubble_incoming"] : palette["grayTextBubble_outgoing"]
            let peer = source.peer
            pieces = []
            let format = peer == nil ? strings("Chat.Bubbles.ForwardedFrom_New", fallback: "Forwarded from: %@")
                : strings("Chat.Bubbles.ForwardedFrom_WithPhoto", fallback: "Forwarded from:## %@")
            let parts = format.components(separatedBy: "%@")
            let lead = (parts.first ?? "").replacingOccurrences(of: "##", with: "")
            // Two lines at most.
            let title = Self.oneLine(source.title, bold, width * 2 - ChatPaneLibrary.width(lead, font) - 40)
            pieces.append(TextPiece(peer == nil ? lead : lead.trimmingCharacters(in: .whitespaces), font, color))
            if peer != nil {
                pieces.append(TextPiece("##", font, .clear, link: "photo"))
                pieces.append(TextPiece(" ", font, color))
            }
            pieces.append(TextPiece(title, peer == nil ? font : bold, color, link: "name"))
            pieces.append(TextPiece(parts.dropFirst().joined(separator: "%@"), font, color))
            let shaped = texts.shape("hf" + id, pieces.filter { !$0.text.isEmpty }, maxWidth: max(40, maxWidth))
            header.forward = shaped
            if let peer, let rect = shaped.links.first(where: { $0.target == "photo" })?.rect {
                header.face = (peer, CGRect(x: rect.minX + 2, y: rect.minY, width: 14, height: 14))
            }
        }
        return header.name == nil && header.forward == nil ? nil : header
    }

    /// Draws the header at the content's `x` under the row's `top` inset, registers what a click on it does, and leaves its marks
    /// and small photo for `put` to add to the row. `right`: see placeMarks. The name stands 1 higher than the inset, a forward
    /// line without a name 3 (ChatRowGeometry.forwardNamePoint); without bubbles they stand on it and 1 under.
    func placeHeader(_ header: RowHeader, _ message: HistoryMessage, x: CGFloat, top: CGFloat, right: CGFloat?, plain: Value = .null) -> [Value] {
        var parts: [Value] = []
        let listed = right == nil
        if let name = header.name {
            let y = listed ? top : top - 1, left = x + (header.marks?.verificationInset ?? 0)
            parts.append(.record(["k": .string("header"), "s": name.spans, "x": .num(left), "y": .num(y), "f": plain]))
            if let via = viaBot(message) {
                // Puts "@bot " in the composer, for another message by way of it.
                for link in name.links where link.target == "via" { pendingHits.append(HistoryHit(rect: link.rect.offsetBy(dx: left, dy: y), target: "command:" + via)) }
            }
            if header.clickWidth > 0 {
                pendingHits.append(HistoryHit(rect: CGRect(x: left, y: y, width: header.clickWidth, height: name.size.height), target: "peer:\(message.senderId)"))
            }
            if let marks = header.marks { placeMarks(marks, sender: message.senderId, name: CGPoint(x: x, y: y), nameSize: name.size, right: right) }
        }
        if let forward = header.forward {
            let y = top + (listed ? 1 : 0) + (header.name?.size.height ?? -3)
            parts.append(.record(["k": .string("forward"), "s": forward.spans, "x": .num(x), "y": .num(y), "f": plain]))
            if let origin = message.forward, let peer = origin.userId ?? origin.chatId {
                // A channel's post is opened in the channel, anyone else's profile (ChatCompactForward.source).
                let post = origin.isChannelPost ? origin.messageId.flatMap { $0 == 0 ? nil : $0 } : nil
                for link in forward.links { pendingHits.append(HistoryHit(rect: link.rect.offsetBy(dx: x, dy: y), target: post.map { "goto:\(peer):\($0)" } ?? "peer:\(peer)")) }
            } else {
                // Who hides their account behind what is forwarded.
                for link in forward.links { pendingHits.append(HistoryHit(rect: link.rect.offsetBy(dx: x, dy: y), target: "hidden:forward")) }
            }
            if let face = header.face {
                pendingFaces.append(.record(["n": .string(avatarName(face.peer, size: 14)), "p": .num(Double(face.peer)),
                                             "x": .num(x + face.frame.minX), "y": .num(y + face.frame.minY), "w": .num(14), "h": .num(14),
                                             "bw": .num(0), "bc": .null]))
            }
        }
        return parts
    }
}
