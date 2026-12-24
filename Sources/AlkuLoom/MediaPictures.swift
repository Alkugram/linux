import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// Photos, videos, GIFs and albums of them. A message is one row and one bubble, as in Telegram for macOS (ChatCompactMediaItem,
/// ChatCompactMediaGeometry): the forward line and the reply, the caption (below, or above with `show_caption_above_media`),
/// the reactions and a channel post's comments are drawn into the picture's row.
extension ChatHistoryLibrary {
    /// Pictures, measured, and how to draw them at a point of the row.
    struct Picture {
        var size: CGSize
        /// How they lie in an album's grid; a single one touches every side.
        var draw: (_ origin: CGPoint, _ corners: (LayoutPositionFlags) -> PictureCorners) -> PictureDrawing
    }

    struct PictureDrawing {
        var cells: [Value] = []
        var parts: [Value] = []
        var marks: [Value] = []
        /// A bot's widget in place of pictures (Widgets/), once the time's place over it is known.
        var widget: ((_ stamp: CGRect?) -> Value)?
    }

    struct PictureCorners: Equatable {
        var tl: CGFloat = 0, tr: CGFloat = 0, bl: CGFloat = 0, br: CGFloat = 0
    }

    /// Something of its own under the pictures, where a caption would be (a live location's words).
    struct PictureFoot {
        var height: CGFloat
        var draw: (_ origin: CGPoint) -> PictureDrawing
    }

    static let everySide: LayoutPositionFlags = [.top, .bottom, .left, .right]
    /// ChatCompactMediaGeometry.cornerInset: the bubble's edge around the pictures.
    static let pictureEdge: CGFloat = 1

    /// ChatCompactRowGeometry.blockWidth: the room for what a bubble holds.
    func blockWidth(_ message: HistoryMessage, inGroup: Bool) -> CGFloat {
        if message.listed == true { return max(100, min(800, width) - listX - bubbleStamp(message).right.width - 44) }
        let avatar: CGFloat = inGroup && message.isIncoming ? avatarRoom : 0
        return max(100, min(width - avatar - (message.isIncoming ? 0 : topicRoom) - 13 - 28 - 36 - 20 - (shareMessage != nil ? Self.shareRoom : 0), 450))
    }

    func picture(_ group: [HistoryMessage], inGroup: Bool, comments: Bool = false) -> Picture? {
        let message = group[0], block = blockWidth(message, inGroup: inGroup)
        if group.count > 1 {
            guard message.albumKind == .pictures else { return nil }
            // ChatCompactMediaItem.measure: up to 360 wide and 320 tall; 2 between the pictures inside a bubble, 4 without.
            let width = min(360, block)
            let grid = ChatAlbumGrid(sizes: group.map(pictureSize), maxSize: CGSize(width: width, height: min(width, 320)),
                                     spacing: comments || albumHasBubble(group) ? 2 : 4, scale: CGFloat(scale))
            return self.grid(group, grid)
        }
        if message.contentType == "messageWidget" { return widgetPicture(message, room: block) }
        if message.contentType == "messagePaidMedia" { return paidPicture(message, inGroup: inGroup) }
        let captioned = !message.caption.isEmpty
        let size: CGSize
        if let photo = message.photo {
            size = Self.photoSize(CGSize(width: photo.width, height: photo.height), block: block, captioned: captioned)
        } else {
            let isVideo = message.contentType == "messageVideo"
            guard isVideo || message.contentType == "messageAnimation", let media = message.content?.object(isVideo ? "video" : "animation") else { return nil }
            size = Self.clipSize(CGSize(width: CGFloat(media.int("width") ?? 0), height: CGFloat(media.int("height") ?? 0)), isVideo: isVideo, block: block, captioned: captioned)
        }
        return Picture(size: size) { origin, corners in
            var drawing = PictureDrawing()
            let frame = CGRect(origin: origin, size: size), corners = corners(Self.everySide)
            let own = self.visualCell(message, frame: frame, corners: corners, alone: true)
            // A picture narrower than its bubble (one with a caption) lies on a blurred copy of itself (resizeMode .blurBackground).
            if own.covers == false, let behind = self.pictureImage(message) {
                drawing.cells.append(self.plainCell("vb\(message.id)", frame, corners, image: "media:cards:blur:" + behind))
            }
            drawing.cells.append(.record(LoomRecord(own.cell)))
            drawing.parts = own.parts
            self.pendingHits.append(HistoryHit(rect: frame, target: self.cover(message).map { Self.coverTarget($0, message) } ?? "media:\(message.chatId):\(message.id)"))
            return drawing
        }
    }

    /// ChatLayoutUtils.fittedImageSize: within 320 points a side, never larger than it is unless it is tiny; as wide as the
    /// column when words stand under it.
    static func photoSize(_ size: CGSize, block: CGFloat, captioned: Bool) -> CGSize {
        let side = min(block, 320)
        var w = max(1, size.width), h = max(1, size.height)
        let fit = min(1, side / w, side / h)
        w *= fit; h *= fit
        if w < 100, h < 100 { let grow = min(200 / w, 200 / h); w *= grow; h *= grow }
        if captioned { w = max(side, w) }
        return CGSize(width: max(100, floor(w)), height: max(46, floor(h)))
    }

    /// ChatLayoutUtils.videoContentSize: grown until its short side is 300, then a landscape video fits 420 points
    /// wide at that height, anything else 320 × 320.
    static func clipSize(_ size: CGSize, isVideo: Bool, block: CGFloat, captioned: Bool) -> CGSize {
        let side = min(block, 320)
        var w = size.width, h = size.height
        if w <= 0 || h <= 0 { w = 300; h = 300 }
        let aspect = w / h, addition = max(300 - w, 300 - h)
        if addition > 0 { w += addition * aspect; h += addition }
        let fit = isVideo && w > h ? min(min(420, block) / w, 1) : min(1, side / w, side / h)
        w *= fit; h *= fit
        if captioned { w = max(side, w) }
        return CGSize(width: max(100, floor(w)), height: max(46, floor(h)))
    }

    /// GroupedLayout's grid (ChatLoomDrawnVisual's cells): each picture fills its cell.
    func grid(_ group: [HistoryMessage], _ grid: ChatAlbumGrid) -> Picture {
        Picture(size: grid.size) { origin, corners in
            var drawing = PictureDrawing()
            for (index, (member, cell)) in zip(group, grid.cells).enumerated() {
                let frame = cell.layoutFrame.offsetBy(dx: origin.x, dy: origin.y)
                let drawn = self.visualCell(member, frame: frame, corners: corners(grid.cells.count == 1 ? Self.everySide : cell.positionFlags), index: index)
                drawing.cells.append(.record(LoomRecord(drawn.cell)))
                drawing.parts += drawn.parts
                // A paid message's pictures share its id: their place follows it.
                let place = member.isPaid ? ":\(index)" : ""
                self.pendingHits.append(HistoryHit(rect: frame, target: self.cover(member).map { Self.coverTarget($0, member) } ?? "media:\(member.chatId):\(member.id)\(place)"))
            }
            return drawing
        }
    }

    /// The row of a picture message: ChatCompactMediaGeometry's bubble with everything the message has in it.
    /// `showsName`: the sender's name, which the Mac writes over pictures only without bubbles, and over a map.
    func pictureRow(_ group: [HistoryMessage], _ picture: Picture, neighbors: BubbleNeighbors, showsAvatar: Bool, inGroup: Bool,
                    showsName: Bool = false, comments: Comments? = nil, foot: PictureFoot? = nil) -> (CGFloat, Value) {
        var message = group[0]
        if group.contains(where: { $0.pinned == true }) { message.pinned = true }
        message.editDate = Self.editDate(group)
        let incoming = message.isIncoming, listed = message.listed == true
        let side = incoming ? "incoming" : "outgoing", size = picture.size, inner: CGFloat = 7
        let hasBubble = !listed && (comments != nil || foot != nil || albumHasBubble(group))
        // An album shows a caption when one of its messages has it, as the Mac's grouped item.
        let captioned = foot == nil ? group.filter { !$0.caption.isEmpty } : []
        let above = captioned.count == 1 && captioned[0].content?.bool("show_caption_above_media") == true
        let reactions = group.first { !$0.reactions.isEmpty }?.reactions ?? []

        let header = rowHeader(message, showsName: showsName, media: true, mergedAbove: neighbors.mergedAbove,
                               maxWidth: max(40, listed ? blockWidth(message, inGroup: inGroup) : size.width - 28))
        let headerHeight = header.map { $0.height + (listed && $0.name != nil ? 2 : 0) } ?? 0
        let reply = replyBlock(message, incoming: incoming, maxWidth: listed ? blockWidth(message, inGroup: inGroup) : max(40, size.width - 22))

        // The caption, styled as a text message is.
        let captionWidth = max(40, size.width - (listed ? 0 : 28) - (group.count == 1 ? inner : 0))
        var words: HistoryMessage?, caption: HostTexts.Shaped?, check: (block: FactCheckBlock, top: CGFloat)?
        if captioned.count == 1 {
            var shown = captioned[0]
            shown.text = shown.caption
            var body = messageBody(shown, incoming: incoming, maxWidth: captionWidth)
            if let block = factCheck(shown, incoming: incoming, width: body.size.width, maxWidth: captionWidth) {
                check = (block, body.size.height + FactCheckBlock.inset)
                body = block.extending(body)
            }
            words = shown
            caption = body
        }

        // Down the row: ChatCompactMediaGeometry.init.
        let top: CGFloat = listed ? 6 : hasBubble ? 10 : 2
        let bleed: CGFloat = headerHeight > 0 || reply != nil ? 2 : -inner
        let captionAbove = above ? caption!.size.height + inner * 2 : 0
        let contentTop = top + headerHeight + (reply == nil ? 0 : Reply.contentInset) + (hasBubble ? bleed : listed && reply != nil && header?.name != nil ? 5 : 0) + captionAbove
        let overlay = !listed && (caption == nil || above) && foot == nil
        let stamp = bubbleStamp(message)
        var reacted = message
        reacted.reactions = reactions
        let inside = caption != nil || foot != nil
        let chips = reactionChips(reacted, incoming: incoming, maxWidth: inside ? captionWidth : size.width + 40, outside: !inside && !listed)
        let dated = stamp.right.width + (overlay ? 7 : 0) + 10
        var captionHeight: CGFloat = 0
        if let caption, !above {
            captionHeight = caption.size.height + inner + (chips == nil && !listed && size.width - 22 < caption.lastLine + dated ? 16 : 0)
        } else if let foot {
            captionHeight = foot.height
        }
        let bottom: CGFloat = hasBubble && (overlay || foot != nil) ? inner - Self.pictureEdge * 2 - 2 : top
        let chipsGap: CGFloat = listed ? 7 : 4
        let insideHeight = inside ? chips.map { chipsGap + $0.height + (!listed && $0.width + dated > size.width - 22 ? 16 : 0) } ?? 0 : 0
        let commentsHeight = comments == nil ? 0 : Self.commentsHeight
        let bodyHeight = max(24, size.height + contentTop + bottom + captionHeight + insideHeight) + commentsHeight
        let height = bodyHeight + (inside ? 0 : chips.map { chipsGap + $0.height } ?? 0)

        // Across it.
        let edge = hasBubble ? Self.pictureEdge : 0
        let bubbleWidth = max(size.width + 6 + edge * 2, comments?.width ?? 0)
        let left: CGFloat = 13 + (inGroup && incoming ? avatarRoom : 0)
        let bubble = CGRect(x: incoming ? left : width - bubbleWidth - 13, y: 2, width: bubbleWidth, height: bodyHeight - 4)
        let media = CGRect(origin: CGPoint(x: listed ? listX : bubble.minX + (incoming ? 6 : 0) + edge, y: contentTop), size: size)
        let textX = listed ? media.minX : media.minX + 11

        // The pictures' corners follow the bubble's where nothing else is between them (ImageCorners.chatMedia).
        var radii = BubbleMask.corners(neighbors)
        if incoming { radii = (radii.tr, radii.tl, radii.br, radii.bl, radii.tail) }
        let upside = header != nil || reply != nil || above, downside = (inside && !above) || comments != nil
        func corners(_ flags: LayoutPositionFlags) -> PictureCorners {
            var flags = flags
            if listed { flags = [] }
            if hasBubble, upside { flags.remove(.top) }
            if hasBubble, downside { flags.remove(.bottom) }
            func radius(_ sides: LayoutPositionFlags, _ value: Double) -> CGFloat {
                guard flags.isSuperset(of: sides) else { return 5 }
                return hasBubble ? max(0, value - Self.pictureEdge) : 17
            }
            return PictureCorners(tl: radius([.top, .left], radii.tl), tr: radius([.top, .right], radii.tr),
                                  bl: radius([.bottom, .left], radii.bl), br: radius([.bottom, .right], radii.br))
        }
        var drawing = picture.draw(media.origin, corners)

        if let header {
            drawing.parts += placeHeader(header, message, x: textX, top: top, right: listed ? nil : bubble.maxX - 11, plain: .record([:]))
        }
        var chrome: [String: Value] = ["sx": .num(0)]
        if let caption, let words {
            let origin = CGPoint(x: textX, y: above ? media.minY - inner - caption.size.height : media.maxY + inner)
            drawing.parts.append(.record(["k": .string("caption"), "s": caption.spans, "x": .num(origin.x), "y": .num(origin.y), "f": shimmer(words) == .null ? .record([:]) : shimmer(words)]))
            selectable(caption, of: words, at: origin)
            pendingHits += caption.links.map { HistoryHit(rect: $0.rect.offsetBy(dx: origin.x, dy: origin.y), target: Self.textTarget($0.target, words)) }
            if let check { chrome["fc"] = placeFactCheck(check.block, words, CGPoint(x: origin.x, y: origin.y + check.top)) }
        }
        if let foot {
            let more = foot.draw(CGPoint(x: textX, y: media.maxY))
            drawing.parts += more.parts
            drawing.marks += more.marks
        }

        var pill = Value.null
        if overlay {
            let right = min((hasBubble ? bubble.maxX : media.maxX) - 11 - (incoming ? 0 : 6) + 5, media.maxX - 5)
            let over = pictureStamp(message, right: right, bottom: bubble.maxY - 8 - (hasBubble ? 0 : 2) - commentsHeight)
            pill = over.pill
            drawing.parts += over.parts
            drawing.marks += over.marks
        } else {
            let origin = listed ? CGPoint(x: width - stamp.right.width - 12, y: top)
                : CGPoint(x: bubble.maxX - stamp.right.width - 11 - (incoming ? 0 : 6), y: bubble.maxY - 16 - 6 - commentsHeight)
            let placed = placeStamp(stamp, origin)
            drawing.parts += placed.parts
            drawing.marks += placed.marks
        }

        var record: [String: Value] = [
            "vm": .bool(true),
            "x": .num(bubble.minX), "y": .num(bubble.minY), "w": .num(bubble.width), "h": .num(bubble.height),
            "bd": hasBubble ? bubbleBackdrop(bubble, incoming: incoming, neighbors: neighbors) : .null,
            "boxes": .list([]), "cells": .list(drawing.cells), "plates": .list([]), "timers": .list([]),
            "marks": .list(drawing.marks), "pill": pill, "parts": .list(drawing.parts),
            "dim": .bool(group.allSatisfy(\.isDimmed)),
        ]
        if let widget = drawing.widget {
            var stamp: CGRect?
            if case let .record(at) = pill { stamp = CGRect(x: at["x"]?.asDouble ?? 0, y: at["y"]?.asDouble ?? 0, width: at["w"]?.asDouble ?? 0, height: at["h"]?.asDouble ?? 0) }
            record["widget"] = widget(stamp)
        }
        if let chips {
            let captionBottom = caption == nil || above ? media.maxY + (foot?.height ?? 0) : media.maxY + inner + caption!.size.height
            let origin = inside || listed ? CGPoint(x: textX, y: captionBottom + chipsGap)
                : CGPoint(x: incoming ? bubble.minX + 6 : media.maxX - chips.width, y: bubble.maxY + 4)
            record["reactions"] = .list(chips.records(x: origin.x, y: origin.y))
        }
        if let reply {
            record["reply"] = placeReply(reply, message, CGRect(x: textX, y: Reply.top(headerHeight: headerHeight) - (listed ? 4 : 0), width: listed ? reply.width : size.width - 22, height: Reply.height))
        }
        var faces: [Value] = []
        if showsAvatar { faces.append(avatarFace(message, y: listed ? 6 : ceil(height) - 36)) }
        if let comments {
            let drawn = commentsChrome(comments, bubble: bubble, incoming: incoming)
            faces += drawn.avatars
            chrome["boxes"] = .list(drawn.boxes)
            chrome["marks"] = .list(drawn.marks)
            chrome["cm"] = drawn.counter
            if !drawn.dots.isEmpty { chrome["dots"] = .list(drawn.dots) }
            pendingHits.append(HistoryHit(rect: CGRect(x: bubble.minX, y: bubble.maxY - commentsHeight, width: bubble.width, height: commentsHeight), target: "comments:\(message.id)"))
        }
        if !faces.isEmpty { chrome["av"] = .list(faces) }
        if chrome.count > 1 { record["chrome"] = .record(LoomRecord(chrome)) }
        return (height, .record(LoomRecord(record)))
    }

    /// A bubble's fill through its mask with the tail (ChatLoomBubbleBackdrop).
    func bubbleBackdrop(_ bubble: CGRect, incoming: Bool, neighbors: BubbleNeighbors) -> Value {
        .record([
            "direct": .bool(true), "fill": .string(incoming ? "bubble:incoming" : "bubble:outgoing"), "fm": .string("stretch"),
            "mask": .string(BubbleMask.name(incoming: incoming, neighbors: neighbors)),
            "slice": .string(BubbleMask.slice(incoming: incoming)), "assetScale": .num(Double(scale)),
            "x": .num(bubble.minX), "y": .num(bubble.minY), "w": .num(bubble.width), "h": .num(bubble.height),
        ])
    }

    /// Reactions outside a bubble, under a picture, a sticker or a card: the chips from the bubble's edge.
    func reactionsBelow(_ message: HistoryMessage, _ height: inout CGFloat, _ record: inout Value) {
        guard case var .record(fields) = record else { return }
        let incoming = message.isIncoming
        let listed = message.listed == true
        let left: CGFloat = listed ? listX - 6 : incoming ? 13 + (avatarsShown ? avatarRoom : 0) : 13
        let own = Self.rowWidth(record)
        let room = max(min(320, width - left - 13 - 60), own)
        guard let chips = reactionChips(message, incoming: incoming, maxWidth: room, outside: !listed) else { return }
        let x = incoming || listed ? left + 6 : width - 13 - 6 - chips.width
        let y = height + (listed ? 1 : 2)
        fields["reactions"] = .list(chips.records(x: x, y: y))
        height = y + chips.height + 4
        record = .record(fields)
    }

    // MARK: - Albums

    /// A picture's own size, as the grid measures it.
    func pictureSize(_ message: HistoryMessage) -> CGSize {
        if let photo = message.photo { return CGSize(width: max(1, photo.width), height: max(1, photo.height)) }
        let video = message.content?.object("video") ?? message.content?.object("animation")
        let w = CGFloat(video?.int("width") ?? 0), h = CGFloat(video?.int("height") ?? 0)
        return w > 0 && h > 0 ? CGSize(width: w, height: h) : CGSize(width: 320, height: 240)
    }

    /// Only an album with something besides its pictures has a bubble; else the wallpaper shows between them.
    func albumHasBubble(_ group: [HistoryMessage]) -> Bool {
        group.count == 1 || group.contains { !$0.caption.isEmpty } || group[0].forward != nil || group[0].replyTarget != nil || viaBot(group[0]) != nil || group[0].isPaid
    }

    /// The image name of a photo or video: its picture once it is here, else the blurred minithumbnail.
    func pictureImage(_ message: HistoryMessage) -> String? {
        let name = "\(message.chatId):\(message.id)"
        if Lockdown.hidesMedia(message, account.store) { return nil }
        if let photo = message.photo {
            if !waits(message, photo), let path = photoPath(photo) { return "photo:\(photo.fileId):" + path }
            return message.content?.object("photo").flatMap { visualThumbnail($0, key: name) }
        }
        let content = message.content
        return (content?.object("video") ?? content?.object("animation")).flatMap { visualThumbnail($0, key: name) }
    }

    /// The time (a channel post's views before it) in a dark pill that ends at `right` and `bottom`: 16 tall, 4 before
    /// the strip's first piece and 3 after its last (ChatCompactMediaGeometry's stamp).
    func pictureStamp(_ message: HistoryMessage, right: CGFloat, bottom: CGFloat) -> (pill: Value, parts: [Value], marks: [Value]) {
        let time = texts.shape("pt\(message.chatId):\(message.id)", [TextPiece(stampText(message), timeFont, .white)], maxWidth: 1000)
        let channel = channelStamp(message, incoming: message.isIncoming, overlay: true)
        let pin = pinLead(message), lead = pin + (channel?.lead ?? 0)
        let state = stampState(message)
        let w = lead + time.size.width + state.width + 10, h: CGFloat = 16
        let x = right - w, y = bottom - h
        var parts: [Value] = [.record(["k": .string("time"), "s": time.spans, "x": .num(x + 6 + lead), "y": .num(y + floor((h - time.size.height) / 2)), "f": .record([:])])]
        if let channel {
            for case var .record(part) in channel.parts(x: x + pin, y: y) {
                part["k"] = .string(parts.count == 1 ? "views" : "signature")
                part["f"] = .record([:])
                parts.append(.record(part))
            }
        }
        stampHit(message, CGRect(x: x, y: y, width: w, height: h))
        return (.record(["x": .num(x), "y": .num(y), "w": .num(w), "h": .num(h), "r": .num(h / 2), "c": .string("#00000066")]), parts,
                pinMark(message, x: x + 2, y: y, overlay: true) + (channel?.marks(x: x + pin, y: y) ?? []) + state.marks(x: x + 6 + lead + time.size.width, y: y - 1))
    }

    /// A cell that only shows an image over all of itself.
    func plainCell(_ key: String, _ frame: CGRect, _ corners: PictureCorners, image: String) -> Value {
        .record([
            "k": .string(key), "x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(frame.height), "img": .string(image),
            "ix": .num(0), "iy": .num(0), "iw": .num(frame.width), "ih": .num(frame.height),
            "tl": .num(corners.tl), "tr": .num(corners.tr), "bl": .num(corners.bl), "br": .num(corners.br), "pc": .bool(false), "ps": .string(""),
        ])
    }

    /// One picture as a cell (VisualCell): filling its frame, a video with its duration and play button. `alone`: a message
    /// of its own, whose picture shows whole and whose clip plays in place; `covers` is false when the frame is wider.
    func visualCell(_ message: HistoryMessage, frame: CGRect, corners: PictureCorners, index: Int = 0,
                    alone: Bool = false) -> (cell: [String: Value], parts: [Value], covers: Bool) {
        let size = pictureSize(message), cover = cover(message)
        let across = frame.width / size.width, down = frame.height / size.height
        let whole = alone && cover == nil
        let ratio = whole ? min(across, down) : max(across, down)
        var image = CGRect(x: (frame.width - size.width * ratio) / 2, y: (frame.height - size.height * ratio) / 2, width: size.width * ratio, height: size.height * ratio)
        // (Sizes are whole points: a difference of a point or two is not a narrower picture.)
        let covers = !whole || (abs(image.width - frame.width) < 3 && abs(image.height - frame.height) < 3)
        if covers, whole { image = CGRect(origin: .zero, size: frame.size) }
        let diameter: CGFloat = alone ? 40 : 30
        let isVideo = message.contentType == "messageVideo", isGif = message.contentType == "messageAnimation"
        // GIFs and videos play muted in place over their first frame (fetched for it as the automatic download rules allow).
        var clip: String?
        if whole, isVideo || isGif, Lockdown.loadsAlone(message, photo: false, account.store) {
            clip = loadsFromServer ? animationPath(message.content?.object(isVideo ? "video" : "animation"), rule: .video) : showsWaitingFiles ? nil : Self.demoClip(isVideo ? "video.mp4" : "gif.mp4")
        }
        let plays = clip != nil && PowerSaving.allows(isVideo ? "video" : "gif")
        let transfer = cover == nil && clip == nil ? mediaTransfer(message) : nil
        var cell: [String: Value] = [
            "k": .string("vc\(message.id):\(index)"), "x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(frame.height),
            "img": .string(pictureImage(message) ?? "media:visual:clear"),
            "ix": .num(image.minX), "iy": .num(image.minY), "iw": .num(image.width), "ih": .num(image.height),
            "tl": .num(corners.tl), "tr": .num(corners.tr), "bl": .num(corners.bl), "br": .num(corners.br), "pc": .bool(false),
            "ps": .string(plays ? "" : transfer?.shown ?? (isVideo ? "play" : message.photo.map(isHeld) == true ? "remote" : "")), "pp": .num(transfer?.part ?? 0),
            "pd": .num(diameter), "pb": .string("#00000099"), "pi": .null,
            "px": .num(floor((frame.width - diameter) / 2)), "py": .num(floor((frame.height - diameter) / 2)),
        ]
        if let clip {
            cell["player"] = .record(["s": .string((isVideo ? "anim:fill:" : "anim:gif:") + clip), "x": .num(image.minX), "y": .num(image.minY), "w": .num(image.width), "h": .num(image.height)])
        }
        var parts: [Value] = []
        var length = isVideo ? Int(message.content?.object("video")?.int("duration") ?? 0) : 0
        var label = isGif ? "GIF" : Self.duration(length)
        if let cover {
            cell["img"] = .string(coverImage(message, cover))
            // The cover is a picture of its own over the cell's (it fades when it is taken off), the dust over both.
            if case .secret = cover {} else { cell["sp"] = .bool(true); cell["live"] = .record(["s": .string(SpoilerDustLayer.media), "x": .num(0), "y": .num(0), "w": .num(frame.width), "h": .num(frame.height)]) }
            cell["ps"] = .string("")
            switch cover {
            case .spoiler, .locked, .stranger: cell["sp"] = .bool(true)
            case let .secret(time):
                cell["ps"] = .string("icon")
                cell["pi"] = .string("icon.mediaSecret")
                label = time > 0 ? shortDuration(time) : "1"
                length = max(length, 1)
            }
        }
        if length > 0 || (isVideo || isGif) && cover == nil {
            // A video that is not here yet: its size, a button or the loaded part beside its length.
            if let transfer, cover == nil, isVideo || isGif {
                let own = accessory(message, transfer, seconds: length, frame: frame, index: index, compact: !alone || isGif || frame.width < 200)
                cell["acc"] = own.cell
                parts += own.parts
                return (cell, parts, covers)
            }
            if plays, isVideo, cover == nil, let clip {
                cell["live"] = .record(["s": .string(VideoTimeLeftLayer.name(clip, seconds: length)), "x": .num(8), "y": .num(8), "w": .num(60), "h": .num(VideoTimeLeftLayer.height)])
                return (cell, parts, covers)
            }
            // ChatLoomDrawnVisualVideo.accessory: 10-point white text, 6 either side, 3 above and below, fully rounded.
            let text = texts.shape("vva\(message.chatId):\(message.id):\(index)", [TextPiece(label, LoomShapedFont.systemFont(ofSize: 10), .white)], maxWidth: 1000)
            let w = text.size.width + 12, h = text.size.height + 6
            cell["acc"] = .record(["x": .num(8), "y": .num(8), "w": .num(w), "h": .num(h), "r": .num(h / 2), "c": .string("#00000099"),
                                   "blur": .bool(false), "bf": .bool(false), "ring": .bool(false), "digits": .list([])])
            parts.append(.record(["k": .string("acc\(message.id):\(index)"), "s": text.spans, "x": .num(frame.minX + 14), "y": .num(frame.minY + 11), "f": .record([:])]))
        }
        return (cell, parts, covers)
    }
}

extension ChatHistoryLibrary {
    /// How a picture's or a video's file comes or goes (ChatLoomDrawnVisual.statusSignal, progress): what its middle shows, and
    /// what its label says.
    struct MediaTransfer: Equatable {
        enum Status { case remote, loading, sending }
        /// RadialProgress's state: a video that can be watched while it loads shows its play button all the same.
        var shown: String
        var status: Status
        /// 0…1.
        var part: Double
        var size: Int64
        var streams = false
    }

    /// Nil once the file is here. A photo or a GIF is fetched by itself, so it says nothing before it is asked for.
    func mediaTransfer(_ message: HistoryMessage) -> MediaTransfer? {
        guard message.deletedAt == nil, message.delivery != .failed, let content = message.content else { return nil }
        let isPhoto = message.contentType == "messagePhoto"
        let video = content.object("video") ?? content.object("animation")
        let shown = message.photo?.fileId
        let file = isPhoto ? content.object("photo")?.objects("sizes").lazy.compactMap { $0.object("photo") }.first { $0.int("id") == shown } : video?.object(message.contentType == "messageVideo" ? "video" : "animation")
        guard let file, let id = file.int("id") else { return nil }
        transferFiles.insert(id)
        let state = account.files.state(file)
        if message.delivery == .pending {
            hasMediaTransfers = true
            // (A photo's last part is the server's work.)
            return MediaTransfer(shown: "fetching", status: .sending, part: state.progress * (isPhoto ? 0.85 : 1), size: state.size)
        }
        if state.isLocal || (!loadsFromServer && !showsWaitingFiles && !state.isDownloading) { return nil }
        let streams = message.contentType == "messageVideo" && video?.bool("supports_streaming") == true
            && account.store.chats[message.chatId]?.raw.object("type")?.type != "chatTypeSecret"
        if state.isDownloading {
            hasMediaTransfers = true
            return MediaTransfer(shown: streams ? "play" : "fetching", status: .loading, part: state.progress, size: state.size, streams: streams)
        }
        return isPhoto ? nil : MediaTransfer(shown: streams ? "play" : "remote", status: .remote, part: 0, size: state.size, streams: streams)
    }

    /// Whether a click on this video's picture loads it, or stops that, rather than opening it: one that cannot be watched
    /// before it is whole.
    public func waitsForFile(_ message: HistoryMessage) -> Bool {
        message.photo == nil && ["remote", "fetching"].contains(mediaTransfer(message)?.shown)
    }

    /// ChatLoomDrawnVisualVideo.accessory and accessoryText: the label at the top left of a video that is not here: its length
    /// and size, or how much has come, beside a download button or a ring; `compact` in albums, GIFs and small pictures.
    func accessory(_ message: HistoryMessage, _ transfer: MediaTransfer, seconds: Int, frame: CGRect, index: Int, compact: Bool) -> (cell: Value, parts: [Value]) {
        let room = frame.width - 10, length = Self.duration(seconds), whole = Self.prettySized(Int(transfer.size))
        var lines: [String]
        if transfer.status == .remote {
            lines = [length] + (transfer.streams && frame.width == room + 10 && alone(message) && room > 100 ? [whole] : [])
        } else {
            let percent = room < 150 || transfer.size == 0
            let size = percent ? "\(Int(transfer.part * 100))%" : Self.prettySized(Int(Double(transfer.size) * transfer.part), decimal: true) + " / " + whole
            lines = (transfer.streams && transfer.status == .loading && alone(message) && room > 150 ? [length] : []) + [size]
        }
        let tall = transfer.streams && !compact
        if !tall { lines = [lines.joined(separator: ", ")] }
        let icon: String? = !transfer.streams ? nil : transfer.status == .remote ? (compact ? "icon.videoDownloadCompact" : "icon.videoDownload")
            : compact ? "icon.videoCancelCompact" : nil
        let ring = transfer.streams && !compact && transfer.status == .loading
        let controls = icon != nil || ring, control: CGFloat = compact ? 10 : 28, lead: CGFloat = 6 + (controls ? control + 6 : 0)
        // Figures of one width, so that the label keeps its size while they run.
        let font = LoomShapedFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let texts = lines.enumerated().map { n, line in self.texts.shape("vva\(message.chatId):\(message.id):\(index):\(n)", [TextPiece(line, font, .white)], maxWidth: max(20, room - lead - 6)) }
        let textHeight = texts.reduce(0) { $0 + $1.size.height }
        let w = min(room, lead + (texts.map(\.size.width).max() ?? 0) + 6), h = controls && !compact ? 36 : textHeight + 6
        var y = ((h - textHeight) / 2).rounded(), parts: [Value] = []
        for (n, text) in texts.enumerated() {
            parts.append(.record(["k": .string("acc\(message.id):\(index):\(n)"), "s": text.spans, "x": .num(frame.minX + 8 + lead), "y": .num(frame.minY + 8 + y), "f": .record([:]), "immediate": .bool(true)]))
            y += text.size.height
        }
        var cell: [String: Value] = ["x": .num(8), "y": .num(8), "w": .num(w), "h": .num(h), "r": .num(transfer.streams ? 8 : h / 2), "c": .string("#00000099"),
                                     "blur": .bool(false), "bf": .bool(false), "ring": .bool(ring), "digits": .list([])]
        if ring { cell["rx"] = .num(6); cell["ry"] = .num(((h - 24) / 2).rounded()); cell["rp"] = .num(transfer.part) }
        if let icon {
            let side: CGFloat = icon == "icon.videoDownload" ? 28 : 10, width: CGFloat = icon == "icon.videoDownloadCompact" ? 9 : side
            let box = CGRect(x: 6, y: ((h - control) / 2).rounded(), width: control, height: control)
            cell["di"] = .string(icon); cell["dw"] = .num(width); cell["dh"] = .num(side)
            cell["dx"] = .num(box.midX - width / 2); cell["dy"] = .num(box.midY - side / 2)
        }
        if controls {
            // The button loads the video, or stops that; the rest of the picture opens it.
            pendingHits.append(HistoryHit(rect: CGRect(x: frame.minX + 8, y: frame.minY + 8, width: w, height: h), target: "file:\(message.chatId):\(message.id):button"))
        }
        return (.record(LoomRecord(cell)), parts)
    }

    private func alone(_ message: HistoryMessage) -> Bool { message.albumId == nil }

    /// Where a row draws the icon of the reaction `key`, when the user has put it, and the chip's id.
    func reactionIcon(_ key: String, message: Int64) -> (row: Int, id: String, frame: CGRect, alone: Bool)? {
        for row in rows(forMessage: message) {
            guard case let .record(fields)? = presentations[row], case let .list(chips)? = fields["reactions"] else { continue }
            for case let .record(chip) in chips {
                guard let id = chip["id"]?.asString, let colon = id.firstIndex(of: ":"), id[id.index(after: colon)...] == key, chip["selected"] == .bool(true),
                      let x = chip["x"]?.asDouble, let y = chip["y"]?.asDouble, let ix = chip["ix"]?.asDouble, let iy = chip["iy"]?.asDouble, let side = chip["iw"]?.asDouble else { continue }
                return (row, id, CGRect(x: x + ix, y: y + iy, width: side, height: side), (chip["avatars"]?.asList?.count ?? 0) <= 1 && (chip["text"]?.asString ?? "").isEmpty)
            }
        }
        return nil
    }

    /// Where a row draws its reaction chip `index`, in the row's coordinates.
    public func reactionFrame(row key: Int, index: Int) -> CGRect? {
        guard case let .record(fields)? = presentations[key], case let .list(chips)? = fields["reactions"], chips.indices.contains(index),
              case let .record(chip) = chips[index], let x = chip["x"]?.asDouble, let y = chip["y"]?.asDouble,
              let w = chip["w"]?.asDouble, let h = chip["h"]?.asDouble else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
