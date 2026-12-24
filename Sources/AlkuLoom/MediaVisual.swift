import Foundation
#if canImport(Glibc)
import Glibc
#endif
import AlkuCore
import AlkuTheme
import LoomCore
import LoomUI
import LoomUICore
import LoomLinux
import TDClient

/// Stickers, GIFs (animations), videos and round video messages, drawn still: the picture TDLib gives (the sticker's
/// webp, else the thumbnail, else the blurred minithumbnail) with the Mac's overlays — the play button and the
/// duration plate on videos, "GIF" on animations, the duration pill and ring on round videos.
extension ChatHistoryLibrary {
    func visualMediaRow(_ message: HistoryMessage, _ context: MediaRowContext) -> (CGFloat, Value)? {
        switch message.contentType {
        case "messageSticker", "messageVideoNote", "messageAnimatedEmoji": break
        default: return nil
        }
        guard let content = message.content else { return nil }
        switch content.type {
        case "messageSticker":
            guard let sticker = content.object("sticker") else { return nil }
            return stickerRow(message, sticker, context)
        case "messageVideoNote":
            // With its text shown it is drawn as a voice (MediaFiles.swift).
            guard let note = content.object("video_note"), transcriptions?.isOpen(message) != true else { return nil }
            return roundRow(message, note, context)
        case "messageAnimatedEmoji":
            // An emoji with its animation (animated_emoji.sticker), drawn as a sticker 112 points at most.
            guard let sticker = content.object("animated_emoji")?.object("sticker") else { return nil }
            return stickerRow(message, sticker, context, side: 112)
        default:
            return nil
        }
    }

    func visualImage(_ name: String) -> LoomCGImage? {
        if let image = photoImages[name] { return image }
        var image: LoomCGImage?
        if name == "media:visual:clear" {
            image = LoomCGImage.bgra([0, 0, 0, 0], width: 1, height: 1)
        } else if name == "media:visual:play" {
            image = Self.playGlyph(scale: scale)
        } else if name.hasPrefix("media:visual:once:") {
            let colors = name.dropFirst("media:visual:once:".count).split(separator: ":").compactMap { RGBA(String($0)) }
            image = colors.count == 2 ? Self.onceBadge(colors[0], colors[1], scale: scale) : nil
        } else if name.hasPrefix("media:visual:f:demo:") {
            image = Self.demoPicture(String(name.dropFirst("media:visual:f:demo:".count)))
        } else if name.hasPrefix("media:visual:f:") {
            let path = String(name.dropFirst("media:visual:f:".count))
            guard let data = FileManager.default.contents(atPath: path) else { return nil }
            image = Self.decodePicture([UInt8](data))
        }
        guard let image else { return nil }
        if photoImages.count > 64 { photoImages.removeAll() }
        photoImages[name] = image
        return image
    }

    // MARK: - Animation

    /// A file's local path for playing it in place, downloading it first (a read, low priority) when it is not on
    /// disk and is at most `limit` bytes; nil until it is there.
    /// `rule`: the automatic download rule it falls under; without one, `limit` alone.
    func animationPath(_ file: TDObject?, limit: Int = 10 << 20, rule: AutoDownload.Kind? = nil) -> String? {
        guard let file, let id = file.int("id") else { return nil }
        if let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty { return path }
        if let path = photoPaths[id] { return path }
        let size = Int(file.int("size") ?? file.int("expected_size") ?? 0)
        if let rule {
            guard AutoDownload.allows(rule, size: Int64(size), in: openChat) else {
                // The beginning of a larger video, so that it starts at once.
                if loadsFromServer, AutoDownload.preloads(size: Int64(size), in: openChat), photoRequested.insert(-id).inserted {
                    account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 1, "offset": 0, "limit": AutoDownload.preloadBytes, "synchronous": false]))
                }
                return nil
            }
        }
        guard rule != nil || size <= limit, loadsFromServer, photoRequested.insert(id).inserted else { return nil }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 1, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let self, let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return }
            self.photoPaths[id] = path
            self.setNeedsUpdate()
        }
        return nil
    }

    /// Demo mode's clips: files under $ALKUGRAM_DEMO_MEDIA named sticker.tgs, sticker.webm, gif.mp4, video.mp4,
    /// round.mp4, when they exist.
    static func demoClip(_ name: String) -> String? {
        guard let folder = ProcessInfo.processInfo.environment["ALKUGRAM_DEMO_MEDIA"] else { return nil }
        let path = folder + "/" + name
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    // MARK: - Pictures

    /// The name of a TDLib file's picture once it is on disk; asks TDLib for it (a read, low priority) otherwise.
    func visualFile(_ file: TDObject?) -> String? {
        guard let file, let id = file.int("id") else { return nil }
        if let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty {
            return "media:visual:f:" + path
        }
        if let path = photoPaths[id] { return "media:visual:f:" + path }
        guard loadsFromServer, photoRequested.insert(id).inserted else { return nil }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 1, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let self, let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return }
            self.photoPaths[id] = path
            self.setNeedsUpdate()
        }
        return nil
    }

    /// The picture for a sticker, video, animation or video note: its `thumbnail` when it is an image format, else
    /// the inline `minithumbnail` (a tiny JPEG), decoded at once.
    public func visualThumbnail(_ media: TDObject, key: String) -> String? {
        if let thumbnail = media.object("thumbnail") {
            switch thumbnail.object("format")?.type {
            case "thumbnailFormatJpeg", "thumbnailFormatPng", "thumbnailFormatWebp", "thumbnailFormatGif":
                if let name = visualFile(thumbnail.object("file")) { return name }
            default: break
            }
        }
        if let mini = media.object("minithumbnail"), let base64 = mini.string("data") {
            let name = "media:visual:m:" + key
            if photoImages[name] != nil { return name }
            guard let data = Data(base64Encoded: base64), let image = Self.decodePicture([UInt8](data)) else { return nil }
            if photoImages.count > 64 { photoImages.removeAll() }
            photoImages[name] = image
            return name
        }
        return nil
    }

    static func decodePicture(_ bytes: [UInt8]) -> LoomCGImage? {
        if bytes.count > 12, bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            guard let (pixels, w, h) = WebP.decode(bytes) else { return nil }
            return LoomCGImage.bgra(pixels, width: w, height: h)
        }
        guard let decoded = ImageCodec.decode(bytes) else { return nil }
        return LoomCGImage.bgra(decoded.bgra, width: decoded.width, height: decoded.height)
    }

    // MARK: - Shared pieces

    func visualAvatar(_ message: HistoryMessage, bottom: CGFloat) -> Value {
        let image = senderAvatar(message), bottom = message.listed == true ? 42 : bottom
        return .record([
            "sx": .num(0),
            "av": .list([.record(["n": .string(image), "p": .num(Double(message.senderId)), "x": .num(avatarX), "y": .num(bottom - 36),
                                  "w": .num(36), "h": .num(36), "bw": .num(0), "bc": .null])]),
        ])
    }

    /// The stamp: "edited" and the time, white, for a pill over media.
    func visualStamp(_ message: HistoryMessage, _ id: String) -> HostTexts.Shaped {
        texts.shape(id, [TextPiece(stampText(message), timeFont, serviceText)], maxWidth: 1000)
    }


    /// The pill colour stickers and round videos put their stamp on (chatServiceItemColor, the date pills').
    var visualPillColor: String { palette.bubbled ? serviceFill.hex : palette["accent"].withAlpha(0.1).hex }

    // MARK: - Stickers

    /// ChatCompactStickerItem: the sticker without a bubble, aspect-fitted into 208 points (112 for animoji), at
    /// least 40, the time in a pill over its bottom right corner. Animated (.tgs) and video (.webm) stickers show
    /// their thumbnail; with no picture yet the sticker's emoji stands in, as big emoji.
    func stickerRow(_ message: HistoryMessage, _ sticker: TDObject, _ context: MediaRowContext, side: CGFloat = 208) -> (CGFloat, Value) {
        let incoming = message.isIncoming
        let avatarInset: CGFloat = context.group && incoming ? avatarRoom : 0
        let available = max(60, width - avatarInset - 13 * 2 - 60)
        let target = min(side, available)
        var w = CGFloat(max(1, sticker.int("width") ?? 512)), h = CGFloat(max(1, sticker.int("height") ?? 512))
        let fit = min(target / w, target / h)
        w = max(40, floor(w * fit)); h = max(40, floor(h * fit))
        let head = listHead(message, showsName: context.showsName)
        let x = head?.origin.x ?? (incoming ? Self.freeInset + avatarInset : width - Self.freeInset - w), y = head?.origin.y ?? 2
        var picture: String?
        let waits = Lockdown.waits(message, account.store)
        if !waits, sticker.object("format")?.type == "stickerFormatWebp" { picture = visualFile(sticker.object("sticker")) }
        if picture == nil, !waits { picture = visualThumbnail(sticker, key: "\(message.chatId):\(message.id)") }
        // Animated (.tgs) and video (.webm) stickers loop in place over their first frame.
        var animation: String?
        if !waits, Lockdown.loadsAlone(message, photo: false, account.store) { switch sticker.object("format")?.type {
        case "stickerFormatTgs":
            animation = loadsFromServer ? animationPath(sticker.object("sticker")) : Self.demoClip("sticker.tgs")
        case "stickerFormatWebm":
            animation = loadsFromServer ? animationPath(sticker.object("sticker")) : Self.demoClip("sticker.webm")
        default: break
        } }

        let time = visualStamp(message, "vst\(message.chatId):\(message.id)")
        let stamp = freePill(message, time, right: x + w - 12, y: y + h - 26, hit: head == nil)
        var record: [String: Value] = [
            "sticker": .bool(true), "sx": .num(0), "ax": .num(0),
            "pill": stamp.pill,
            "dim": .bool(message.isDimmed),
        ]
        // A premium sticker's animation points at its effect, which stands on the other side of what others sent.
        let mirrored = incoming && MessageEffects.premium(message) != nil
        if animation != nil || !Lockdown.isEnabled { effects?.shownSticker(message) }
        if let animation {
            // The animation draws its own first frame; a still under its transparent parts would show through.
            record["media"] = .list([.record(["s": .string((mirrored ? "anim:stickerflip:" : "anim:sticker:") + animation), "x": .num(x), "y": .num(y), "w": .num(w), "h": .num(h)])])
        } else if let picture {
            record["still"] = .record(["s": .string(picture), "x": .num(x), "y": .num(y), "w": .num(w), "h": .num(h)])
        } else {
            let emoji = sticker.string("emoji") ?? ""
            let font = LoomShapedFont.systemFont(ofSize: floor(min(w, h) * 0.6))
            let body = texts.shape("vse\(message.chatId):\(message.id)", [TextPiece(emoji, font, palette[incoming ? "textBubble_incoming" : "textBubble_outgoing"])], maxWidth: w + 40)
            record["body"] = body.spans
            record["bx"] = .num(x + floor((w - body.size.width) / 2)); record["by"] = .num(y + floor((h - body.size.height) / 2))
        }
        // A click opens the sticker's set (Stickers+Host.swift).
        if waits { pendingHits.append(HistoryHit(rect: CGRect(x: x, y: y, width: w, height: h), target: "reveal:\(message.chatId):\(message.id)")) } else if message.contentType == "messageAnimatedEmoji" {
            if MessageEffects.answersClick(message, account: account) { pendingHits.append(HistoryHit(rect: CGRect(x: x, y: y, width: w, height: h), target: "animoji:\(message.chatId):\(message.id)")) }
        } else if (sticker.int("set_id") ?? 0) != 0 { pendingHits.append(HistoryHit(rect: CGRect(x: x, y: y, width: w, height: h), target: "stickerset:\(message.chatId):\(message.id)")) }
        if context.showsAvatar { record["chrome"] = visualAvatar(message, bottom: y + h) }
        return freeRow(message, head, content: CGRect(x: x, y: y, width: w, height: h), (y + h + 4, .record(record)))
    }

    // MARK: - Round videos

    /// The picture of a video message in the corner of the window (RoundVideoLayer).
    public func roundPlayer(_ message: HistoryMessage) -> String? {
        guard let note = message.content?.object("video_note") else { return nil }
        let key = "\(message.chatId):\(message.id)"
        let clip = loadsFromServer ? account.files.state(note.object("video")).path ?? animationPath(note.object("video"), limit: 0) : Self.demoClip("round.mp4")
        return "round:\(key)|\(clip ?? "")|\(visualThumbnail(note, key: key) ?? "")"
    }

    /// ChatLoomDrawnAudio.addRound: the video in a 280-point circle with a 1.5-point ring in the background's colour, playing
    /// muted under the muted mark; a click plays it with sound, with the played part on the ring and the time counting in the
    /// pill at its bottom left (`VoicePlayback.record`). The document's AudioRound draws all but the message's own time.
    func roundRow(_ message: HistoryMessage, _ note: TDObject, _ context: MediaRowContext) -> (CGFloat, Value) {
        let incoming = message.isIncoming
        let avatarInset: CGFloat = context.group && incoming ? avatarRoom : 0
        let side = min(280, max(120, width - avatarInset - 13 * 2 - 60))
        let head = listHead(message, showsName: context.showsName)
        let x = head?.origin.x ?? (incoming ? Self.freeInset + avatarInset : width - Self.freeInset - side), y = head?.origin.y ?? 2
        let waits = Lockdown.waits(message, account.store), alone = Lockdown.loadsAlone(message, photo: false, account.store)
        let key = "\(message.chatId):\(message.id)", file = note.object("video")
        let picture = waits ? nil : visualThumbnail(note, key: key)
        let clip = waits || !alone || message.isOnce ? nil : loadsFromServer ? animationPath(file, rule: .video) : showsWaitingFiles && message.id > 50_900 ? nil : Self.demoClip("round.mp4")
        if waits { pendingHits.append(HistoryHit(rect: CGRect(x: x, y: y, width: side, height: side), target: "reveal:" + key)) }

        var live: [String: Value] = ["d": .string(Self.duration(Int(note.int("duration") ?? 0))), "mute": .bool(true),
                                     "unread": .bool(message.content?.bool("is_viewed") != true)]
        let state = account.files.state(file)
        if let id = file?.int("id") { transferFiles.insert(id) }
        if message.delivery == .pending || state.isDownloading {
            hasMediaTransfers = true
            live["st"] = .string("fetching"); live["p"] = .num(state.progress)
        } else if !state.isLocal, clip == nil, !waits, loadsFromServer || showsWaitingFiles, message.delivery != .failed {
            live["st"] = .string("remote")
        } else if message.isOnce, message.delivery != .failed {
            live["st"] = .string("play")
        }
        // One that is gone after it was watched is covered, under a "1".
        if message.isOnce, message.delivery == .sent {
            live["badge"] = .bool(true)
            live["bi"] = .string("media:visual:once:\(RGBA(1, 1, 1).hex):\(RGBA(0, 0, 0, 0.6).hex)")
        }
        // The transcribe button at the bottom, left of an outgoing one, right of an incoming.
        let transcribed = transcriptions?.state(message, content: message.content), button = Self.transcribeSide
        let atLeft = !incoming && head == nil, ink = serviceText.hex
        var audio: [String: Value] = [
            "kind": .string("round"), "id": .string(key), "g": .string("round:" + key), "l": .record(LoomRecord(live)),
            "cx": .num(x), "cy": .num(y), "cw": .num(side), "ch": .num(side),
            "player": .string("round:\(key)|\(clip ?? "")|\(picture ?? "")"), "spoiler": .string(message.isOnce ? picture.map { "media:cards:blur:" + $0 } ?? "media:cards:veil" : ""), "pbl": .bool(false),
            "ring": .string(palette.background.hex), "mute": .string("icon.roundMuted"), "mx": .num(floor((side - 30) / 2)), "my": .num(10),
            "px": .num(transcribed != nil && atLeft ? button + 2 : 0), "pc": .string(visualPillColor), "pt": .string(ink),
            "pph": .num(18), "pty": .num(0.5), "tbg": .string("#00000099"), "tfg": .string("#FFFFFFFF"), "rc": .string("#FFFFFFCC"),
        ]
        if let transcribed {
            audio["tc"] = .record([
                "x": .num(atLeft ? 0 : side - button), "y": .num(side - button), "w": .num(button), "h": .num(button), "c": .string(visualPillColor), "bl": .bool(false),
                "pending": .bool(transcribed == .loading), "pc": .string(ink), "s": .string(""), "img": .string("transcribe:\(Transcriptions.glyph(transcribed)):\(ink)"),
            ])
        }
        // The message's time, right of an incoming one's button.
        var boxes: [Value] = [], placed: [Value] = [], marks: [Value] = []
        if head == nil {
            let time = visualStamp(message, "vrt" + key)
            let stamp = freePill(message, time, left: transcribed != nil && incoming ? x + side + 5 : nil, right: x + side, y: y + side - 16, hit: true)
            if case let .record(pill) = stamp.pill {
                func moved(_ item: Value, _ more: [String: Value] = [:]) -> Value {
                    guard case var .record(fields) = item else { return item }
                    fields["x"] = .num(stamp.frame.minX + (fields["x"]?.asDouble ?? 0)); fields["y"] = .num(stamp.frame.minY + (fields["y"]?.asDouble ?? 0))
                    for (name, value) in more { fields[name] = value }
                    return .record(fields)
                }
                boxes = [moved(.record(["x": .num(0), "y": .num(0), "w": .num(stamp.frame.width), "h": .num(stamp.frame.height), "r": .num(stamp.frame.height / 2), "c": pill["c"] ?? .null]))]
                if case let .list(parts)? = pill["parts"] { placed = parts.map { moved($0, ["k": .string("time"), "f": .null]) } }
                if case let .list(icons)? = pill["marks"] { marks = icons.map { moved($0) } }
            }
        }
        var record: [String: Value] = ["audio": .record(LoomRecord(audio)), "dim": .bool(message.isDimmed), "boxes": .list(boxes), "texts": .list(placed),
                                       "marks": .list(marks), "media": .list([])]
        if context.showsAvatar { record["chrome"] = visualAvatar(message, bottom: y + side) }
        return freeRow(message, head, content: CGRect(x: x, y: y, width: side, height: side), (y + side + 4, .record(LoomRecord(record))), round: true)
    }

    // MARK: - Drawn images

    /// A white play triangle, 16 points, for the round video's button.
    /// SingleTimeVoiceBadgeView: a "1" in a ring whose right half is dashed.
    static func onceBadge(_ ink: RGBA, _ back: RGBA, scale: Int) -> LoomCGImage? {
        let s = Double(max(1, scale)), n = 30 * max(1, scale), c = 15 * s, r = 9.5 * s
        guard let canvas = Canvas(width: n, height: n) else { return nil }
        /// An arc by its angles, 0 at the right and growing downwards.
        func arc(_ radius: Double, _ from: Double, _ to: Double) -> PathBuilder {
            let path = PathBuilder(), steps = 24
            for i in 0...steps {
                let a = from + (to - from) * Double(i) / Double(steps), x = c + radius * cos(a), y = c + radius * sin(a)
                if i == 0 { path.moveTo(x, y) } else { path.lineTo(x, y) }
            }
            return path
        }
        let disc = arc(15 * s, 0, 2 * .pi)
        disc.close()
        canvas.fillPath(disc, false, back.canvas)
        let style = Canvas.StrokeStyle(width: 2 * s, cap: .round, join: .round, miter: 4, dashes: [], phase: 0), still = Matrix(1, 0, 0, 1, 0, 0)
        canvas.strokePath(arc(r, .pi / 2, .pi * 1.5), ink.canvas, style, still)
        for i in [1.0, 3, 5] {
            let start = .pi / 2 - i * .pi / 8 - .pi / 8 * 0.15
            canvas.strokePath(arc(r, start, start - .pi / 8 * 0.75), ink.canvas, style, still)
        }
        if let layout = try? FontSystem.createTextLayout("1") {
            try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(14 * s), 700, false, 0, 0, 0)
            if let line = try? layout.createLine(0, layout.length) {
                for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, (Double(n) - Double(line.width)) / 2, c + 14 * s * 0.36), ink.canvas) }
            }
        }
        return LoomCGImage.bgra(canvas.pixels(), width: n, height: n)
    }

    static func playGlyph(scale: Int) -> LoomCGImage? {
        let n = 16 * max(1, scale)
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        let s = Double(n)
        // Triangle (0.2s, 0.1s) – (0.2s, 0.9s) – (0.9s, 0.5s), 4× supersampled for soft edges.
        for py in 0..<n {
            for px in 0..<n {
                var hits = 0
                for sy in 0..<4 {
                    for sx in 0..<4 {
                        let x = (Double(px) + (Double(sx) + 0.5) / 4) / s, y = (Double(py) + (Double(sy) + 0.5) / 4) / s
                        if x >= 0.2, x <= 0.9, abs(y - 0.5) <= (0.9 - x) / 0.7 * 0.4 { hits += 1 }
                    }
                }
                let a = UInt8(hits * 255 / 16)
                let i = (py * n + px) * 4
                pixels[i] = a; pixels[i + 1] = a; pixels[i + 2] = a; pixels[i + 3] = a
            }
        }
        return LoomCGImage.bgra(pixels, width: n, height: n)
    }

    /// Demo mode's invented first frames: "video" (a mountain landscape), "gif" (bubbles on violet) and "round"
    /// (a face against a warm wall). Opaque, premultiplied BGRA.
    static func demoPicture(_ kind: String) -> LoomCGImage? {
        let (w, h): (Int, Int) = kind == "video" ? (480, 270) : kind == "gif" ? (320, 180) : (240, 240)
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        func put(_ x: Int, _ y: Int, _ r: Double, _ g: Double, _ b: Double) {
            let i = (y * w + x) * 4
            pixels[i] = UInt8(max(0, min(255, b))); pixels[i + 1] = UInt8(max(0, min(255, g))); pixels[i + 2] = UInt8(max(0, min(255, r)))
        }
        for y in 0..<h {
            for x in 0..<w {
                let u = Double(x) / Double(w), v = Double(y) / Double(h)
                switch kind {
                case "video":
                    let far = 0.55 + 0.08 * sin(u * 9) + 0.05 * sin(u * 23 + 1)
                    let near = 0.7 + 0.1 * sin(u * 5 + 2) + 0.03 * sin(u * 31)
                    let sun = hypot(u - 0.72, (v - 0.3) * Double(h) / Double(w))
                    if v > near { put(x, y, 40 + 30 * v, 70 + 40 * v, 50) }
                    else if v > far { put(x, y, 80, 100, 130) }
                    else if sun < 0.05 { put(x, y, 255, 240, 200) }
                    else { put(x, y, 120 + 120 * v, 170 + 60 * v, 235) }
                case "gif":
                    var r = 110 + 80 * u, g = 60 + 40 * v, b = 190 - 40 * v
                    for (cx, cy, cr) in [(0.25, 0.4, 0.12), (0.6, 0.6, 0.18), (0.82, 0.3, 0.08)] {
                        let d = hypot(u - cx, (v - cy) * Double(h) / Double(w))
                        if d < cr { let t = 1 - d / cr; r += 120 * t; g += 100 * t; b += 60 * t }
                    }
                    put(x, y, r, g, b)
                default:
                    let d = hypot(u - 0.5, v - 0.52)
                    let body = hypot((u - 0.5) * 0.8, v - 1.05)
                    if d < 0.2 {
                        let eye = min(hypot(u - 0.43, v - 0.48), hypot(u - 0.57, v - 0.48))
                        if eye < 0.022 { put(x, y, 50, 35, 30) }
                        else if abs(v - 0.6) < 0.012, abs(u - 0.5) < 0.06 { put(x, y, 170, 80, 70) }
                        else { put(x, y, 240, 200, 170) }
                    } else if body < 0.33 { put(x, y, 60, 110, 170) }
                    else { put(x, y, 230 - 50 * v, 160 - 30 * v, 110) }
                }
            }
        }
        return LoomCGImage.bgra(pixels, width: w, height: h)
    }
}

/// libwebp, loaded when the first webp sticker is drawn: GTK's image loaders on Ubuntu read no webp, but libwebp.so.7
/// is installed with GTK (through libtiff).
enum WebP {
    typealias Decode = @convention(c) (UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<Int32>?, UnsafeMutablePointer<Int32>?) -> UnsafeMutablePointer<UInt8>?
    typealias Free = @convention(c) (UnsafeMutableRawPointer?) -> Void

    static let functions: (Decode, Free)? = {
        #if canImport(Glibc)
        guard let handle = dlopen("libwebp.so.7", RTLD_NOW) ?? dlopen("libwebp.so", RTLD_NOW),
              let decode = dlsym(handle, "WebPDecodeBGRA"), let free = dlsym(handle, "WebPFree") else { return nil }
        return (unsafeBitCast(decode, to: Decode.self), unsafeBitCast(free, to: Free.self))
        #else
        return nil
        #endif
    }()

    /// As `decode`, nil at once for bytes that are not a webp.
    static func decodeAny(_ bytes: [UInt8]) -> ([UInt8], Int, Int)? {
        guard bytes.count > 12, bytes[0..<4].elementsEqual("RIFF".utf8), bytes[8..<12].elementsEqual("WEBP".utf8) else { return nil }
        return decode(bytes)
    }

    /// Premultiplied BGRA pixels, width and height.
    static func decode(_ bytes: [UInt8]) -> ([UInt8], Int, Int)? {
        guard let (decode, free) = functions else { return nil }
        var w: Int32 = 0, h: Int32 = 0
        guard let out = bytes.withUnsafeBufferPointer({ decode($0.baseAddress, $0.count, &w, &h) }), w > 0, h > 0 else { return nil }
        defer { free(out) }
        let count = Int(w) * Int(h) * 4
        var pixels = [UInt8](UnsafeBufferPointer(start: out, count: count))
        for i in stride(from: 0, to: count, by: 4) {
            let a = Int(pixels[i + 3])
            if a == 255 { continue }
            pixels[i] = UInt8((Int(pixels[i]) * a + 127) / 255)
            pixels[i + 1] = UInt8((Int(pixels[i + 1]) * a + 127) / 255)
            pixels[i + 2] = UInt8((Int(pixels[i + 2]) * a + 127) / 255)
        }
        return (pixels, Int(w), Int(h))
    }
}
