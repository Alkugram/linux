import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// A clickable place in a history row: a link, mention or hashtag in the text, a hidden spoiler, the reply block,
/// a link preview, the comments row. `target` says what a click does (MessageText.target's forms, and
/// "spoiler:<chat>:<id>", "reply:<id>", "comments:<id>").
public struct HistoryHit: Equatable {
    public var rect: CGRect
    public var target: String

    public init(rect: CGRect, target: String) {
        self.rect = rect
        self.target = target
    }
}

/// A part of a chat the history shows instead of the whole of it: a channel post's comments (the discussion group's
/// messages in the thread, the post's copy first, as the Mac's ChatMode.thread(.comments)), a message's replies in a
/// group, a forum topic, a person's messages to a channel, or a chat's messages in Saved Messages.
public struct HistoryThread: Equatable {
    /// The channel and its post the comments belong to; for anything else the chat itself and the replied message.
    public var channelId: Int64
    public var postId: Int64
    /// The discussion group, the thread's id there and its first messages (the post's copy).
    public var chatId: Int64
    public var threadId: Int64
    public var rootIds: Set<Int64>
    /// The thread's messages shown now (TopicPager keeps them).
    public var ids: Set<Int64>
    public var replyCount: Int
    public var topic: SendOptions.Topic
    /// How far the thread was read when it was opened (0: nothing unread), for the "Unread messages" row.
    public var unreadAfter: Int64 = 0
    /// The last message of the user's own that others have read (nil: as in the whole chat).
    public var readOutbox: Int64?
    /// The chat's scheduled messages in place of its history (`Account.scheduled`); the thread's fields are empty.
    public var scheduled = false
    /// Recent Actions in place of the history (`ChatHistoryLibrary.log`); the thread's fields are empty.
    public var log = false
    /// What is shown is not the chat's history: nothing of it is read, answered or paged.
    public var isApart: Bool { scheduled || log }

    public static func log(_ chat: Int64) -> HistoryThread {
        var thread = scheduled(chat)
        thread.scheduled = false
        thread.log = true
        return thread
    }

    /// Only those of one topic (`scheduled`).
    public var scheduledTopic: SendOptions.Topic?

    /// `home` is the discussion group whose thread they are for, under a channel's post.
    public static func scheduled(_ chat: Int64, home: Int64? = nil, topic: SendOptions.Topic? = nil) -> HistoryThread {
        var thread = HistoryThread(channelId: chat, postId: 0, chatId: home ?? chat, threadId: 0, rootIds: [], ids: [], replyCount: 0)
        thread.scheduled = true
        thread.scheduledTopic = topic
        return thread
    }

    public init(channelId: Int64, postId: Int64, chatId: Int64, threadId: Int64, rootIds: Set<Int64>, ids: Set<Int64>, replyCount: Int,
                topic: SendOptions.Topic? = nil) {
        self.channelId = channelId
        self.postId = postId
        self.chatId = chatId
        self.threadId = threadId
        self.rootIds = rootIds
        self.ids = ids
        self.replyCount = replyCount
        self.topic = topic ?? .thread(threadId)
    }

    public var isComments: Bool { channelId != chatId }
}

extension ChatHistoryLibrary {
    /// Files a row's presentation and the clickable places its builder collected.
    func put(_ k: Int, _ row: Value) {
        var record = row
        if !pendingFaces.isEmpty, case var .record(fields) = record {
            // The forward line's small photo (MessageHeader.swift) joins the row's other pictures.
            var chrome: [String: Value] = ["sx": .num(0)]
            if case let .record(own)? = fields["chrome"] { for (name, value) in own { chrome[name] = value } }
            if case let .list(faces)? = chrome["av"] { pendingFaces = faces + pendingFaces }
            chrome["av"] = .list(pendingFaces)
            fields["chrome"] = .record(chrome)
            record = .record(fields)
            pendingFaces = []
        }
        if !chromeExtras.isEmpty, case var .record(fields) = record {
            var chrome: [String: Value] = ["sx": .num(0)]
            if case let .record(own)? = fields["chrome"] { for (name, value) in own { chrome[name] = value } }
            chromeExtras.join(&chrome)
            fields["chrome"] = .record(chrome)
            record = .record(fields)
            chromeExtras = ChromeExtras()
        }
        if shareMessage != nil, case var .record(fields) = record {
            placeShare(&fields)
            record = .record(fields)
        }
        if case var .record(fields) = record { placeUnread(&fields); record = .record(fields) } // AlkuGram
        presentations[k] = record
        if let building { rowMessages[k] = building }
        // A sender's photo beside the bubble opens their profile (branch mac3-profile).
        if case let .record(fields) = record, case let .record(chrome)? = fields["chrome"],
           case let .list(faces)? = chrome["av"] {
            for case let .record(face) in faces {
                guard let peer = face["p"]?.asDouble, peer != 0, let x = face["x"]?.asDouble, let y = face["y"]?.asDouble,
                      let w = face["w"]?.asDouble, let h = face["h"]?.asDouble, w >= 30 else { continue }
                pendingHits.append(HistoryHit(rect: CGRect(x: x, y: y, width: w, height: h), target: "peer:\(Int64(peer))"))
            }
        }
        if !pendingTexts.isEmpty {
            selectables[k] = pendingTexts
            textRows.append(k)
            pendingTexts = []
        }
        if !pendingHits.isEmpty {
            hits[k] = pendingHits
            pendingHits = []
        }
    }

    /// The rows that have clickable places.
    public var rowsWithHits: [Int] { Array(hits.keys) }

    /// A row's clickable places, in the row's coordinates.
    public func hits(row key: Int) -> [HistoryHit] { hits[key] ?? [] }

    /// Whose photo stands beside the bubble at `point`: the right button has a menu of its own there.
    public func sender(photoAt point: CGPoint, row key: Int) -> Int64? {
        hits[key]?.first { $0.rect.contains(point) && $0.rect.width >= 30 && $0.rect.width == $0.rect.height && $0.target.hasPrefix("peer:") }
            .flatMap { Int64($0.target.dropFirst(5)) }
    }

    /// What a click at `point` (in the row's coordinates) does, if anything.
    public func target(row key: Int, at point: CGPoint) -> String? {
        hits[key]?.first(where: { $0.rect.insetBy(dx: -1, dy: -1).contains(point) })?.target
    }

    /// The middle of a row's bubble, in the row's coordinates (where a right click on the message lands).
    public func bubbleCenter(row key: Int) -> CGPoint? {
        guard case let .record(fields)? = presentations[key], let x = fields["x"]?.asDouble, let y = fields["y"]?.asDouble,
              let w = fields["w"]?.asDouble, let h = fields["h"]?.asDouble, w > 0, h > 0 else { return nil }
        return CGPoint(x: x + w / 2, y: y + h / 2)
    }

    /// Whether a point of a row is beside the message: off its bubble, its picture or its big emoji, and on nothing to click.
    public func isBeside(row key: Int, at point: CGPoint) -> Bool {
        guard palette.bubbled, target(row: key, at: point) == nil, case let .record(fields)? = presentations[key] else { return false }
        if let bubble = bubbleFrame(row: key) { return !bubble.contains(point) }
        func frame(_ value: Value?, _ x: String = "x", _ y: String = "y", _ w: String = "w", _ h: String = "h") -> CGRect? {
            guard case let .record(f)? = value, let x = f[x]?.asDouble, let y = f[y]?.asDouble, let w = f[w]?.asDouble, let h = f[h]?.asDouble else { return nil }
            return CGRect(x: x, y: y, width: w, height: h)
        }
        let drawn = (fields["media"]?.asList ?? []).compactMap { frame($0) } + [frame(fields["still"]), frame(fields["pill"], "ox", "oy", "ww", "wh")].compactMap { $0 }
            + (selectables[key] ?? []).map(\.frame)
        return !drawn.isEmpty && !drawn.contains { $0.contains(point) }
    }

    /// A row's bubble, in the row's coordinates.
    public func bubbleFrame(row key: Int) -> CGRect? {
        guard case let .record(fields)? = presentations[key], let x = fields["x"]?.asDouble, let y = fields["y"]?.asDouble,
              let w = fields["w"]?.asDouble, let h = fields["h"]?.asDouble, w > 0, h > 0 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// The picture of a row without a bubble (a sticker, a dice), in the row's coordinates.
    public func pictureFrame(row key: Int) -> CGRect? {
        guard case let .record(fields)? = presentations[key], fields["sticker"] == .bool(true) else { return nil }
        var picture = fields["still"]
        if case let .list(media)? = fields["media"], let first = media.first { picture = first }
        guard case let .record(f)? = picture, let x = f["x"]?.asDouble, let y = f["y"]?.asDouble, let w = f["w"]?.asDouble, let h = f["h"]?.asDouble else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Where a big emoji whose picture is not here yet is drawn as text.
    public func emojiFrame(row key: Int) -> CGRect? {
        hits[key]?.first { $0.target.hasPrefix("animoji:") }?.rect
    }

    /// The message at a point of a row: an album's picture there, else the row's own message.
    public func message(row key: Int, at point: CGPoint) -> Int64? {
        guard let own = rowMessages[key] else { return nil }
        guard let album = albums[own], let hit = hits[key]?.first(where: { $0.rect.contains(point) && ($0.target.hasPrefix("media:") || $0.target.hasPrefix("file:")) }),
              let id = hit.target.split(separator: ":").dropFirst(2).first.flatMap({ Int64($0) }), album.contains(id) else { return own }
        return id
    }

    /// The message a row draws.
    public func message(row key: Int) -> Int64? { rowMessages[key] }

    /// The rows drawing a message.
    public func rows(forMessage id: Int64) -> [Int] {
        // An album's rows are its first message's.
        let id = albums[id]?.first ?? id
        return rowMessages.filter { $0.value == id }.map(\.key).sorted()
    }

    /// A click on what Lockdown Mode hides.
    public func revealMedia(chat: Int64, message: Int64) {
        guard let message = account.history.messages(chat).first(where: { $0.id == message }) else { return }
        Lockdown.reveal(message) { [weak self] in self?.setNeedsUpdate() }
    }

    public func lockdownChanged() { setNeedsUpdate() }

    /// Shows a message's spoilers (a click on the dust reveals them all, as on the Mac).
    public func revealSpoilers(chat: Int64, message: Int64) {
        revealedSpoilers.insert("\(chat):\(message)")
        setNeedsUpdate()
    }

    /// The Mac's focus flash on a row (ChatLoomDrawnRowMotion.focusKeyframes): focusAnimationColor rising to half
    /// and falling back over twice the focus duration, drawn over the row (`DrawnFocus` in InteractiveRow).
    public func focusRecord(nonce: Int) -> Value {
        let duration = 0.5, samples = 10, peak = 0.5
        func spring(_ t: Double) -> Double {
            let mass = 3.0, stiffness = 1000.0, damping = 500.0
            let omega = (stiffness / mass).squareRoot(), zeta = damping / (2 * (stiffness * mass).squareRoot())
            let root = omega * (zeta * zeta - 1).squareRoot()
            let r1 = -zeta * omega + root, r2 = -zeta * omega - root
            let c1 = r2 / (r2 - r1), c2 = -r1 / (r2 - r1)
            return 1 - (c1 * exp(r1 * t) + c2 * exp(r2 * t))
        }
        var values: [Value] = [], times: [Value] = []
        for i in 0...samples {
            values.append(.double(peak * spring(duration * Double(i) / Double(samples))))
            times.append(.double(Double(i) / Double(samples) / 2))
        }
        for i in stride(from: samples - 1, through: 0, by: -1) {
            values.append(.double(peak * spring(duration * Double(i) / Double(samples))))
            times.append(.double(1 - Double(i) / Double(samples) / 2))
        }
        return .record(["fo": .record(["c": .string(palette["focusAnimationColor"].hex), "v": .list(values), "t": .list(times),
                                       "d": .double(duration * 2), "n": .int(nonce)]),
                        "fb": .bool(false)])
    }
}

/// Clicks in the history view: finds the row under the pointer (its `m<key>` element) and asks `target` what a click
/// there does; a press on a target is taken (no text selection starts) and a release on the same target performs it.
/// Also shows the pointing hand over targets.
public final class HistoryClicks: LoomViewPlugin {
    /// What a click at a point of the row does (the history's `target(row:at:)`).
    public var target: ((Int, CGPoint) -> String?)?
    public var onClick: ((String, Int) -> Void)?
    /// The rows that have targets (the history's `hits` keys); only these are looked for under the pointer.
    public var rows: (() -> [Int])?
    /// The button is held on a target: true when that shows something and is no click.
    public var onHold: ((LoomView, CGPoint, String) -> Bool)?
    private var hold: Timer?
    private var isHeld = false
    private var pressed: (target: String, row: Int)?
    /// The rows' elements (`m<key>`), found once per render or scroll.
    private var elements: [Int: Element] = [:]
    private var missing: Set<Int> = []

    public init() {}

    private func element(_ key: Int, in view: LoomView) -> Element? {
        if let element = elements[key] { return element }
        if missing.contains(key) { return nil }
        guard let element = view.element(id: "m\(key)") else { missing.insert(key); return nil }
        elements[key] = element
        return element
    }

    /// The row with targets under a point of the view, and the point in the row's coordinates. (The drawn rows take
    /// no pointer events of their own, so the rows' frames are searched.)
    public func row(in view: LoomView, at point: CGPoint) -> (key: Int, local: CGPoint)? {
        for key in rows?() ?? [] {
            guard let element = element(key, in: view) else { continue }
            let rect = view.rect(of: element)
            if rect.contains(point) { return (key, CGPoint(x: point.x - rect.minX, y: point.y - rect.minY)) }
        }
        return nil
    }

    public func hit(in view: LoomView, at point: CGPoint) -> (target: String, row: Int)? {
        guard let (key, local) = row(in: view, at: point), let target = target?(key, local) else { return nil }
        return (target, key)
    }

    /// The cursor for a point: the pointing hand over a target.
    public func cursor(in view: LoomView, at point: CGPoint) -> LoomCursor? {
        hit(in: view, at: point) != nil ? .pointingHand : nil
    }

    public func didRender(_ view: LoomView) { elements.removeAll(); missing.removeAll() }
    public func didScroll(_ view: LoomView, _ scroll: Element) { elements.removeAll(); missing.removeAll() }
    public func transform(for element: Element) -> CATransform3D? { nil }
    public func detach(_ view: LoomView) { pressed = nil }

    public func mouseDown(_ view: LoomView, at point: CGPoint, event: PlatformPointerEvent) -> Bool {
        pressed = nil
        guard event.clickCount <= 1, event.modifierFlags.intersection([.control, .shift, .command]).isEmpty,
              let hit = hit(in: view, at: point) else { return false }
        pressed = hit
        isHeld = false
        hold?.invalidate()
        let timer = Timer.after(0.35) { [weak self, weak view] _ in
            guard let self, let view, self.pressed != nil else { return }
            self.isHeld = self.onHold?(view, point, hit.target) ?? false
        }
        RunLoop.main.add(timer, forMode: .common)
        hold = timer
        return true
    }

    /// The press is something else's now (a held button opened its menu).
    public func cancel() { pressed = nil }
    public func mouseDragged(_ view: LoomView, at point: CGPoint) -> Bool { pressed != nil }

    public func mouseUp(_ view: LoomView, at point: CGPoint) -> Bool {
        guard let pressed else { return false }
        self.pressed = nil
        hold?.invalidate()
        if isHeld { return true }
        if let now = hit(in: view, at: point), now.target == pressed.target { onClick?(pressed.target, pressed.row) }
        return true
    }
}

extension ChatHistoryLibrary {
    /// Shows a thread or topic in place of the chat.
    public func showThread(_ thread: HistoryThread) {
        self.thread = thread
        chatId = thread.chatId
        publish()
    }

    /// The shown thread changed: other messages, read marks.
    public func updateThread(_ change: (inout HistoryThread) -> Void) {
        guard var thread else { return }
        change(&thread)
        guard thread != self.thread else { return }
        self.thread = thread
        setNeedsUpdate()
    }

    /// The newest message of the user's own in a chat, or in the shown topic of it, that others have read.
    func readOutbox(_ chat: Int64) -> Int64 {
        if let thread, thread.chatId == chat, let read = thread.readOutbox { return read }
        return account.store.chats[chat]?.lastReadOutboxId ?? 0
    }
}
