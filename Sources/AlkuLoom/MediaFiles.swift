import Foundation
import AlkuCore
import AlkuTheme
import LoomCore
import LoomUI
import LoomUICore
import LoomLinux
import TDClient

/// What the file rows keep between layouts: downloaded thumbnail paths, minithumbnails and drawn images.
private final class FileMediaCache {
    var thumbPaths: [Int64: String] = [:]
    /// Documents downloaded since their message was read.
    var filePaths: [Int64: String] = [:]
    var requested: Set<Int64> = []
    var minithumbnails: [String: String] = [:]
    var images: [String: LoomCGImage] = [:]
}

private let fileMediaCache = FileMediaCache()

/// Voice messages, music and files (documents), drawn by the Mac's `AudioRow` (chat.history.drawn.audio.loom) as
/// `ChatLoomDrawnAudio` fills it: kind "voice" (ChatCompactAttachmentItem with a voice), "music"
/// (ChatCompactMediaAudioItem) and "file" (ChatCompactAttachmentItem with a file). The records here are the resting
/// state (`ChatLoomDrawnAudioLive.initial`); VoicePlayback and HistoryFiles give the live ones.
extension ChatHistoryLibrary {
    // ChatLoomDrawnAudio / ChatCompactRowGeometry constants.
    private static let audioLeftInset: CGFloat = 50
    private static let thumbLeftInset: CGFloat = 80
    private static let waveformHeight: CGFloat = 20
    private static let thumbSize: CGFloat = 70

    static let fileTypes: Set<String> = ["messageVoiceNote", "messageAudio", "messageDocument"]

    private struct Kind {
        var kind: String
        var contentWidth: CGFloat
        var rowHeight: CGFloat
        /// Whether the time needs a line of its own under the content.
        var dateBelow: Bool
        var fields: [String: Value]
        /// Texts drawn by the row itself (`b.texts`), positioned relative to the content's origin.
        var texts: [(key: String, shaped: HostTexts.Shaped, x: CGFloat, y: CGFloat)]
    }

    func fileMediaRow(_ message: HistoryMessage, _ context: MediaRowContext) -> (CGFloat, Value)? {
        // A round message comes here with its text shown (Transcription/).
        guard Self.fileTypes.contains(message.contentType) || message.contentType == "messageVideoNote", message.content != nil else { return nil }
        let incoming = message.isIncoming, listed = message.listed == true
        let avatarInset: CGFloat = context.group && incoming ? avatarRoom : 0
        let stamp = bubbleStamp(message), right = stamp.right
        // ChatCompactCardGeometry.blockWidth: ChatCompactRowGeometry.blockWidth less the avatar.
        let available = listed ? max(64, min(800, width) - listX - right.width - 44)
            : max(64, min(width - avatarInset - (incoming ? 0 : topicRoom) - 13 - 28 - (20 + 10 + 6) - 20 - (shareMessage != nil ? Self.shareRoom : 0), 450))

        // One file, or an album's files (GroupedLayout .files) under each other, 8 apart, each with its caption.
        struct Slot {
            var message: HistoryMessage
            var kind: Kind
            var hits: [(rect: CGRect, target: String)]
            var caption: HostTexts.Shaped?
            var y: CGFloat = 0
        }
        var slots: [Slot] = []
        for item in context.album.count > 1 ? context.album : [message] {
            guard let raw = item.content else { continue }
            kindHits = []
            let kind: Kind?
            switch item.contentType {
            case "messageVoiceNote", "messageVideoNote": kind = voiceKind(item, raw, incoming: incoming, available: available, rightWidth: right.width)
            case "messageAudio": kind = musicKind(item, raw, incoming: incoming, available: available, rightWidth: right.width)
            default: kind = fileKind(item, raw, incoming: incoming, available: available, rightWidth: right.width)
            }
            if let kind { slots.append(Slot(message: item, kind: kind, hits: kindHits)) }
        }
        kindHits = []
        guard !slots.isEmpty else { return nil }

        // A sender's name over the first message of a series in a group, and "Forwarded from".
        let header = rowHeader(message, showsName: context.showsName, media: true, mergedAbove: context.neighbors.mergedAbove, maxWidth: available)
        let nameWidth = header?.width ?? 0, titleWidth = max(header?.forwardWidth ?? 0, (header?.nameWidth ?? 0) - 8)
        // ChatCompactAttachmentItem.measure: the header (name) is followed by defaultContentInnerInset.
        let nameHeight = header.map { $0.height + (listed && $0.name != nil ? 2 : 0) } ?? 0
        // A reply stands between them, as over a text.
        let reply = replyBlock(message, incoming: incoming, maxWidth: max(200, min(available, 320)))
        let headerHeight = nameHeight + (reply == nil ? 0 : Reply.contentInset)
            + (listed ? (reply != nil && header?.name != nil ? 5 : 0) : reply != nil || header != nil ? 7 : 0)

        // A caption under the content (ChatCompactCaption), as wide as the block for files.
        var contentWidth = slots.map(\.kind.contentWidth).max() ?? 0
        var bubbleWidth: CGFloat?
        var rowHeight: CGFloat = 0
        var dateBelow = slots[slots.count - 1].kind.dateBelow
        for index in slots.indices {
            let slot = slots[index], last = index == slots.count - 1
            slots[index].y = rowHeight
            rowHeight += slot.kind.rowHeight
            if !slot.message.caption.isEmpty {
                let textColor = palette[incoming ? "textBubble_incoming" : "textBubble_outgoing"]
                let isFile = slot.kind.kind == "file"
                let captionWidth = listed ? max(1, contentWidth - 7) : isFile || slots.count > 1 ? max(contentWidth, available - 28) : max(1, contentWidth - 28 - 7)
                let styled = messageText(slot.message, incoming: incoming, font: bodyFont)
                let pieces = styled.pieces(slot.message.caption, entities: MessageText.entities(slot.message, shown: slot.message.caption),
                                           revealed: revealedSpoilers.contains("\(slot.message.chatId):\(slot.message.id)"))
                let shaped = texts.shape("fc\(slot.message.chatId):\(slot.message.id)", pieces.isEmpty ? [TextPiece(slot.message.caption, bodyFont, textColor)] : pieces,
                                         maxWidth: max(40, captionWidth))
                if isFile || slots.count > 1 { contentWidth = min(available, max(contentWidth, shaped.size.width)) }
                if last {
                    if MessageText.endsRightToLeft(slot.message.caption) {
                        dateBelow = true
                    } else if shaped.single {
                        dateBelow = 13 + avatarInset + shaped.lastLine + right.width + 10 > available
                    } else {
                        dateBelow = max(contentWidth, titleWidth) < shaped.lastLine + right.width + 10
                    }
                    if shaped.single, !dateBelow { bubbleWidth = max(contentWidth, shaped.lastLine + right.width + 10) + 28 }
                }
                slots[index].caption = shaped
                rowHeight += 7 + shaped.size.height
            }
            if !last { rowHeight += 8 }
        }

        // Reactions under it, the time beside their last row when it fits.
        var reacted = message
        if message.reactions.isEmpty, let other = slots.first(where: { !$0.message.reactions.isEmpty }) { reacted = other.message }
        let voice = slots.count == 1 && slots[0].kind.kind == "voice" && !listed
        let chips = reactionChips(reacted, incoming: incoming, maxWidth: voice ? min(available, 200) : available)
        let chipsTop = rowHeight + 7
        if let chips {
            rowHeight = chipsTop + chips.height
            let dated = chips.lastLine + right.width + 10
            dateBelow = chips.oneLine ? 13 + avatarInset + dated > (voice ? min(available, 200) : available) : max(contentWidth, titleWidth) < dated
            bubbleWidth = max(chips.width, !dateBelow && chips.oneLine ? max(contentWidth, dated) : contentWidth) + 28
        }

        let top: CGFloat = listed ? 6 : 10
        let height = rowHeight + 2 * top + headerHeight + (dateBelow && !listed ? 16 : 0)
        var bw = bubbleWidth ?? contentWidth + 28
        bw = max(bw, nameWidth + 28, (reply?.width ?? 0) + 28)
        let bubble = CGRect(x: listed ? listX : incoming ? 13 + avatarInset : width - bw - 13, y: 2, width: bw, height: height - 4)
        let content = CGRect(x: listed ? listX : bubble.minX + 11 + (incoming ? 6 : 0), y: top + headerHeight, width: contentWidth, height: rowHeight)
        let stampX = listed ? width - right.width - 12 : bubble.maxX - right.width - 11 - (incoming ? 0 : 6)
        let stampY = listed ? top : bubble.maxY - 16 - 6

        var placed: [Value] = []
        func place(_ key: String, _ shaped: HostTexts.Shaped, _ x: CGFloat, _ y: CGFloat) {
            placed.append(.record(["k": .string(key), "s": shaped.spans, "x": .num(x), "y": .num(y), "f": .null]))
        }
        if let header { placed += placeHeader(header, message, x: content.minX, top: top, right: listed ? nil : bubble.maxX - 11) }
        for (index, slot) in slots.enumerated() {
            let x = content.minX, y = content.minY + slot.y, suffix = index == 0 ? "" : "\(index)"
            for hit in slot.hits { pendingHits.append(HistoryHit(rect: hit.rect.offsetBy(dx: x, dy: y), target: hit.target)) }
            for text in slot.kind.texts { place(text.key + suffix, text.shaped, x + text.x, y + text.y) }
            if let caption = slot.caption {
                let top = y + slot.kind.rowHeight + 7
                place("t" + suffix, caption, x, top)
                var own = slot.message
                own.text = own.caption
                selectable(caption, of: own, at: CGPoint(x: x, y: top))
                pendingHits += caption.links.map {
                    HistoryHit(rect: $0.rect.offsetBy(dx: x, dy: top), target: Self.textTarget($0.target, slot.message))
                }
            }
        }
        let stamped = placeStamp(stamp, CGPoint(x: stampX, y: stampY))
        placed += stamped.parts
        let marks = stamped.marks

        let key = "\(message.chatId):\(message.id)"
        func fields(_ slot: Slot) -> [String: Value] {
            var audio = slot.kind.fields
            audio["kind"] = .string(slot.kind.kind)
            audio["id"] = .string("\(slot.message.chatId):\(slot.message.id)"); audio["g"] = .string("files:\(key)")
            audio["cx"] = .num(content.minX); audio["cy"] = .num(content.minY + slot.y)
            audio["cw"] = .num(content.width); audio["ch"] = .num(slot.kind.rowHeight)
            audio["bg"] = .string(palette[incoming ? "fileActivityBackgroundBubble_incoming" : "fileActivityBackgroundBubble_outgoing"].hex)
            audio["fg"] = .string(palette[incoming ? "fileActivityForegroundBubble_incoming" : "fileActivityForegroundBubble_outgoing"].hex)
            // ChatMediaPresentation.blendingMode cuts the glyph out of the circle in outgoing bubbles; the Linux
            // RadialProgress leaves such a glyph blank, so it is drawn in fileActivityForegroundBubble_outgoing instead,
            // which is the bubble's own colour.
            audio["cut"] = .bool(false)
            return audio
        }
        let audio: [String: Value] = slots.count == 1 ? fields(slots[0])
            : ["kind": .string("group"), "id": .string(key), "g": .string("files:\(key)"), "slots": .list(slots.map { .record(LoomRecord(fields($0))) })]

        var record: [String: Value] = [
            "audio": .record(LoomRecord(audio)),
            // (The document does not read these: the share button, the comments and the pointer do.)
            "x": .num(bubble.minX), "y": .num(bubble.minY), "w": .num(bubble.width), "h": .num(bubble.height),
            "bubble": listed ? .null : bubbleBackdrop(bubble, incoming: incoming, neighbors: context.neighbors),
            "boxes": .list([]), "texts": .list(placed), "marks": .list(marks), "media": .list([]),
            "dim": .bool(message.isDimmed),
        ]
        if let reply {
            record["reply"] = placeReply(reply, message, CGRect(x: content.minX, y: Reply.top(headerHeight: nameHeight) - (listed ? 4 : 0), width: bubble.width - 28, height: Reply.height))
        }
        if let chips { record["reactions"] = .list(chips.records(x: content.minX, y: content.minY + chipsTop)) }
        if context.showsAvatar {
            let image = senderAvatar(message)
            record["chrome"] = .record([
                "sx": .num(0),
                "av": .list([.record(["n": .string(image), "p": .num(Double(message.senderId)), "x": .num(avatarX), "y": .num(listed ? 6 : ceil(height) - 36),
                                      "w": .num(36), "h": .num(36), "bw": .num(0), "bc": .null])]),
            ])
        }
        return (height, .record(record))
    }

    // MARK: - Voice

    /// ChatCompactAttachmentItem.measure for a voice: 200 wide at most, the waveform 50 in, the duration under it.
    private func voiceKind(_ message: HistoryMessage, _ content: TDObject, incoming: Bool, available: CGFloat, rightWidth: CGFloat) -> Kind? {
        guard let note = content.object("voice_note") ?? content.object("video_note") else { return nil }
        let transcribed = transcriptions?.state(message, content: content), reserve = transcribed == nil ? 0 : Self.transcribeReserve
        let gray = palette[incoming ? "grayTextBubble_incoming" : "grayTextBubble_outgoing"]
        let block = min(max(64, available), 200)
        let contentWidth = max(reserve + 51, block)
        let duration = texts.shape("fd\(message.chatId):\(message.id)", [TextPiece(Self.duration(Int(note.int("duration") ?? 0)), bodyFont, gray)],
                                   maxWidth: max(20, block - 50))
        var dateBelow = duration.size.width + 50 + rightWidth + 10 > contentWidth
        let waveWidth = contentWidth - Self.audioLeftInset - reserve
        let center: CGFloat = 20
        let wave = CGRect(x: Self.audioLeftInset, y: center - Self.waveformHeight - 2, width: waveWidth, height: Self.waveformHeight)
        let samples = Self.waveformSamples(content.object("voice_note") == nil ? Self.roundTranscriptionWaveform : note.string("waveform"))
        let listened = content.bool("is_listened") || content.bool("is_viewed")
        // grayText at 0.4 behind, waveformForeground over it (ChatLoomDrawnAudio.addVoice).
        let back = gray.withAlpha(gray.a * 0.4)
        let front = palette[incoming ? "waveformForegroundBubble_incoming" : "waveformForegroundBubble_outgoing"]
        let encoded = samples.map { String(format: "%02x", $0) }.joined()
        func waveName(_ color: RGBA) -> String { "media:files:wave:\(Int(wave.width))x\(Int(wave.height)):\(color.hex):\(encoded)" }
        var fields: [String: Value] = [
            "wx": .num(wave.minX), "wy": .num(wave.minY), "ww": .num(wave.width), "wh": .num(wave.height),
            "wb": .string(waveName(back)), "wf": .string(waveName(front)),
            "dx": .num(Self.audioLeftInset), "dy": .num(center + 2), "du": duration.spans, "dw": .num(duration.size.width),
            "gc": .string(gray.hex),
            "uc": .string(palette[incoming ? "fileActivityBackgroundBubble_incoming" : "fileActivityBackgroundBubble_outgoing"].hex),
            // ChatLoomDrawnAudioLive.initial for a voice at rest: the play glyph, the whole waveform in the
            // foreground while it is not listened to.
            "l": .record([
                "st": .string("icon"), "p": .num(0), "ic": .string(incoming ? "icon.audioPlayIn" : "icon.audioPlayOut"), "io": .num(1),
                "cur": .bool(!listened), "w": .num(wave.width),
            ]),
        ]
        if !listened, incoming {
            fields["ux"] = .num(Self.audioLeftInset + duration.size.width + 3)
            fields["uy"] = .num(wave.maxY + 10)
        }
        if message.isOnce, message.delivery == .sent, case let .record(rest)? = fields["l"] {
            var live = Dictionary(uniqueKeysWithValues: rest.map { ($0.key, $0.value) })
            live["badge"] = .bool(true)
            live["bi"] = .string("media:visual:once:" + palette[incoming ? "fileActivityForegroundBubble_incoming" : "fileActivityForegroundBubble_outgoing"].hex
                + ":" + palette[incoming ? "fileActivityBackgroundBubble_incoming" : "fileActivityBackgroundBubble_outgoing"].hex)
            fields["l"] = .record(LoomRecord(live))
        }
        if let id = (note.object("voice") ?? note.object("video"))?.int("id") { transferFiles.insert(id) }
        var rowHeight: CGFloat = 40, extra: [(key: String, shaped: HostTexts.Shaped, x: CGFloat, y: CGFloat)] = []
        if let transcribed {
            let more = transcription(message, transcribed, incoming: incoming, waveMaxX: wave.maxX, width: contentWidth)
            fields.merge(more.fields) { _, new in new }
            if let text = more.text {
                extra = [("tr", text, 0, 45)]
                rowHeight += more.height + 5
                dateBelow = true
            }
        }
        return Kind(kind: "voice", contentWidth: contentWidth, rowHeight: rowHeight, dateBelow: dateBelow, fields: fields, texts: extra)
    }

    /// TDLib's `voice_note.waveform`: 5-bit samples packed little-endian into bytes (base64 in JSON), as
    /// `AudioWaveform(bitstream:bitsPerSample: 5)` unpacks them.
    static func waveformSamples(_ base64: String?) -> [UInt8] {
        guard let base64, let data = Data(base64Encoded: base64), !data.isEmpty, data.count <= 1024 * 1024 else { return [] }
        let bytes = [UInt8](data)
        let count = bytes.count * 8 / 5
        var result = [UInt8](repeating: 0, count: count)
        for index in 0..<count {
            let bit = index * 5, byte = bit / 8, shift = bit % 8
            var value = UInt16(bytes[byte]) >> shift
            if shift > 3, byte + 1 < bytes.count { value |= UInt16(bytes[byte + 1]) << (8 - shift) }
            result[index] = UInt8(value & 31)
        }
        return result
    }

    /// ChatLoomDrawnAudioImages.drawWaveform: 2-point bars 2 apart, rounded ends, at most 12 high, on the bottom
    /// edge; a flat line when there is no waveform.
    private func waveformImage(width: Int, height: Int, color: RGBA, samples: [UInt8]) -> LoomCGImage? {
        let s = max(1, scale)
        let pw = width * s, ph = height * s
        guard pw > 0, ph > 0 else { return nil }
        var alpha = [Double](repeating: 0, count: pw * ph)
        // Coverage of rounded rectangles, sampled 4×4 per pixel.
        func fill(_ rect: CGRect, radius: CGFloat) {
            let x0 = max(0, Int(floor(rect.minX * CGFloat(s)))), x1 = min(pw, Int(ceil(rect.maxX * CGFloat(s))))
            let y0 = max(0, Int(floor(rect.minY * CGFloat(s)))), y1 = min(ph, Int(ceil(rect.maxY * CGFloat(s))))
            guard x0 < x1, y0 < y1 else { return }
            for py in y0..<y1 {
                for px in x0..<x1 {
                    var hits = 0
                    for sy in 0..<4 {
                        for sx in 0..<4 {
                            let x = (CGFloat(px) + (CGFloat(sx) + 0.5) / 4) / CGFloat(s)
                            let y = (CGFloat(py) + (CGFloat(sy) + 0.5) / 4) / CGFloat(s)
                            guard rect.contains(CGPoint(x: x, y: y)) else { continue }
                            let cx = min(max(x, rect.minX + radius), rect.maxX - radius)
                            let cy = min(max(y, rect.minY + radius), rect.maxY - radius)
                            if (x - cx) * (x - cx) + (y - cy) * (y - cy) <= radius * radius { hits += 1 }
                        }
                    }
                    let i = py * pw + px
                    alpha[i] = max(alpha[i], Double(hits) / 16)
                }
            }
        }
        let sampleWidth: CGFloat = 2, distance: CGFloat = 2
        let size = CGSize(width: width, height: height)
        if samples.isEmpty {
            fill(CGRect(x: 0, y: size.height - sampleWidth, width: size.width, height: sampleWidth), radius: 1)
        } else {
            let count = Int(floor(size.width / (sampleWidth + distance)))
            guard count > 0 else { return nil }
            var peaks = [UInt8](repeating: 0, count: count)
            var maximum: UInt8 = 0
            for (index, sample) in samples.enumerated() {
                maximum = max(maximum, sample)
                let bucket = index * count / samples.count
                peaks[bucket] = max(peaks[bucket], sample)
            }
            let peakHeight: CGFloat = 12
            for i in 0..<count {
                let offset = CGFloat(i) * (sampleWidth + distance)
                let sampleHeight = min(peakHeight, CGFloat(peaks[i]) * peakHeight / max(1, CGFloat(maximum)))
                let adjusted = sampleHeight - sampleWidth * 1.5
                if adjusted <= sampleWidth {
                    fill(CGRect(x: offset, y: size.height - sampleWidth, width: sampleWidth, height: sampleWidth), radius: 1)
                } else {
                    fill(CGRect(x: offset, y: size.height - adjusted - 1, width: sampleWidth, height: adjusted + 1), radius: 1)
                }
            }
        }
        var pixels = [UInt8](repeating: 0, count: pw * ph * 4)
        for i in 0..<(pw * ph) where alpha[i] > 0 {
            let a = alpha[i] * color.a
            pixels[i * 4] = UInt8((color.b * a * 255).rounded())
            pixels[i * 4 + 1] = UInt8((color.g * a * 255).rounded())
            pixels[i * 4 + 2] = UInt8((color.r * a * 255).rounded())
            pixels[i * 4 + 3] = UInt8((a * 255).rounded())
        }
        return LoomCGImage.bgra(pixels, width: pw, height: ph)
    }

    // MARK: - Music

    /// ChatCompactMediaAudioItem.measure: "Title - Performer" in 14 medium over the duration in 14, 50 in, beside
    /// the album placeholder (icons.chatMusicPlaceholder).
    private func musicKind(_ message: HistoryMessage, _ content: TDObject, incoming: Bool, available: CGFloat, rightWidth: CGFloat) -> Kind? {
        guard let audio = content.object("audio") else { return nil }
        if let id = audio.object("audio")?.int("id") { transferFiles.insert(id) }
        let text = palette[incoming ? "textBubble_incoming" : "textBubble_outgoing"]
        let gray = palette[incoming ? "grayTextBubble_incoming" : "grayTextBubble_outgoing"]
        let titleFont = LoomShapedFont.systemFont(ofSize: 14, weight: .medium)
        let durationFont = LoomShapedFont.systemFont(ofSize: 14)
        let labelWidth = max(51, min(320, available - 80))
        let title = audio.string("title") ?? "", performer = audio.string("performer") ?? ""
        let fileName = audio.string("file_name") ?? ""
        let label = title.isEmpty && performer.isEmpty ? fileName : title + " - " + performer
        let name = texts.shape("fm\(message.chatId):\(message.id)", [TextPiece(Self.oneLine(label, titleFont, labelWidth), titleFont, text)], maxWidth: labelWidth + 1)
        let duration = texts.shape("fd\(message.chatId):\(message.id)", [TextPiece(Self.duration(Int(audio.int("duration") ?? 0)), durationFont, gray)],
                                   maxWidth: labelWidth + 1)
        let contentWidth = max(name.size.width, duration.size.width) + 50
        let dateBelow = duration.size.width + 50 + rightWidth + 10 > contentWidth
        let center: CGFloat = 20
        let fields: [String: Value] = [
            "ph": .string("icon.musicPlaceholder"), "cover": .null,
            "nx": .num(Self.audioLeftInset), "ny": .num(center - name.size.height - 2),
            "dx": .num(Self.audioLeftInset), "dy": .num(center + 2),
            "mn": name.spans, "du": duration.spans,
            "bd": .list((0..<4).map { .num(0.25 + 0.25 * Double(($0 * 377 + Int(message.id % 1000)) % 1000) / 1000) }),
            "bc": .string(RGBA(0, 0, 0, 0.5).hex),
            "l": .record([:]),
        ]
        return Kind(kind: "music", contentWidth: contentWidth, rowHeight: 40, dateBelow: dateBelow, fields: fields, texts: [])
    }

    // MARK: - Files

    /// ChatCompactAttachmentItem.measure for a file: the name in 13 medium (cut in the middle), "size - Download" (or
    /// "Show in Finder" once it is here, "Show in Folder" on Linux) under it, 50 in beside the file glyph, or 80 in beside a 70-point thumbnail.
    private func fileKind(_ message: HistoryMessage, _ content: TDObject, incoming: Bool, available: CGFloat, rightWidth: CGFloat) -> Kind? {
        guard let document = content.object("document") else { return nil }
        let text = palette[incoming ? "textBubble_incoming" : "textBubble_outgoing"]
        let gray = palette[incoming ? "grayTextBubble_incoming" : "grayTextBubble_outgoing"]
        let link = incoming ? palette["linkBubble_incoming"] : gray
        let file = document.object("document")
        if let id = file?.int("id") { transferFiles.insert(id) }
        let state = account.files.state(file)
        let isLocal = state.isLocal || loadedByItself(file, size: state.size, message)
        let size = state.size
        let thumb = thumbnailName(document, message: message)
        let hasThumb = thumb != nil
        let left = hasThumb ? Self.thumbLeftInset : Self.audioLeftInset
        let labelWidth = max(20, available - left)

        let medium = LoomShapedFont.systemFont(ofSize: 13, weight: .medium)
        let fileName = document.string("file_name").flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown.file"
        let name = texts.shape("fn\(message.chatId):\(message.id):name", [TextPiece(Self.middleLine(fileName, medium, labelWidth), medium, text)], maxWidth: labelWidth + 1)
        let sizeText = Self.prettySized(Int(size))
        func label(_ key: String, _ action: String) -> HostTexts.Shaped {
            texts.shape("f\(key)\(message.chatId):\(message.id)", [TextPiece(sizeText, bodyFont, gray), TextPiece(" - ", bodyFont, gray), TextPiece(action, medium, link)],
                        maxWidth: labelWidth + 1)
        }
        let download = label("dl", strings("Messages.File.State.Remote"))
        let finder = label("ff", strings("Linux.File.State.Local", fallback: strings.language == "ru" ? "Показать в папке" : "Show in Folder"))
        let uploading = ChatPaneLibrary.width(strings("Messages.File.State.FetchingOut_2").replacingOccurrences(of: "%@", with: "100"), bodyFont)
        let downloading = ChatPaneLibrary.width(Self.prettySized(Int(size), decimal: true) + " / " + sizeText, bodyFont)
        let statusWidth = max(uploading, downloading, finder.size.width) + left
        let contentWidth = min(available, max(statusWidth, name.size.width + left, download.size.width + left))
        let dateBelow = !hasThumb && contentWidth < statusWidth + rightWidth + 10

        let rowHeight: CGFloat = hasThumb ? Self.thumbSize : 40
        let center = floor(rowHeight / 2)
        let nameY = hasThumb ? center - name.size.height - 2 : 1
        let action = CGPoint(x: left, y: hasThumb ? center + 2 : 20)
        var fields: [String: Value] = [
            "thumb": .bool(hasThumb), "top": .num(0), "ts": .string(thumb ?? ""),
            // The Mac draws the name into an image; here it is a host text (see texts below).
            "nm": .string(""), "nx": .num(left), "ny": .num(nameY), "nw": .num(0), "nh": .num(0),
            "ax": .num(action.x), "ay": .num(action.y), "fd": download.spans, "ff": finder.spans,
            "gc": .string(gray.hex), "tbg": .string(RGBA(0, 0, 0, 0.6).hex), "tfg": .string(RGBA.white.hex),
        ]
        fields["l"] = fileLive(message, group: nil) ?? .record([:])
        // The circle or the thumbnail, and the words under the name (HistoryFiles.tap).
        let target = "file:\(message.chatId):\(message.id):"
        kindHits = [(CGRect(x: 0, y: 0, width: hasThumb ? Self.thumbSize : 40, height: hasThumb ? Self.thumbSize : 40), target + (hasThumb && isLocal ? "thumb" : "button"))]
        if !state.isActive, message.delivery != .pending {
            let words = isLocal ? finder : download
            kindHits.append((CGRect(x: action.x, y: action.y, width: words.size.width, height: words.size.height), target + (isLocal ? "folder" : "download")))
        }
        return Kind(kind: "file", contentWidth: contentWidth, rowHeight: rowHeight, dateBelow: dateBelow, fields: fields,
                    texts: [(key: "nm", shaped: name, x: left, y: nameY)])
    }

    /// Fetches a document that the automatic download rules allow; true once it is here.
    private func loadedByItself(_ file: TDObject?, size: Int64, _ message: HistoryMessage) -> Bool {
        guard let id = file?.int("id") else { return false }
        if fileMediaCache.filePaths[id] != nil { return true }
        guard loadsFromServer, Lockdown.rule(.riskyFiles) == .allow || !Lockdown.isRisky(message), AutoDownload.allows(.file, size: size, in: openChat), fileMediaCache.requested.insert(id).inserted else { return false }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 1, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] result in
            guard let self, let local = result.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return }
            fileMediaCache.filePaths[id] = path
            self.setNeedsUpdate()
        }
        return false
    }

    /// The document's preview: its downloaded thumbnail, else the minithumbnail TDLib sends inline. Downloading a
    /// thumbnail is a read and marks nothing seen.
    private func thumbnailName(_ document: TDObject, message: HistoryMessage) -> String? {
        if Lockdown.waits(message, account.store) { return nil }
        if let file = document.object("thumbnail")?.object("file"), let id = file.int("id") {
            let local = file.object("local")
            if local?.bool("is_downloading_completed") == true, let path = local?.string("path") {
                return path == "demo" ? "media:files:thumb:demo" : "media:files:thumb:" + path
            }
            if let path = fileMediaCache.thumbPaths[id] { return "media:files:thumb:" + path }
            if loadsFromServer, fileMediaCache.requested.insert(id).inserted {
                account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 1, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] result in
                    guard let self, let local = result.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return }
                    fileMediaCache.thumbPaths[id] = path
                    self.setNeedsUpdate()
                }
            }
        }
        if let mini = document.object("minithumbnail")?.string("data"), !mini.isEmpty {
            let key = "\(message.chatId):\(message.id)"
            fileMediaCache.minithumbnails[key] = mini
            return "media:files:mini:" + key
        }
        return nil
    }

    // MARK: - Formatting


    /// String.prettySized: binary units, one decimal unless whole ("1.2 MB", "512 KB", "8 B").
    /// `decimal`: always with one, so that a running count keeps its width.
    static func prettySized(_ size: Int, decimal: Bool = false) -> String {
        var converted = Double(size)
        var factor = 0
        let tokens = ["B", "KB", "MB", "GB", "TB"]
        while converted >= 1024, factor < tokens.count - 1 { converted /= 1024; factor += 1 }
        if decimal || ceil(converted) - converted != 0 { return String(format: "%.1f %@", converted, tokens[factor]) }
        return String(format: "%.0f %@", converted, tokens[factor])
    }

    /// The text cut in the middle to fit `width` (the Mac truncates file names with `.middle`).
    static func middleLine(_ text: String, _ font: LoomShapedFont, _ width: CGFloat) -> String {
        if ChatPaneLibrary.width(text, font) <= width { return text }
        var chars = Array(text)
        while chars.count > 2 {
            let half = chars.count / 2
            chars.remove(at: half)
            let candidate = String(chars[..<(chars.count / 2)]) + "…" + String(chars[(chars.count / 2)...])
            if ChatPaneLibrary.width(candidate, font) <= width { return candidate }
        }
        return "…"
    }

    // MARK: - Images

    func fileImage(_ name: String) -> LoomCGImage? {
        if let image = fileMediaCache.images[name] { return image }
        var image: LoomCGImage?
        let parts = name.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4 else { return nil }
        let rest = parts[3]
        switch parts[2] {
        case "wave":
            // wave:<w>x<h>:<#rrggbbaa>:<hex samples>
            let fields = rest.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3 else { return nil }
            let dims = fields[0].split(separator: "x").compactMap { Int($0) }
            guard dims.count == 2, let color = RGBA(hexString: fields[1]) else { return nil }
            var samples: [UInt8] = []
            var chars = fields[2].makeIterator()
            while let a = chars.next(), let b = chars.next() { samples.append(UInt8(String([a, b]), radix: 16) ?? 0) }
            image = waveformImage(width: dims[0], height: dims[1], color: color, samples: samples)
        case "thumb":
            if rest == "demo" {
                // Demo mode's invented screenshot: a dark window with a title bar, 140×140.
                let w = 140, h = 140
                var pixels = [UInt8](repeating: 255, count: w * h * 4)
                for y in 0..<h {
                    for x in 0..<w {
                        let i = (y * w + x) * 4
                        let bar = y < 22, sidebar = x < 40
                        let v: (Int, Int, Int) = bar ? (60, 60, 66) : sidebar ? (40, 42, 48) : (28 + y / 8, 30 + y / 8, 36 + x / 10)
                        pixels[i] = UInt8(v.2); pixels[i + 1] = UInt8(v.1); pixels[i + 2] = UInt8(v.0)
                    }
                }
                image = LoomCGImage.bgra(pixels, width: w, height: h)
            } else if let data = FileManager.default.contents(atPath: rest), let decoded = ImageCodec.decode([UInt8](data)) {
                image = LoomCGImage.bgra(decoded.bgra, width: decoded.width, height: decoded.height)
            }
        case "mini":
            if let base64 = fileMediaCache.minithumbnails[rest], let data = Data(base64Encoded: base64), let decoded = ImageCodec.decode([UInt8](data)) {
                image = LoomCGImage.bgra(decoded.bgra, width: decoded.width, height: decoded.height)
            }
        default:
            return nil
        }
        guard let image else { return nil }
        if fileMediaCache.images.count > 128 { fileMediaCache.images.removeAll() }
        fileMediaCache.images[name] = image
        return image
    }
}

private extension RGBA {
    /// `#rrggbbaa`, as `RGBA.hex` writes it.
    init?(hexString: String) {
        let digits = hexString.hasPrefix("#") ? String(hexString.dropFirst()) : hexString
        guard digits.count == 8, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(Double((value >> 24) & 0xff) / 255, Double((value >> 16) & 0xff) / 255, Double((value >> 8) & 0xff) / 255, Double(value & 0xff) / 255)
    }
}
