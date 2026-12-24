import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// What a gift's collectibles may look like: every model, backdrop and symbol, to try together (the Mac's
/// StarGift_ModelBuilderController). The choosing is stars.gift_model_builder.loom's own.
final class GiftTraits {
    enum Section: Int { case models, backdrops, symbols }

    let title: String, unique: TDObject?, section: Section, onlyCrafted: Bool
    private let seed = Int.random(in: 1...1_000_000)
    private(set) var all: [TDObject]?
    /// What stands at each place of the document's lists.
    private(set) var models: [TDObject] = [], backdrops: [TDObject] = [], symbols: [TDObject] = []
    /// Told when a symbol's picture has arrived or the lists have an order.
    var waiting: [() -> Bool] = []

    init(title: String, unique: TDObject?, section: Section, onlyCrafted: Bool) {
        (self.title, self.unique, self.section, self.onlyCrafted) = (title, unique, section, onlyCrafted)
    }

    func load(_ answer: TDObject) { all = answer.objects("models") + answer.objects("backdrops") + answer.objects("symbols") }

    private static func kind(_ trait: TDObject) -> String { trait.type == "upgradedGiftModel" ? "model" : trait.type == "upgradedGiftBackdrop" ? "backdrop" : "pattern" }

    /// giftModelBuilder.state
    var record: Value {
        guard let all else { return .record(["ready": .bool(true), "isLoading": .bool(true), "title": .string(title), "attributes": .list([])]) }
        let preset = unique.map { gift in
            Value.list([("model", "model"), ("backdrop", "backdrop"), ("symbol", "pattern")].compactMap { part, kind in gift.object(part).map { .record(["kind": .string(kind), "name": .string($0.string("name") ?? "")]) } })
        }
        return .record([
            "ready": .bool(true), "isLoading": .bool(false), "title": .string(title), "modeOverride": .null, "initialSection": .int(section.rawValue), "onlyCraftedModels": .bool(onlyCrafted), "seed": .int(seed),
            "preset": preset ?? .null, "overrides": .null,
            "attributes": .list(all.enumerated().map { index, trait in
                let kind = Self.kind(trait)
                return .record([
                    "assetIndex": .int(index), "crafted": kind == "model" ? .bool(trait.bool("is_crafted")) : .null, "kind": .string(kind), "name": .string(trait.string("name") ?? ""),
                    "rarity": GiftRarity(trait.object("rarity")).value, "tint": GiftArt.Look(TDObject(["@type": "upgradedGift", "backdrop": trait.fields])).map { .string($0.center.hex) } ?? .null,
                ])
            }),
        ])
    }

    /// The document put them into its order: the user's gift's own first.
    func order(_ lists: [Value]) {
        func traits(_ index: Int) -> [TDObject] {
            guard let all, lists.indices.contains(index) else { return [] }
            return (lists[index].asList ?? []).compactMap { item in
                guard case let .record(fields) = item, let at = fields["assetIndex"]?.asInt, all.indices.contains(at) else { return nil }
                return all[at]
            }
        }
        (models, backdrops, symbols) = (traits(0), traits(1), traits(2))
        arrived()
    }

    /// A backdrop with a symbol, as a collectible of its own.
    func look(_ backdrop: Int, _ symbol: Int) -> TDObject? {
        guard backdrops.indices.contains(backdrop), symbols.indices.contains(symbol) else { return nil }
        let (b, s) = (backdrops[backdrop], symbols[symbol])
        return TDObject(["@type": "upgradedGift", "id": "trait-\(b.int("id") ?? 0)-\(s.object("sticker")?.object("sticker")?.int("id") ?? 0)", "backdrop": b.fields, "symbol": s.fields])
    }

    /// Those who wait look again; who has what it needs waits no more.
    func arrived() {
        let old = waiting
        waiting = []
        waiting = old.filter { !$0() } + waiting
    }
}

extension StarsLibrary {
    /// `regular`: the gift the collectibles are made of; `unique`: the one whose traits are shown first.
    func openTraits(regular: Int64, title: String, unique: TDObject? = nil, section: GiftTraits.Section = .models) {
        guard regular != 0 else { return }
        var crafted = false
        if let unique, case .permille = GiftRarity(unique.object("model")?.object("rarity")) { crafted = false } else if unique != nil { crafted = true }
        let traits = GiftTraits(title: title, unique: unique, section: section, onlyCrafted: crafted)
        let modal = open("stars.gift_model_builder", libraries: ["giftModelBuilder"], implement: { [weak self] libraries in
            guard let self else { return }
            self.source(libraries, "giftModelBuilder.state") { _ in traits.record }
            self.action(libraries, "giftModelBuilder.setAssetOrder") { me, args, _ in
                traits.order(args)
                for (index, model) in traits.models.enumerated() { me.emoji.register("giftTileSticker:m:\(index)", model.object("sticker"), isGift: true) }
                for (index, symbol) in traits.symbols.enumerated() { me.emoji.register("giftTileSticker:s:\(index)", symbol.object("sticker").map(Self.repainted), isGift: true) }
                traits.arrived()
            }
        })
        guard let modal else { return }
        modal.view.images = GiftTraitTiles(art, traits, modal.view.images)
        let layers = modal.view.hostedLayers
        modal.view.hostedLayers = { [weak self] element in
            guard let self else { return nil }
            let name = element.style.image
            if name == "giftHeaderBg" { return GiftTraitHeader(self.art, traits) }
            if name == "giftHeroSticker" { return GiftTraitHero(self.emoji, traits) }
            if name.hasPrefix("giftTileSticker:s:") { return WhiteSticker(self.emoji.makeLayer()) }
            return name.hasPrefix("giftTileSticker:") ? self.emoji.makeLayer() : layers?(element)
        }
        let redraw = art.onChange
        art.onChange = { [weak traits] in redraw(); traits?.arrived() }
        account.client.send(TDObject("getUpgradedGiftVariants", ["regular_gift_id": String(regular), "return_upgrade_models": true, "return_craft_models": true])) { [weak self, weak modal] answer in
            guard let self, let modal else { return }
            guard answer.type == "giftUpgradeVariants" else {
                modal.finish(nil)
                return self.modals.toast(self.strings("UnknownError"))
            }
            traits.load(answer)
            self.setNeedsUpdate()
        }
    }

    /// The Mac paints a symbol white whatever its file says of itself.
    private static func repainted(_ sticker: TDObject) -> TDObject {
        var fields = sticker.fields
        fields["full_type"] = ["@type": "stickerFullTypeCustomEmoji", "custom_emoji_id": "0", "needs_repainting": true] as [String: Any]
        return TDObject(fields)
    }
}

/// The tiles' backdrops and the header's button.
private final class GiftTraitTiles: LoomImageSource {
    private static let tile = "giftTileBg:", icon = "giftBuilderIcon:"
    let art: GiftArt, traits: GiftTraits, fallback: LoomImageSource?
    init(_ art: GiftArt, _ traits: GiftTraits, _ fallback: LoomImageSource?) { (self.art, self.traits, self.fallback) = (art, traits, fallback) }

    private func isMine(_ name: String) -> Bool { name.hasPrefix(Self.tile) || name.hasPrefix(Self.icon) }

    func handles(_ name: String) -> Bool { isMine(name) || fallback?.handles(name) == true }
    func appliesTransforms(_ name: String) -> Bool { !isMine(name) && fallback?.appliesTransforms(name) == true }
    func contentIdentity(_ name: String) -> String { isMine(name) ? name : fallback?.contentIdentity(name) ?? name }
    func imageSize(_ name: String, scale: CGFloat) -> CGSize? { isMine(name) ? nil : fallback?.imageSize(name, scale: scale) }
    func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (LoomCGImage?, Bool) -> Void) -> LoomImageRequest? {
        guard isMine(name) else { return fallback?.loadImage(name, size: size, scale: scale, update: update) }
        guard name.hasPrefix(Self.tile) else { update(art.image(name), false); return nil }
        let parts = name.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { update(nil, false); return nil }
        /// Whether the symbol is on it already.
        let draw = { [art, traits] () -> Bool in
            guard let look = traits.look(parts[0], parts[1]) else { return false }
            let picture = art.backdrop(look, .item, width: 109, height: 100, centerY: 45, radius: 14)
            update(art.image(picture), false)
            return picture.hasSuffix(":1") || look.object("symbol")?.object("sticker") == nil
        }
        guard !draw() else { return nil }
        var isWanted = true
        traits.waiting.append { !isWanted || draw() }
        return LoomImageRequest { isWanted = false }
    }
    func loadImage(_ name: String, size: CGSize, scale: CGFloat, options: LoomImageOptions, update: @escaping (LoomCGImage?, Bool) -> Void) -> LoomImageRequest? {
        isMine(name) ? loadImage(name, size: size, scale: scale, update: update) : fallback?.loadImage(name, size: size, scale: scale, options: options, update: update)
    }
}

/// A symbol on its backdrop.
private final class WhiteSticker: LoomHostedLayer {
    private let sticker: StickerLayer
    init(_ sticker: StickerLayer) { self.sticker = sticker }
    var layer: LoomCALayer { sticker.layer }
    var playsMedia: Bool { true }
    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        sticker.show(element.style.image, size: size, scale: scale, tint: LoomCGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    }
    func setPlayable(_ playable: Bool) { sticker.setPlayable(playable) }
}

/// The model in the header: the next one takes the place of the last once its picture is here.
final class GiftTraitHero: LoomHostedLayer {
    let layer = LoomCALayer()
    private let emoji: CustomEmoji, traits: GiftTraits
    private var name = "", playable = false
    private(set) var current: StickerLayer?, pending: StickerLayer?
    private var outgoing: StickerLayer?

    init(_ emoji: CustomEmoji, _ traits: GiftTraits) { (self.emoji, self.traits) = (emoji, traits) }
    var playsMedia: Bool { true }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        show(Int(element.style.value), size: size, scale: scale)
    }

    func show(_ index: Int, size: CGSize, scale: CGFloat) {
        let name = "giftTileSticker:m:\(index)", place = CGRect(origin: .zero, size: size)
        guard size.width > 0, size.height > 0, traits.models.indices.contains(index) else { return }
        if name == self.name {
            for sticker in [current, pending] { sticker?.layer.frame = place; sticker?.show(name, size: size, scale: scale, tint: nil) }
            return
        }
        self.name = name
        pending?.onPicture = nil
        pending?.layer.removeFromSuperlayer()
        outgoing?.layer.removeFromSuperlayer()
        (pending, outgoing) = (nil, nil)
        let next = emoji.makeLayer()
        next.layer.frame = place
        layer.addSublayer(next.layer)
        next.setPlayable(playable)
        guard let last = current else {
            current = next
            return next.show(name, size: size, scale: scale, tint: nil)
        }
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        next.layer.opacity = 0
        LoomCATransaction.commit()
        pending = next
        next.onPicture = { [weak self, weak next] in
            guard let self, let next, self.pending === next else { return }
            next.onPicture = nil
            self.pending = nil
            self.reveal(next, instead: last)
        }
        next.show(name, size: size, scale: scale, tint: nil)
    }

    private func reveal(_ next: StickerLayer, instead last: StickerLayer) {
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        (current, outgoing) = (next, last)
        next.layer.opacity = 1
        last.layer.opacity = 0
        LoomCATransaction.commit()
        last.setPlayable(false)
        Motion.fade(last.layer, from: 1, to: 0, seconds: 0.22)
        Motion.fade(next.layer, from: 0, seconds: 0.3)
        if Motion.allowed {
            last.layer.add(Motion.animation("transform.scale", from: 1, to: 0.86, seconds: 0.22), forKey: "motion.scale")
            // makeSpringBounceAnimation, all of it in 0.6 seconds.
            let spring = LoomCASpringAnimation(keyPath: "transform.scale")
            (spring.mass, spring.stiffness, spring.damping, spring.initialVelocity) = (5, 900, 88, 0)
            (spring.fromValue, spring.toValue) = (NSNumber(value: 0.8), NSNumber(value: 1.0))
            spring.duration = spring.settlingDuration
            spring.speed = Float(spring.duration / 0.6)
            next.layer.add(spring, forKey: "motion.scale")
            Motion.move(next.layer, y: 12, seconds: 0.5, .spring)
        }
        Motion.after(0.22) { [weak self, weak last] in
            guard let self, let last, self.outgoing === last else { return }
            last.layer.removeFromSuperlayer()
            self.outgoing = nil
        }
    }

    func setPlayable(_ playable: Bool) {
        self.playable = playable
        current?.setPlayable(playable)
        pending?.setPlayable(playable)
    }
}

/// The header's backdrop: other colours spread from the gift, another symbol gives a beat.
final class GiftTraitHeader: LoomHostedLayer {
    static let seconds = 0.9, feather = 70.0, middle = 104.0
    let layer = LoomCALayer()
    private let art: GiftArt, traits: GiftTraits
    private var key = -1, turn = 0, size = CGSize.zero, scale: CGFloat = 0
    private var colors: [RGBA] = [], symbol: Int64?
    private(set) var stack: [LoomCALayer] = []

    init(_ art: GiftArt, _ traits: GiftTraits) {
        (self.art, self.traits) = (art, traits)
        layer.masksToBounds = true
    }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) { show(Int(element.style.value), size: size, scale: scale) }

    func show(_ key: Int, size: CGSize, scale: CGFloat) {
        guard size.width > 0, size.height > 0, key != self.key || size != self.size || scale != self.scale, let look = traits.look(key / 10_000, key % 10_000) else { return }
        (self.key, self.size, self.scale) = (key, size, scale)
        turn += 1
        let turn = turn, isFirst = stack.isEmpty
        // The first is seen at once and its symbols when they are here; another waits for them.
        let show = { [weak self] () -> Bool in
            guard let self, self.turn == turn else { return true }
            let isReady = self.art.hasSymbol(look)
            if isReady || isFirst { self.reveal(look, animated: !isFirst) }
            return isReady
        }
        if !show() { traits.waiting.append(show) }
    }

    private func reveal(_ gift: TDObject, animated: Bool) {
        guard let look = GiftArt.Look(gift), let picture = art.parts(look, width: size.width, height: size.height, centerY: Self.middle) else { return }
        let colors = [look.center, look.edge, look.pattern], symbol = look.symbol?.object("sticker")?.int("id")
        let spreads = colors != self.colors, beats = symbol != self.symbol
        (self.colors, self.symbol) = (colors, symbol)
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        let next = LoomCALayer(), marks = LoomCALayer()
        next.frame = CGRect(origin: .zero, size: size)
        next.contentsScale = scale
        next.contents = picture.back
        // It grows from the gift's middle.
        marks.bounds = next.bounds
        marks.anchorPoint = CGPoint(x: 0.5, y: Self.middle / size.height)
        marks.position = CGPoint(x: size.width / 2, y: Self.middle)
        marks.contentsScale = scale
        marks.contents = picture.marks
        next.addSublayer(marks)
        layer.addSublayer(next)
        stack.append(next)
        while stack.count > 3 { stack.removeFirst().removeFromSuperlayer() }
        guard animated, Motion.allowed else {
            LoomCATransaction.commit()
            return finish(next)
        }
        if spreads {
            let far = hypot(size.width / 2, max(Self.middle, size.height - Self.middle)), radius = (far + Self.feather) / 0.78
            let mask = LoomCALayer(), growth = LoomCAKeyframeAnimation(keyPath: "transform.scale")
            mask.contents = Self.disc
            mask.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
            mask.position = CGPoint(x: size.width / 2, y: Self.middle)
            growth.values = (0...30).map { NSNumber(value: max(0.001, 1 - pow(1 - Double($0) / 30, 2))) }
            growth.duration = Self.seconds
            mask.add(growth, forKey: "gift.reveal")
            next.mask = mask
        } else {
            Motion.fade(next, from: 0, seconds: 0.25)
        }
        if beats {
            let beat = LoomCAKeyframeAnimation(keyPath: "transform.scale")
            beat.values = [1, 1.14, 1].map { NSNumber(value: $0) }
            beat.keyTimes = [0, 0.45, 1].map { NSNumber(value: $0) }
            beat.timingFunctions = [LoomCAMediaTimingFunction(name: .easeOut), LoomCAMediaTimingFunction(name: .easeInEaseOut)]
            beat.duration = 0.4
            marks.add(beat, forKey: "gift.beat")
        }
        LoomCATransaction.commit()
        Motion.after(spreads ? Self.seconds : 0.25) { [weak self, weak next] in if let next { self?.finish(next) } }
    }

    /// It covers those below.
    private func finish(_ next: LoomCALayer) {
        guard let index = stack.firstIndex(where: { $0 === next }) else { return }
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        next.mask = nil
        for old in stack.prefix(index) { old.removeFromSuperlayer() }
        stack.removeFirst(index)
        LoomCATransaction.commit()
    }

    /// White up to 78 % of its radius, then thinner.
    private static let disc: LoomCGImage? = {
        let side = 128
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let far = hypot(Double(x) + 0.5 - 64, Double(y) + 0.5 - 64) / 64, alpha = UInt8((max(0, min(1, (1 - far) / 0.22)) * 255).rounded())
                for part in 0..<4 { pixels[(y * side + x) * 4 + part] = alpha }
            }
        }
        return LoomCGImage.bgra(pixels, width: side, height: side)
    }()
}
