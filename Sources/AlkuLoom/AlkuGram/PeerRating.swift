import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

// A person's rating (the Stars they spent): the level beside the status in their profile, and the Mac's card behind it
// with AlkuGram's details (peerinfo.rating.loom, PeerRatingLoomLibrary.swift).

/// TDLib's userRating.
struct PeerRating: Equatable {
    var level: Int, stars: Int64, current: Int64, next: Int64?

    init?(_ rating: TDObject?) {
        guard let rating else { return nil }
        level = Int(rating.int("level") ?? 0)
        stars = rating.int("rating") ?? 0
        current = rating.int("current_level_rating") ?? 0
        next = rating.bool("is_maximum_level_reached") ? nil : rating.int("next_level_rating").flatMap { $0 > 0 ? $0 : nil }
    }
    init(level: Int, stars: Int64, current: Int64, next: Int64?) { self.level = level; self.stars = stars; self.current = current; self.next = next }

    /// Stars needed to reach each level (index = level), as AlkuGram for macOS lists them: the server tells only the ones
    /// around the present level.
    static let thresholds: [Int64] = [
        0, 1, 5_000, 12_000, 19_000, 27_000, 36_000, 46_000, 57_000, 68_000, 81_000,
        94_000, 107_000, 120_000, 133_000, 146_000, 160_000, 173_000, 186_000, 199_000, 212_000,
        225_000, 238_000, 251_000, 265_000, 278_000, 291_000, 304_000, 317_000, 330_000, 343_000,
        356_000, 370_000, 383_000, 396_000, 409_000, 422_000, 435_000, 448_000, 461_000, 475_000,
        488_000, 501_000, 514_000, 527_000, 540_000, 553_000, 566_000, 580_000, 593_000, 606_000,
        619_000, 632_000, 645_000, 658_000, 671_000, 685_000, 698_000, 711_000, 724_000, 737_000,
        750_000, 763_000, 776_000, 790_000, 803_000, 816_000, 829_000, 842_000, 855_000, 868_000,
        881_000, 894_000, 908_000, 921_000, 934_000, 947_000, 960_000, 973_000, 986_000, 1_000_000,
        1_400_000, 1_960_000, 2_744_000, 3_842_000, 5_379_000, 7_531_000, 10_543_000, 14_760_000, 20_664_000, 28_930_000,
        40_502_000, 56_703_000, 79_384_000, 111_138_949, 155_596_417, 217_837_627, 304_976_379, 426_972_112, 597_768_211, 836_885_652,
    ]

    static func format(_ value: Int64) -> String {
        let digits = String(abs(value)), first = digits.count % 3
        var text = String(digits.prefix(first))
        for start in stride(from: first, to: digits.count, by: 3) { text += (text.isEmpty ? "" : "\u{2009}") + digits.dropFirst(start).prefix(3) }
        return (value < 0 ? "-" : "") + text
    }

    /// alkuGramRatingDetails: when pending points count and what the rating is then, and the next levels.
    static func details(_ rating: PeerRating, pending: PeerRating?, date: Int, now: Int) -> String {
        guard rating.level >= 0 else { return "" }
        var lines: [String] = []
        if let pending, date > now, pending.stars != rating.stars {
            let points = pending.stars - rating.stars, sign = points > 0 ? "+" : "", left = date - now
            let formatter = DateFormatter(), english = alkuL("ru", "en") == "en"
            formatter.locale = Locale(identifier: english ? "en_US" : "ru_RU")
            formatter.dateFormat = english ? "MMMM d, yyyy, HH:mm" : "d MMMM yyyy, HH:mm"
            let day = formatter.string(from: Date(timeIntervalSince1970: Double(date)))
            lines.append(alkuL("**Отложенные очки: \(sign)\(format(points))**", "**Pending points: \(sign)\(format(points))**"))
            lines.append(alkuL("Засчитаются \(day) — через \(left / 86400) дн. \(left % 86400 / 3600) ч.", "Credited on \(day), in \(left / 86400) d \(left % 86400 / 3600) h"))
            lines.append(alkuL("После этого: \(format(pending.stars)) ⭐️, уровень \(pending.level)", "Then: \(format(pending.stars)) ⭐️, level \(pending.level)"))
        }
        var thresholds = thresholds
        if rating.level > 0, rating.level < thresholds.count { thresholds[rating.level] = rating.current }
        if let next = rating.next, rating.level + 1 < thresholds.count { thresholds[rating.level + 1] = next }
        let upcoming = (rating.level + 1)..<max(rating.level + 1, min(rating.level + 6, thresholds.count))
        if !upcoming.isEmpty {
            if !lines.isEmpty { lines.append("") }
            lines.append(alkuL("**Следующие уровни**", "**Next levels**"))
            for level in upcoming {
                let missing = max(0, thresholds[level] - rating.stars)
                lines.append(alkuL("Уровень \(level): \(format(thresholds[level])) ⭐️ — не хватает \(format(missing))", "Level \(level): \(format(thresholds[level])) ⭐️, \(format(missing)) to go"))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// profile_level<n>: a shape for each of the first ten levels, then one for every ten.
    static func shape(_ level: Int) -> Int { level <= 10 ? max(1, level) : level <= 90 ? level / 10 * 10 : 90 }
}

extension ProfileLibrary {
    var rating: PeerRating? { userId == nil ? nil : PeerRating(fullInfo?.object("rating")) }

    /// The level's `Image` beside the status; "" without a rating.
    var ratingImage: String {
        // The Mac's colours over a plain header, light or dark; a negative rating's sign in red, not white on white.
        rating.map { $0.level < 0 ? "peerLevel:\($0.level):\(palette()["redUI"].hex):#000000ff" : "peerLevel:\($0.level):#ffffffff:#000000ff" } ?? ""
    }

    var ratingLabel: String {
        guard let level = rating?.level else { return "" }
        return level < 0 ? strings("PeerRating.Preview.Negative") : strings("Peer.RatingPreview.Level", fallback: "Level %d").replacingOccurrences(of: "%d", with: "\(level)")
    }

    /// "peerLevel:<level>:<fill>:<number>", 26 points.
    public static func levelImage(_ name: String, icons: IconStore, scale: Double) -> LoomCGImage? {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count == 4, let level = Int(parts[1]), let ink = RGBA(parts[3]), var shape = icons.pixels(level < 0 ? "rating.alert" : "rating.level\(PeerRating.shape(level))", tint: parts[2]) else { return nil }
        guard level >= 0, let canvas = Canvas(width: shape.width, height: shape.height), let layout = try? FontSystem.createTextLayout("\(level)") else {
            return LoomCGImage.bgra(shape.pixels, width: shape.width, height: shape.height)
        }
        let size = Double(shape.width) / 26 * 11 * (level < 10 ? 1 : level < 100 ? 0.8 : 0.6)
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(size), 700, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return nil }
        for run in 0..<4 {
            canvas.drawRun(line, run, Matrix(1, 0, 0, 1, (Double(shape.width) - Double(line.width)) / 2, (Double(shape.height) + size * 0.727) / 2), Color(r: ink.r, g: ink.g, b: ink.b, a: 1))
        }
        let text = canvas.pixels()
        for i in stride(from: 0, to: min(text.count, shape.pixels.count), by: 4) where text[i + 3] > 0 {
            let under = 255 - Int(text[i + 3])
            for c in 0..<4 { shape.pixels[i + c] = UInt8(min(255, Int(text[i + c]) + Int(shape.pixels[i + c]) * under / 255)) }
        }
        return LoomCGImage.bgra(shape.pixels, width: shape.width, height: shape.height)
    }

    /// Opens the card.
    public func openRating(_ modals: ModalHost, icons: IconStore) {
        guard let rating, let userId else { return }
        let own = userId == account.store.myId, raw = userRaw, pending = PeerRating(fullInfo?.object("pending_rating")), p = palette()
        let stars = PeerRating.format(rating.stars), next = rating.next.map(PeerRating.format), ink = p.underSelectedColor
        let progress = rating.stars < 0 ? 0.5 : max(0, min(1, rating.next.map { Double(rating.stars - rating.current) / Double(max(1, $0 - rating.current)) } ?? 1))
        // The caption over the bar: the Stars, and those of the next level.
        let big = LoomShapedFont.systemFont(ofSize: 16, weight: .medium), small = LoomShapedFont.systemFont(ofSize: 14)
        let first = rating.stars > 0 || own ? stars : "", second = next.map { " / " + $0 } ?? ""
        let captionWidth = (first.isEmpty ? 0 : ChatPaneLibrary.width(first, big)) + (second.isEmpty ? 0 : ChatPaneLibrary.width(second, small))
        var spans: [Value] = []
        if !first.isEmpty { spans.append(.record(["text": .string(first), "color": .string(ink.hex), "size": .num(16), "weight": .string("medium")])) }
        if !second.isEmpty { spans.append(.record(["text": .string(second), "color": .string(ink.withAlpha(0.6).hex), "size": .num(14)])) }
        let crown = 24.0, width = crown + Double(captionWidth) + 32, fill = 20 + (progress * 300).rounded(.down), x = max(20, min(320 - width, (fill - width / 2).rounded(.down)))
        var peer: [String: Value] = ["user": .bool(true), "anonymous": .bool(false)]
        for (key, field) in [("firstName", "first_name"), ("lastName", "last_name"), ("phone", "phone_number")] {
            peer[key] = raw?.string(field).flatMap { $0.isEmpty ? nil : .string($0) } ?? .null
        }
        let modal = modals.open("peerinfo.rating", state: ["rating": .record([
            "own": .bool(own), "peer": .record(LoomRecord(peer)), "level": .int(rating.level), "stars": .int(Int(rating.stars)),
            "nextLevelStars": rating.next.map { .int(Int($0)) } ?? .null, "pendingStars": pending.map { .int(Int($0.stars)) } ?? .null,
            "alkuDetails": .string(PeerRating.details(rating, pending: pending, date: Int(fullInfo?.int("pending_rating_date") ?? 0), now: Int(Date().timeIntervalSince1970))),
            "formattedStars": .string(stars), "formattedNextLevelStars": next.map { .string($0) } ?? .null,
            "badge": .record(["progress": .num(progress), "crownWidth": .num(crown), "x": .num(x), "width": .num(width),
                              "caption": spans.isEmpty ? .null : .record(["spans": .list(spans), "width": .num(Double(captionWidth) + 1), "height": .num(20)])]),
        ])]) { _ in }
        guard let view = modal?.view else { return }
        let color = p[rating.stars <= 0 ? "redUI" : "accent"], own2 = view.hostedLayers
        view.hostedLayers = { element in
            element.style.image == "peerRating:badge" ? RatingBadgeLayer(color: color, crown: icons.image(rating.stars >= 0 ? "rating.crown" : "rating.alert"), tail: fill - x) : own2?(element)
        }
    }
}

/// The bubble over the level bar: a pill 30 high with a tail down to the bar where the level stands (generateRoundedRectWithTailPath).
private final class RatingBadgeLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    private let crown = LoomCALayer()
    private let color: RGBA, tail: Double

    init(color: RGBA, crown image: LoomCGImage?, tail: Double) {
        self.color = color
        self.tail = tail
        crown.contents = image
        crown.contentsGravity = .resizeAspect
        layer.addSublayer(crown)
    }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded()), k = Double(scale)
        guard w > 0, h > 0, let canvas = Canvas(width: w, height: h) else { return }
        let ink = Color(r: color.r, g: color.g, b: color.b, a: 1), width = Double(w) / k, r = 15.0, c = r * 0.4477, top = 1.0, bottom = 31.0
        let path = PathBuilder()
        func move(_ x: Double, _ y: Double) { path.moveTo(x * k, y * k) }
        func line(_ x: Double, _ y: Double) { path.lineTo(x * k, y * k) }
        func curve(_ a: Double, _ b: Double, _ d: Double, _ e: Double, _ x: Double, _ y: Double) { path.cubicTo(a * k, b * k, d * k, e * k, x * k, y * k) }
        // At the ends of the bar the tail stands on the pill's rounded end: half of it then.
        let at = max(0, min(width, tail)), left = max(0, at - 10), right = min(width, at + 10)
        move(r, top); line(width - r, top); curve(width - c, top, width, top + c, width, top + r)
        curve(width, bottom - c, width - c, bottom, width - r, bottom); line(r, bottom); curve(c, bottom, 0, bottom - c, 0, top + r)
        curve(0, top + c, c, top, r, top); path.close()
        canvas.fillPath(path, false, ink)
        let point = PathBuilder()
        let base = bottom - (at < r || at > width - r ? r : 1)
        point.moveTo(left * k, base * k); point.lineTo(right * k, base * k); point.lineTo(min(right, at + 1.5) * k, 39 * k)
        point.cubicTo(at * k, 40.5 * k, at * k, 40.5 * k, max(left, at - 1.5) * k, 39 * k); point.close()
        canvas.fillPath(point, false, ink)
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.contents = LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
        layer.contentsScale = scale
        crown.frame = CGRect(x: 15, y: 4, width: 24, height: 24)
        LoomCATransaction.commit()
    }
}
