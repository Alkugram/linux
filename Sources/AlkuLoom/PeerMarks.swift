import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// What stands beside a chat's or person's name in every list: the emoji status, Telegram's check, SCAM or FAKE, the
/// Premium star, and at the left a bot's own verification (the Mac's PremiumStatusControl and its `peerMarks`).
public struct PeerMarks {
    public let id: Int64
    /// The emoji status' `Media` name, "" for none.
    public var status = ""
    public var isVerified = false, isScam = false, isFake = false, isPremium = false
    /// The custom emoji an organisation verified them with; 0 for none.
    public var verifier: Int64 = 0
    /// They use AlkuGram: the "Alk" badge after everything else. Only the places that ask for it show it.
    public var isAlku = false
    /// Whether a person is known to use AlkuGram (AlkuGramPresence); nobody is while its servers are not asked.
    nonisolated(unsafe) public static var usesAlkuGram: (Int64) -> Bool = { _ in false }

    /// The marks with the "Alk" badge, for the chat list and the chat's title.
    public init(alku id: Int64, _ store: Store) {
        self.init(id, store)
        let user = store.chats[id]?.userId ?? id
        isAlku = user != store.myId && store.users[user]?.type == "userTypeRegular" && Self.usesAlkuGram(user)
    }

    /// The marks of a chat, or of the user with this id; none for the user's own.
    public init(_ id: Int64, _ store: Store) {
        let chat = store.chats[id], user = store.users[chat?.userId ?? id]
        guard id != store.myId else { self.init(id, raw: nil, status: ""); return }
        let type = chat?.raw.object("type")
        let raw = user?.raw ?? type?.int("supergroup_id").flatMap { store.supergroups[$0] }
        let own = CustomEmoji.status(chat?.raw)
        self.init(id, raw: raw, status: own.isEmpty ? CustomEmoji.status(raw) : own)
    }

    /// From a `user` or `supergroup` object.
    init(_ id: Int64, raw: TDObject?, status: String) {
        self.id = id
        let marks = raw?.object("verification_status")
        isVerified = marks?.bool("is_verified") == true
        isScam = marks?.bool("is_scam") == true
        isFake = marks?.bool("is_fake") == true
        isPremium = raw?.bool("is_premium") == true
        verifier = marks?.int("bot_verification_icon_custom_emoji_id") ?? 0
        self.status = isScam || isFake ? "" : status
    }

    /// The marks of a `user` that this account does not know later (another account's own row in Settings): the emoji status by
    /// its own name, else the icon.
    public static func remembered(_ user: TDObject) -> AccountInfo.Marks {
        let marks = PeerMarks(0, raw: user, status: CustomEmoji.status(user)), mark = marks.status.isEmpty ? marks.icon : marks.status
        return .init(mark: mark, width: mark.isEmpty ? 0 : marks.status.isEmpty ? marks.width : 16, isScam: marks.isScam, isFake: marks.isFake, isVerified: marks.isVerified)
    }

    /// The marks of another account's row in Settings: as the open account sees that person now, else as they were when that
    /// account was last open; an account not opened since marks are kept has at least its Premium star. `store`: nil when
    /// the two are on different servers.
    public static func other(_ info: AccountInfo?, _ store: Store?) -> AccountInfo.Marks {
        guard let info else { return remembered(TDObject("user")) }
        if let known = store?.users[info.userId] { return remembered(known.raw) }
        return info.marks ?? remembered(TDObject("user", ["is_premium": info.isPremium ?? false]))
    }

    /// The one icon beside the name, where there is no emoji status ("" otherwise).
    public var badge: String { status.isEmpty && !isAlku ? icon : "" }
    /// The icon alone, for lists that show no statuses.
    public var icon: String { isVerified ? "icon.peerVerified" : isScam ? "icon.peerScam" : isFake ? "icon.peerFake" : isPremium ? "icon.peerPremium" : "" }
    /// `Media` of the emoji status, with Telegram's check before it when there are both.
    public var mark: String {
        if isAlku { return "\(CustomEmoji.statusPrefix)\(id):alk" }
        return status.isEmpty ? "" : isVerified ? "\(CustomEmoji.statusPrefix)\(id)" : status
    }
    /// PremiumStatusControl.controlSize.
    public var width: Int {
        let own = 16 + (isScam || isFake ? 20 : 0) + (isVerified && !status.isEmpty ? 18 : 0)
        return !isAlku ? own : status.isEmpty && icon.isEmpty ? Self.alkuWidth : own + 4 + Self.alkuWidth
    }
    static let alkuWidth = 25
    public var leftMark: String { verifier == 0 ? "" : "\(CustomEmoji.statusPrefix)\(id):left" }
    /// `Media` of whichever there is, for the documents that have one slot for all; "" for none.
    public var any: String { mark.isEmpty ? badge : mark }
    /// select.peers.row.loom's bits for what is read aloud.
    public var trustFlags: Int { (isVerified || verifier != 0 ? 1 : 0) | (isFake ? 2 : 0) | (isScam ? 4 : 0) }
    /// The same as a string's key.
    public var trust: String { isScam ? "VoiceOver.Common.Scam" : isFake ? "VoiceOver.Common.Fake" : isVerified || verifier != 0 ? "VoiceOver.Common.Verified" : "" }

    /// A known person's or chat's id; other numbers are custom emoji.
    static func peer(in name: String, _ store: Store) -> (id: Int64, left: Bool, selected: Bool, alku: Bool)? {
        guard name.hasPrefix(CustomEmoji.statusPrefix) else { return nil }
        let parts = name.dropFirst(CustomEmoji.statusPrefix.count).split(separator: ":")
        guard let id = parts.first.flatMap({ Int64($0) }), store.users[id] != nil || store.chats[id] != nil else { return nil }
        return (id, parts.contains("left"), parts.contains("selected"), parts.contains("alk"))
    }
}

/// A `Media` slot named for a person or an icon ("peerStatus:<id>[:left][:selected]", "icon.peerVerified[:selected]"):
/// the icon at the left, the emoji status after it.
final class PeerMarksLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    private let icon = LoomCALayer(), alku = LoomCALayer()
    private let status: StickerLayer
    private weak var owner: CustomEmoji?

    init(_ owner: CustomEmoji) {
        self.owner = owner
        status = owner.makeLayer()
        icon.contentsGravity = .resizeAspect
        alku.contentsGravity = .resizeAspect
        layer.addSublayer(icon)
        layer.addSublayer(alku)
        layer.addSublayer(status.layer)
    }

    var playsMedia: Bool { true }
    func setPlayable(_ playable: Bool) { status.setPlayable(playable) }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        guard let owner else { return }
        let name = element.style.image
        var selected = element.style.value > 0 || name.hasSuffix(":selected")
        var image = "", emoji = "", isAlku = false
        if let peer = PeerMarks.peer(in: name, owner.account.store) {
            selected = selected || peer.selected
            isAlku = peer.alku
            let marks = PeerMarks(peer.id, owner.account.store)
            if peer.left { emoji = marks.verifier == 0 ? "" : "\(CustomEmoji.statusPrefix)\(marks.verifier)" }
            else { image = marks.isVerified || marks.status.isEmpty ? marks.icon : ""; emoji = marks.status }
        } else if name.hasPrefix(CustomEmoji.statusPrefix) {
            emoji = name.replacingOccurrences(of: ":selected", with: "")
        } else {
            image = name.replacingOccurrences(of: ":selected", with: "")
        }
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        let picture = image.isEmpty ? nil : (theme.images?(image + (selected ? "Active" : "")) ?? theme.images?(image)) ?? nil
        // The icons are drawn for two pixels a point.
        let width = picture.map { CGFloat($0.width) / 2 } ?? 0, height = picture.map { CGFloat($0.height) / 2 } ?? 0
        icon.contents = picture
        icon.contentsScale = scale
        icon.frame = CGRect(x: 0, y: (size.height - height) / 2, width: width, height: height)
        let badge = isAlku ? theme.images?("icon.peerAlk" + (selected ? "Active" : "")) ?? nil : nil
        alku.contents = badge
        alku.contentsScale = scale
        alku.frame = CGRect(x: size.width - CGFloat(PeerMarks.alkuWidth), y: (size.height - 16) / 2, width: CGFloat(PeerMarks.alkuWidth), height: 16)
        // The Mac's stickerFrame: the status begins where the check ends, 7 points nearer than its box.
        let side = min(16, size.height)
        status.layer.frame = CGRect(x: picture != nil ? width + 2 : isAlku ? 0 : (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        status.layer.isHidden = emoji.isEmpty
        LoomCATransaction.commit()
        if !emoji.isEmpty { status.show(emoji, size: CGSize(width: side, height: side), scale: scale, tint: owner.statusColor(selected: selected)) }
    }

    static func handles(_ name: String, _ store: Store) -> Bool {
        name.hasPrefix("icon.peer") || name.hasSuffix(":selected") && name.hasPrefix(CustomEmoji.statusPrefix) || PeerMarks.peer(in: name, store) != nil
    }
}

extension IconStore {
    /// SCAM and FAKE, which the Mac draws in code (Appearance.swift, generateScamIcon): the word in 9 points, medium,
    /// in a frame of its colour, 16 points high.
    static func wordIcon(_ name: String, scale: Double, palette: Palette) -> (pixels: [UInt8], width: Int, height: Int)? {
        let active = name.hasSuffix("Active"), plain = active ? String(name.dropLast(6)) : name
        if plain == "icon.peerAlk" { return alkuIcon(active: active, scale: scale, palette: palette) }
        let key: String
        switch plain {
        case "icon.peerScam", "icon.scam": key = "Mark.Scam"
        case "icon.peerFake", "icon.fake": key = "Mark.Fake"
        default: return nil
        }
        let text = Strings.shared(key, fallback: key == "Mark.Scam" ? "SCAM" : "FAKE")
        guard let layout = try? FontSystem.createTextLayout(text) else { return nil }
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(9 * scale), 500, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return nil }
        let width = Int((Double(line.width) + 8 * scale).rounded(.up)), height = Int((16 * scale).rounded())
        guard let canvas = Canvas(width: width, height: height) else { return nil }
        let color = (active ? palette.listSelectionText : palette["redUI"]).canvas
        let w = Double(width), h = Double(height), inset = scale, r = 2 * scale
        // A frame one point wide: the rounded box without the smaller one inside.
        let frame = PathBuilder()
        box(frame, inset - scale / 2, inset - scale / 2, w - 2 * inset + scale, h - 2 * inset + scale, r + scale / 2)
        box(frame, inset + scale / 2, inset + scale / 2, w - 2 * inset - scale, h - 2 * inset - scale, r - scale / 2)
        canvas.fillPath(frame, true, color)
        let baseline = (h + Double(line.ascent) * 0.76) / 2
        for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, (w - Double(line.width)) / 2, baseline), color) }
        return (canvas.pixels(), width, height)
    }

    /// iOS' "Alk": white (or dark) letters on a rounded box of the accent colour.
    private static func alkuIcon(active: Bool, scale: Double, palette: Palette) -> (pixels: [UInt8], width: Int, height: Int)? {
        guard let layout = try? FontSystem.createTextLayout("Alk") else { return nil }
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(10 * scale), 700, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return nil }
        let width = Int((Double(PeerMarks.alkuWidth) * scale).rounded()), height = Int((16 * scale).rounded())
        guard let canvas = Canvas(width: width, height: height) else { return nil }
        let fill = active ? palette.listSelectionText : palette.accent, w = Double(width), h = Double(height)
        let path = PathBuilder()
        box(path, 0, scale, w, h - 2 * scale, 4 * scale)
        canvas.fillPath(path, false, fill.canvas)
        let ink = active ? (palette.isMonochrome ? palette.background : palette.accent) : palette.underSelectedColor
        for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, (w - Double(line.width)) / 2, (h + Double(line.ascent) * 0.76) / 2), ink.canvas) }
        return (canvas.pixels(), width, height)
    }

    private static func box(_ path: PathBuilder, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) {
        let k = r * 0.4477
        path.moveTo(x + r, y)
        path.lineTo(x + w - r, y); path.cubicTo(x + w - k, y, x + w, y + k, x + w, y + r)
        path.lineTo(x + w, y + h - r); path.cubicTo(x + w, y + h - k, x + w - k, y + h, x + w - r, y + h)
        path.lineTo(x + r, y + h); path.cubicTo(x + k, y + h, x, y + h - k, x, y + h - r)
        path.lineTo(x, y + r); path.cubicTo(x, y + k, x + k, y, x + r, y)
        path.close()
    }
}
