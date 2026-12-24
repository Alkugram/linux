import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// What a gift may become: a model on a backdrop with a symbol, others every two and a half seconds (StarGiftNftLoomLibrary's
/// cycle).
final class GiftUpgradePreview {
    static let interval = 2.5
    let models: [TDObject], symbols: [TDObject], backdrops: [TDObject]
    private(set) var at = (model: 0, symbol: 0, backdrop: 0)
    /// How many times it has changed.
    private(set) var turns = 0
    var keepsName = true
    private var timer: Timer?

    init(_ preview: TDObject) {
        models = preview.objects("models"); symbols = preview.objects("symbols"); backdrops = preview.objects("backdrops")
    }
    deinit { timer?.invalidate() }

    /// The look of the moment, with the fields of an upgradedGift.
    var gift: TDObject {
        var fields: [String: Any] = ["@type": "upgradedGift", "id": "preview-\(at.backdrop)-\(at.symbol)"]
        for (name, list, index) in [("model", models, at.model), ("symbol", symbols, at.symbol), ("backdrop", backdrops, at.backdrop)] where list.indices.contains(index) { fields[name] = list[index].fields }
        return TDObject(fields)
    }

    func start(_ changed: @escaping () -> Void) {
        // Foundation on Linux would fire a repeating timer at once unless told when.
        guard timer == nil, models.count + symbols.count + backdrops.count > 0 else { return }
        let timer = Timer(fire: Date(timeIntervalSinceNow: Self.interval), interval: Self.interval, repeats: true) { [weak self] _ in
            self?.turn()
            changed()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    func stop() { timer?.invalidate(); timer = nil }

    func turn() {
        at = (models.indices.randomElement() ?? 0, symbols.indices.randomElement() ?? 0, backdrops.indices.randomElement() ?? 0)
        turns += 1
    }
}

/// A window's collectible backdrops: one turns into the next in 0.2 seconds instead of taking its place at once. Loom's own
/// fade of a picture's contents is not drawn on Linux, so the pictures between are made here.
final class FadingBackdrops: LoomImageSource {
    static let seconds = 0.2
    let art: GiftArt, fallback: LoomImageSource?, fades: () -> Bool
    private var last: LoomCGImage?
    init(_ art: GiftArt, _ fallback: LoomImageSource?, fades: @escaping () -> Bool) { (self.art, self.fallback, self.fades) = (art, fallback, fades) }

    private func isMine(_ name: String) -> Bool { name.hasPrefix("giftArt:") }
    func handles(_ name: String) -> Bool { isMine(name) || fallback?.handles(name) == true }
    func appliesTransforms(_ name: String) -> Bool { !isMine(name) && fallback?.appliesTransforms(name) == true }
    func contentIdentity(_ name: String) -> String { isMine(name) ? name : fallback?.contentIdentity(name) ?? name }
    func imageSize(_ name: String, scale: CGFloat) -> CGSize? { isMine(name) ? nil : fallback?.imageSize(name, scale: scale) }
    func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (LoomCGImage?, Bool) -> Void) -> LoomImageRequest? {
        guard isMine(name) else { return fallback?.loadImage(name, size: size, scale: scale, update: update) }
        let next = art.image(name), old = last
        last = next
        guard fades(), Motion.allowed, let next, let old, old !== next, Self.blend(old, next, 0) != nil else { update(next, false); return nil }
        var isWanted = true
        let start = ProcessInfo.processInfo.systemUptime, seconds = Self.seconds * Motion.slowness
        func step() {
            guard isWanted else { return }
            let part = (ProcessInfo.processInfo.systemUptime - start) / seconds
            guard part < 1 else { return update(next, false) }
            update(Self.blend(old, next, part), false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { step(); LoomTransaction.flush() }
        }
        step()
        return LoomImageRequest { isWanted = false }
    }
    func loadImage(_ name: String, size: CGSize, scale: CGFloat, options: LoomImageOptions, update: @escaping (LoomCGImage?, Bool) -> Void) -> LoomImageRequest? {
        isMine(name) ? loadImage(name, size: size, scale: scale, update: update) : fallback?.loadImage(name, size: size, scale: scale, options: options, update: update)
    }

    /// `part` of the way from one opaque picture to another of its size.
    static func blend(_ old: LoomCGImage, _ next: LoomCGImage, _ part: Double) -> LoomCGImage? {
        func bitmap(_ image: LoomCGImage) -> Bitmap? {
            guard let data = image.dataProvider?.data, data.count >= image.bytesPerRow * image.height else { return nil }
            return Bitmap(bgra: [UInt8](data), width: image.width, height: image.height, stride: image.bytesPerRow)
        }
        guard old.width == next.width, old.height == next.height, let canvas = Canvas(width: next.width, height: next.height), let from = bitmap(old), let to = bitmap(next) else { return nil }
        canvas.drawBitmap(from, .identity, alpha: 1, smooth: false)
        canvas.drawBitmap(to, .identity, alpha: part, smooth: false)
        return LoomCGImage.bgra(canvas.pixels(), width: next.width, height: next.height)
    }
}

extension StarsLibrary {
    /// The window that shows what the gift may become. `upgrade` runs with whether the sender's name stays on it.
    @discardableResult
    func openUpgrade(_ preview: TDObject, _ held: HeldGift, price: Int64, _ upgrade: @escaping (Bool) -> Void) -> Modal? {
        let show = GiftUpgradePreview(preview)
        // Every model at once, so that the next one is here when its turn comes.
        for model in show.models { _ = emoji.path(model.object("sticker")?.object("sticker")) {} }
        let modal = open("stars.gift.nft", libraries: ["starGiftNft", "giftCrafting"], implement: { [weak self] in self?.installUpgrade($0, show, held, price: price, upgrade) }, done: { show.stop() })
        guard let modal else { return nil }
        modal.view.images = FadingBackdrops(art, modal.view.images) { show.turns > 0 }
        show.start { [weak self, weak modal] in
            guard let self, modal != nil else { return show.stop() }
            self.setNeedsUpdate()
        }
        return modal
    }

    private func installUpgrade(_ libraries: LoomLibraries, _ show: GiftUpgradePreview, _ held: HeldGift, price: Int64, _ upgrade: @escaping (Bool) -> Void) {
        source(libraries, "starGiftNft.state") { [weak self] _ in self?.upgradeRecord(show, held, price: price) ?? .null }
        libraries.implementSource("giftCrafting.state") { _, _, _ in {} }
        libraries.implement("starGiftNft.originalDetails") { _ in .null }
        for name in ["trackMode", "action", "openValue", "openSender", "openAuthorMenu", "openTablePeer", "toggleProfileVisibility", "deleteOriginalInfo", "openOnSale"] {
            action(libraries, "starGiftNft." + name) { _, _, _ in }
        }
        action(libraries, "starGiftNft.showModels") { me, _, _ in me.openTraits(regular: held.gift.int("id") ?? 0, title: held.gift.string("title") ?? "") }
        action(libraries, "starGiftNft.dismiss") { _, args, call in if let event = args.first?.asString { call.send(event, []) } }
        action(libraries, "starGiftNft.toggleName") { me, _, _ in show.keepsName.toggle(); me.setNeedsUpdate() }
        action(libraries, "starGiftNft.primary") { _, _, _ in DispatchQueue.main.async { upgrade(show.keepsName) } }
        refuse(libraries, "starGiftNft", ["openCraftAbout", "startCrafting"])
        refuse(libraries, "giftCrafting", ["dismiss", "info", "models", "chance", "craft"])
    }

    /// The document's state before the gift is a collectible.
    func upgradeRecord(_ show: GiftUpgradePreview, _ held: HeldGift, price: Int64) -> Value {
        let width = 340.0, gift = show.gift, look = GiftArt.Look(gift), model = gift.object("model")?.object("sticker") ?? held.gift.object("sticker")
        emoji.register("starGiftNft:model", model, isGift: true)
        let title = strings("Gift.Upgrade.Title"), info = strings("Gift.Upgrade.Description")
        let size = measure.shape("t", [TextPiece(title, .systemFont(ofSize: 18, weight: .medium), .black)], maxWidth: width - 40).size
        let height = 30 + 100 + 20 + Double(size.height).rounded(.up) + 5 + 20 + 10
        let words = held.raw.object("text")?.string("text") ?? ""
        // Loom here gives the text of this button less room than it takes.
        let toggle = measure.shape("n", [TextPiece(strings(words.isEmpty ? "Gift.Upgrade.AddName" : "Gift.Upgrade.AddNameAndComment"), .systemFont(ofSize: 13), .black)], maxWidth: 280).size
        // "(gift) View all variants (arrow)"
        emoji.register("starGiftNft:gift", held.gift.object("sticker"), play: .first, isGift: true)
        func span(_ text: String, _ picture: String? = nil) -> Value {
            var fields: [String: Value] = ["text": .string(text), "size": .double(14), "weight": .string("medium"), "color": .string("white")]
            if let picture { fields["emoji"] = .string(picture) }
            return .record(fields)
        }
        let label = strings("StarGift.ViewAllVariants", fallback: "%1$@ View all variants >").replacingOccurrences(of: "%1$@", with: "").replacingOccurrences(of: ">", with: "›").trimmingCharacters(in: .whitespaces)
        let variants = [span("★", "starGiftNft:gift"), span("\u{a0}" + label)]
        let header: [String: Value] = [
            "height": .double(height), "titleSpans": .list([.record(["text": .string(title), "size": .double(18), "weight": .string("medium"), "color": .string("white")])]), "titleHostSpans": .list([]),
            "titleWidth": .double(Double(size.width)), "titleHeight": .double(Double(size.height)), "infoText": .string(info), "infoSpans": .null, "hasInfoLink": .bool(false), "hasAuthorMenu": .bool(false), "authorPillColor": .string(""),
            "hasVariants": .bool((held.gift.int("upgrade_variant_count") ?? 0) > 0), "variantsSpans": .list(variants), "hasOnSale": .bool(false), "onSaleCaption": .null, "onSalePillHeight": .double(20), "stacksOnSaleAboveInfo": .bool(false), "giftMessage": .null, "giftMessageHeight": .double(0),
            "backdropKey": .string(art.backdrop(gift, .header, width: width, height: height, centerY: 96)), "modelKey": .string(model == nil ? "" : "starGiftNft:model"), "modelRev": .int(show.turns), "avatarKey": .string(""), "wearTooltip": .string(""),
            "glassTint": .string(look?.center.hex ?? ""), "craftGlassTint": .string(""), "darkIcon": .bool((look?.center.lightness ?? 0) > 0.8), "showCraftButton": .bool(false), "actions": .list([]), "menuItems": .list([]),
        ]
        return .record([
            "ready": .bool(true), "mode": .string("upgrade"), "converted": .bool(false), "acceptsOnchainGift": .bool(false), "isConfirmingOnchainSale": .bool(false), "fromManualShow": .bool(false), "nameEnabled": .bool(show.keepsName),
            "hasToggle": .bool(true), "toggleHasComment": .bool(!words.isEmpty), "toggleWidth": .double(Double(toggle.width).rounded(.up) + 1), "analytics": .string("gifts.upgrade"),
            "okText": .string(price > 0 ? StarsFormat.fill(strings("Gift.Upgrade.Pay"), PaymentPrice.stars(price).words(strings)) : strings("Gift.Upgrade.Confirm")), "okHidden": .bool(false), "hasUniqueGift": .bool(false), "header": .record(header),
            "explorerLink": .string(""), "showTopBlockchainInfo": .bool(false), "showBottomBlockchainInfo": .bool(false), "showProfileVisibility": .bool(false), "profileSaved": .bool(false), "table": .record(["leftWidth": .double(80), "rows": .list([])]),
        ])
    }
}
