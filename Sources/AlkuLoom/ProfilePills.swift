import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import TDClient

/// The two pills under a profile's status (PeerInfoProfileMusic, PeerInfoProfileBalance): the song put on the profile,
/// and what one's own wallet holds. Their document is the Mac's peer.info.pill.content.loom.
public enum ProfilePills {
    static let prefix = "peerHeader:pill:"
    static let musicHeight = 24.0, balanceHeight = 20.0

    /// What the pills name: "peerActions:pill:musicBars", "…:balance", "…:chevron".
    public static func image(_ name: String, _ icons: IconStore, scale: Double) -> LoomCGImage? {
        let palette = icons.palette, parts = name.split(separator: ":").map(String.init)
        if parts.count == 3, parts[1] == "balloon" { return ProfileBalloon.edge(parts[2], scale: scale) }
        // ".white": over the large photo.
        let last = (parts.last ?? "").split(separator: ".").map(String.init), white = last.count > 1, ink = white ? RGBA.white : palette["text"]
        switch last.first {
        case "musicBars":
            let w = Int((8 * scale).rounded()), h = Int((12 * scale).rounded())
            guard let canvas = Canvas(width: w, height: h) else { return nil }
            for (i, height) in [12.0, 8, 4].enumerated() {
                canvas.fillPath(SettingsImages.rounded(Double(i) * 3 * scale, (12 - height) / 2 * scale, 2 * scale, height * scale, scale), false, ink.canvas)
            }
            return LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
        case "balance":
            // Halved for the 14 points it has, so that it stays sharp.
            return icons.pixels("icon.wallet.Wallet_TransactionGram", tint: (white ? RGBA.white : palette["accent"]).hex).flatMap { LoomCGImage.bgra($0.pixels, width: $0.width, height: $0.height) }
        case "chevron":
            let w = Int((6 * scale).rounded()), h = Int((10 * scale).rounded())
            guard let canvas = Canvas(width: w, height: h) else { return nil }
            let path = PathBuilder()
            path.moveTo(1.5 * scale, 1.5 * scale); path.lineTo(4.5 * scale, 5 * scale); path.lineTo(1.5 * scale, 8.5 * scale)
            canvas.strokePath(path, ink.canvas, Canvas.StrokeStyle(width: 1.2 * scale, cap: .round, join: .round, miter: 4, dashes: [], phase: 0), .identity)
            return LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
        default: return nil
        }
    }
}

extension ProfileLibrary {
    var song: TDObject? { userId == nil || kind == .saved && current?.fromChat == true ? nil : fullInfo?.object("first_profile_audio") }
    /// One's own balance: from a tenth of a Gram up, as on the Mac.
    var pillBalance: Int64? {
        guard kind == .saved, current?.fromChat == false, let balance = ownBalance?(), balance >= 100_000_000 else { return nil }
        return balance
    }
    /// What the pills add to the header.
    var pillsHeight: Double { (song == nil ? 0 : 40) + (pillBalance == nil ? 0 : 32) }

    private func glass(_ radius: Double) -> Value {
        if isPhotoOpen { return .record(["radius": .num(radius), "tint": .string("#000000"), "tintAlpha": .num(0.1), "appearance": .string("forceDark"), "shadow": .bool(false)]) }
        guard let look else { return .record(["radius": .num(radius), "tint": .string(""), "tintAlpha": .num(0.2), "appearance": .string(""), "shadow": .bool(false)]) }
        return .record(["radius": .num(radius), "tint": .string(look.first.withAlpha(1).hex), "tintAlpha": .num(0.55), "appearance": .string("forceDark"), "shadow": .bool(false)])
    }

    /// `headerPills` of peer.info.page.loom; `top`: where the pills start.
    func pills(top: Double) -> Value {
        var list: [Value] = [], y = top
        let p = palette(), ink = isPhotoOpen ? RGBA.white : p["text"], secondary = look == nil && !isPhotoOpen ? p["grayText"] : RGBA.white.withAlpha(0.75)
        func text(_ id: String, _ pieces: [TextPiece], x: Double, height: Double, limit: Double) -> (Value, Double) {
            let shaped = texts.shape("profile.pill." + id, pieces, maxWidth: CGFloat(limit)), w = Double(shaped.size.width), h = Double(shaped.size.height)
            return (.record(["id": .string(id), "hosted": .bool(true), "spans": shaped.spans, "x": .num(x), "y": .num(((height - h) / 2).rounded()), "w": .num(w), "h": .num(h)]), w)
        }
        func image(_ id: String, _ name: String, x: Double, w: Double, h: Double, height: Double) -> Value {
            .record(["id": .string(id), "name": .string("peerActions:pill:" + name), "x": .num(x), "y": .num(((height - h) / 2).rounded()), "w": .num(w), "h": .num(h)])
        }
        func add(_ id: String, _ w: Double, _ h: Double, _ label: String, texts: [Value], images: [Value], playing: Value = .null) {
            list.append(.record(["id": .string(id), "x": .num(((width - w) / 2).rounded(.down)), "y": .num(y), "data": .record([
                "w": .num(w), "h": .num(h), "outset": .num(0), "texts": .list(texts), "images": .list(images), "media": .list([]), "glass": glass(h / 2), "fill": .string("clear"),
                "label": .string(label), "radius": .num(h / 2), "playingMusic": playing,
            ])]))
        }
        if let song {
            func part(_ key: String, _ fallback: String) -> String { song.string(key).flatMap { $0.isEmpty ? nil : $0 } ?? fallback }
            var title = part("title", "Unknown Track"), performer = part("performer", "Unknown Performer")
            let bold = LoomShapedFont.systemFont(ofSize: 11, weight: .semibold), plain = LoomShapedFont.systemFont(ofSize: 11)
            let name = title + " - " + performer
            // One line: the performer gives way first, then the title.
            let limit = min(width, 706) - 48 - 44
            while measure(title + " - " + performer, bold).width > limit, performer.count + title.count > 8 {
                if performer.count > 4 { performer = String(performer.dropLast(performer.hasSuffix("…") ? 2 : 1)) + "…" } else { title = String(title.dropLast(title.hasSuffix("…") ? 2 : 1)) + "…" }
            }
            let (record, w) = text("music", [TextPiece(title, bold, ink), TextPiece(" - " + performer, plain, secondary)], x: 30, height: ProfilePills.musicHeight, limit: limit + 40)
            let on = userId.map { isPlayingProfile($0) } ?? false
            add("music", w + 44, ProfilePills.musicHeight, name, texts: [record], images: [image("bars", isPhotoOpen ? "musicBars.white" : "musicBars", x: 14, w: 8, h: 12, height: ProfilePills.musicHeight)],
                playing: on ? .record(["x": .num(14), "y": .num(8), "color": .string(ink.hex)]) : .null)
            y += 40
        }
        if let balance = pillBalance {
            y -= 8
            let h = ProfilePills.balanceHeight, plain = LoomShapedFont.systemFont(ofSize: 11), bold = LoomShapedFont.systemFont(ofSize: 11, weight: .semibold), small = LoomShapedFont.systemFont(ofSize: 9, weight: .semibold)
            var (whole, fraction) = WalletMoney.parts(WalletMoney.text(balance))
            if fraction.isEmpty { fraction = WalletMoney.separator }
            while fraction.count < WalletMoney.separator.count + 2 { fraction += "0" }
            let (title, titleW) = text("balanceTitle", [TextPiece(string("PeerInfo.BalanceView.Title", "Balance:"), plain, ink)], x: 8, height: h, limit: 200)
            let icon = 8 + titleW + 2
            let (amount, amountW) = text("balanceAmount", [TextPiece(whole, bold, ink), TextPiece(fraction, small, ink)], x: icon + 15, height: h, limit: 200)
            let chevron = icon + 15 + amountW + 2
            add("balance", chevron + 6 + 8, h, string("PeerInfo.BalanceView.Accessibility", "Balance: %1$@").replacingOccurrences(of: "%1$@", with: whole + fraction),
                texts: [title, amount], images: [image("icon", isPhotoOpen ? "balance.white" : "balance", x: icon, w: 14, h: 14, height: h), image("chevron", isPhotoOpen ? "chevron.white" : "chevron", x: chevron, w: 6, h: 10, height: h)])
        }
        return .list(list)
    }

    /// `headerPill` of the page.
    func tapPill(_ key: String) {
        switch key.dropFirst(ProfilePills.prefix.count) {
        case "music": perform("music")
        case "balance": perform("wallet")
        default: break
        }
    }
}
