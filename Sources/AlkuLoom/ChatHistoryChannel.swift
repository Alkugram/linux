import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import LoomLinux

/// Channel posts as Telegram for macOS draws them: the views (an eye and the count) and the author's signature before
/// the time (`ChatCompactChrome.channel`, ChatCompactChromeChannel.swift), and under posts of channels with a
/// discussion group the comments row (`ChatCompactChrome.comments`, ChatLoomDrawnRowChrome.addComments).
extension ChatHistoryLibrary {
    /// `ChatCompactChromeChannel.metadataWidth`: wider counts or signatures are not shown.
    static let channelMetadataWidth: CGFloat = 60
    /// `ChatHistoryMetrics.channelCommentsBubbleHeight`.
    static let commentsHeight: CGFloat = 42

    struct ChannelStamp {
        var icon: String
        var iconFrame: CGRect
        var views: HostTexts.Shaped
        var viewsFrame: CGRect
        var signature: HostTexts.Shaped?
        var signatureFrame: CGRect?
        /// The room the time moves right by (`rightLead`).
        var lead: CGFloat

        func marks(x: CGFloat, y: CGFloat) -> [Value] {
            [.record(["n": .string(icon), "x": .num(x + iconFrame.minX), "y": .num(y + iconFrame.minY),
                      "w": .num(iconFrame.width), "h": .num(iconFrame.height)])]
        }

        func parts(x: CGFloat, y: CGFloat) -> [Value] {
            var list: [Value] = [.record(["s": views.spans, "x": .num(x + viewsFrame.minX), "y": .num(y + viewsFrame.minY), "f": .null])]
            if let signature, let frame = signatureFrame {
                list.append(.record(["s": signature.spans, "x": .num(x + frame.minX), "y": .num(y + frame.minY), "f": .null]))
            }
            return list
        }
    }

    /// `ChatCompactChrome.channel`: in a 16-point strip, the eye 2 in, the count 2 after it, the signature (13
    /// characters at most) 2 after that; the time follows. `overlay`: on a picture's pill, in white, 4 in.
    func channelStamp(_ message: HistoryMessage, incoming: Bool, overlay: Bool = false) -> ChannelStamp? {
        guard message.channelPost == true, let info = message.channel else { return nil }
        let gray = overlay ? RGBA.white : palette[incoming ? "grayTextBubble_incoming" : "grayTextBubble_outgoing"]
        var views = texts.shape("cv\(message.chatId):\(message.id)", [TextPiece(Self.pretty(max(1, info.views)), timeFont, gray)], maxWidth: 1000)
        guard views.size.width <= Self.channelMetadataWidth else { return nil }
        // AlkuGram: the views gained today, on posts of channels the user owns or administers, when it still fits.
        if let gain = viewsGain(message, views: info.views) {
            let gained = texts.shape("cv\(message.chatId):\(message.id)", [TextPiece(Self.pretty(max(1, info.views)) + " (+\(Self.pretty(gain)))", timeFont, gray)],
                                     maxWidth: 1000)
            if gained.size.width <= Self.channelMetadataWidth { views = gained }
            else { views = texts.shape("cv\(message.chatId):\(message.id)", [TextPiece(Self.pretty(max(1, info.views)), timeFont, gray)], maxWidth: 1000) }
        }
        let strip: CGFloat = 16
        func focus(_ size: CGSize, x: CGFloat) -> CGRect {
            CGRect(x: x, y: floor((strip - size.height) / 2), width: size.width, height: size.height)
        }
        let icon = overlay ? "icon.bubbleViewsOverlay" : (incoming ? "icon.bubbleViewsIn" : "icon.bubbleViewsOut")
        var x: CGFloat = overlay ? 4 : 0
        let iconFrame = focus(CGSize(width: 15, height: 15), x: x + 2)
        x = iconFrame.maxX
        let viewsFrame = focus(views.size, x: x + 2)
        x = viewsFrame.maxX
        var signature: HostTexts.Shaped?
        var signatureFrame: CGRect?
        // With the authors' profiles shown the signature is not repeated here (`profiles ? nil : author`).
        if let name = message.signature, message.senderUserId == nil {
            let short = name.count > 13 ? String(name.prefix(13)) + "..." : name
            let shaped = texts.shape("cs\(message.chatId):\(message.id)", [TextPiece(short, timeFont, gray)], maxWidth: 1000)
            let frame = focus(shaped.size, x: x + 2)
            x = frame.maxX
            signature = shaped
            signatureFrame = frame
        }
        return ChannelStamp(icon: icon, iconFrame: iconFrame, views: views, viewsFrame: viewsFrame, signature: signature,
                            signatureFrame: signatureFrame, lead: x - (overlay ? 4 : 0))
    }

    /// `ChatCompactChrome.alkuGramViewsGain`: on with AlkuGram's showViewsGain, for broadcast channels the user created
    /// or administers.
    func viewsGain(_ message: HistoryMessage, views: Int) -> Int? {
        guard views > 0, message.id > 0, DisplaySettings.current.showViewsGain, Self.administers(account.store, message.chatId) else { return nil }
        return account.viewsTracker.gain(chat: message.chatId, message: message.id, posted: message.date, views: views)
    }

    static func administers(_ store: Store, _ chatId: Int64) -> Bool {
        guard let type = store.chats[chatId]?.raw.object("type"), type.bool("is_channel"), let id = type.int("supergroup_id"),
              let status = store.supergroups[id]?.object("status")?.type else { return false }
        return status == "chatMemberStatusCreator" || status == "chatMemberStatusAdministrator"
    }

    struct Comments {
        var title: String
        var size: CGSize
        var peers: [Int64]
        var hasUnread: Bool
        /// The least bubble width that holds the row.
        var width: CGFloat
    }

    /// `ChatCompactChrome.comments`: "N comments" (or "Leave a Comment") in 14 points, accent, up to three recent
    /// commenters' avatars before it and the chevron after it. Nil where the channel has no discussion group.
    func comments(_ message: HistoryMessage) -> Comments? {
        guard message.channelPost == true, let info = message.channel, let count = info.replies else { return nil }
        let title = count == 0 ? strings("Channel.Comments.LeaveComment", fallback: "Leave a Comment")
            : strings.plural("Channel.Comments.Count", count, separated: true)
        let font = LoomShapedFont.systemFont(ofSize: 14)
        let shaped = texts.shape("cc\(message.chatId):\(message.id)", [TextPiece(title, font, palette["accentIcon"])], maxWidth: 1000)
        let peers = Array(info.repliers.prefix(3))
        var width = shaped.size.width + 6 * 4 + 13
        if peers.isEmpty {
            width += 18 + 2
        } else if peers.count == 1 {
            width += 24
        } else {
            width += 22 + 22 * CGFloat(peers.count - 1)
        }
        width += 18
        if info.hasUnreadReplies { width += 10 }
        return Comments(title: title, size: shaped.size, peers: peers, hasUnread: info.hasUnreadReplies, width: ceil(width))
    }

    struct CommentsChrome {
        var avatars: [Value] = []
        var boxes: [Value] = []
        var marks: [Value] = []
        var dots: [Value] = []
        var counter: Value = .null
    }

    /// `ChatLoomDrawnRowChrome.addComments(bubble:incoming:)` in bubble mode: the last 42 points of the bubble, a
    /// hairline at its top, the avatars (22, 18 apart) or the comment icon 19 in, the title 6 after them, the
    /// chevron 6 from the right end.
    func commentsChrome(_ data: Comments, bubble: CGRect, incoming: Bool) -> CommentsChrome {
        var chrome = CommentsChrome()
        let height = Self.commentsHeight
        let frame = CGRect(x: bubble.minX, y: bubble.maxY - height, width: bubble.width, height: height)
        let tail: CGFloat = 6
        let leading: CGFloat = incoming ? tail : 0
        let bodyWidth = frame.width - tail
        func focusY(_ h: CGFloat) -> CGFloat { floor((height - h) / 2) }
        chrome.boxes.append(.record(["x": .num(frame.minX + leading), "y": .num(frame.minY), "w": .num(bodyWidth), "h": .num(1), "r": .num(0),
                                     "c": .string(palette["accentIconBubble_incoming"].withAlpha(0.15).hex)]))
        if data.peers.isEmpty {
            chrome.marks.append(.record(["n": .string("icon.channelComments"), "x": .num(frame.minX + 13 + 6), "y": .num(frame.minY + focusY(18)),
                                         "w": .num(18), "h": .num(18)]))
        } else {
            let ring = palette[incoming ? "bubbleBackground_incoming" : "bubbleBackground_outgoing"]
            for (index, peer) in data.peers.enumerated() {
                let name = account.store.users[peer] != nil || account.store.chats[peer] == nil
                    ? avatars.name(forUser: account.store.users[peer], id: peer, size: 22)
                    : avatars.name(for: account.store.chats[peer]!, size: 22)
                // The Mac cuts each later avatar's left edge out of the one before it (LoomPeerAvatars.contentName,
                // clipped); a ring in the bubble's colour does the same on a flat bubble.
                chrome.avatars.append(.record(["n": .string(name), "p": .num(Double(peer)), "x": .num(frame.minX + 13 + 6 + CGFloat(index) * 18),
                                               "y": .num(frame.minY + focusY(22)), "w": .num(22), "h": .num(22),
                                               "bw": .num(index == 0 ? 0 : 1.5), "bc": index == 0 ? .null : .string(ring.hex)]))
            }
        }
        let areaWidth: CGFloat = data.peers.isEmpty ? 18 : data.peers.count == 1 ? 24 : 22 + 17 * CGFloat(data.peers.count - 1)
        let textX = 18 + 6 + areaWidth + 6
        let textY = focusY(data.size.height) - 1
        chrome.counter = .record(["t": .string(data.title), "s": .num(14), "c": .string(palette["accentIcon"].hex),
                                  "x": .num(frame.minX + textX), "y": .num(frame.minY + textY)])
        chrome.marks.append(.record(["n": .string("icon.channelCommentsNext"), "x": .num(frame.maxX - 18 - 6), "y": .num(frame.minY + focusY(18)),
                                     "w": .num(18), "h": .num(18)]))
        if data.hasUnread {
            chrome.dots.append(.record(["x": .num(frame.minX + textX + data.size.width + 6), "y": .num(frame.minY + focusY(6) + 1),
                                        "w": .num(6), "h": .num(6), "c": .string(palette["accentIcon"].hex)]))
        }
        return chrome
    }
}

extension ChatHistoryLibrary {
    /// Grows the bubble of a file, a map or another card by the comments' row (ChatCompactCardGeometry's commentsHeight). What
    /// has no bubble (a sticker) is left as it is.
    func addComments(_ message: HistoryMessage, _ data: Comments, _ height: inout CGFloat, _ record: inout Value) {
        guard case var .record(fields) = record, let x = fields["x"]?.asDouble, let y = fields["y"]?.asDouble,
              let w = fields["w"]?.asDouble, let h = fields["h"]?.asDouble, w > 0 else { return }
        let bubble = CGRect(x: x, y: y, width: max(w, data.width), height: h + Self.commentsHeight)
        height += Self.commentsHeight
        fields["w"] = .num(bubble.width)
        fields["h"] = .num(bubble.height)
        for name in ["bd", "bubble"] {
            guard case var .record(backdrop)? = fields[name] else { continue }
            backdrop["w"] = .num(bubble.width)
            backdrop["h"] = .num(bubble.height)
            fields[name] = .record(backdrop)
        }
        let drawn = commentsChrome(data, bubble: bubble, incoming: true)
        var chrome: [String: Value] = ["sx": .num(0)], faces = drawn.avatars
        if case let .record(own)? = fields["chrome"] { for (name, value) in own { chrome[name] = value } }
        // The sender's photo stays at the bubble's bottom.
        for case var .record(face) in chrome["av"]?.asList ?? [] {
            if face["w"] == .num(36), let top = face["y"]?.asDouble { face["y"] = .num(CGFloat(top) + Self.commentsHeight) }
            faces.append(.record(face))
        }
        chrome["av"] = .list(faces)
        chrome["boxes"] = .list((chrome["boxes"]?.asList ?? []) + drawn.boxes)
        chrome["marks"] = .list((chrome["marks"]?.asList ?? []) + drawn.marks)
        chrome["cm"] = drawn.counter
        if !drawn.dots.isEmpty { chrome["dots"] = .list(drawn.dots) }
        fields["chrome"] = .record(LoomRecord(chrome))
        pendingHits.append(HistoryHit(rect: CGRect(x: bubble.minX, y: bubble.maxY - Self.commentsHeight, width: bubble.width, height: Self.commentsHeight),
                                      target: "comments:\(message.id)"))
        record = .record(fields)
    }
}
