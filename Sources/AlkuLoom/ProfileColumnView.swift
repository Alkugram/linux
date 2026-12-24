import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The profile column: the Mac's peer.info.page.loom (header, cards) with what it leaves to the host put into its slots
/// — the photo, the bar's backdrop, and under the cards the shared media: the tabs' strip over the document of the
/// chosen tab — and the bar (Back, Edit, Close) over it all.
public final class ProfileColumnView: LoomCoreView {
    let library: ProfileLibrary
    private let make: (_ document: String) -> LoomView
    public let page: LoomView
    public let bar: LoomView
    private let fill: LoomView
    private let photo: LoomView
    private let backdrop: LoomView
    let media: MediaView
    /// A bot's widget over the page (ProfileWidget.swift).
    public let widgetCard: LoomView
    /// What stands before the name and before the status (alkugram.profile.mark.loom).
    private let verifier: LoomView, level: LoomView, status: LoomView
    /// The emoji strewn round the photo of a coloured profile.
    private let pattern: LoomView
    /// The gifts round the photo, and what their song does to the page (GiftOrbit).
    public let orbit: GiftOrbit
    private let bigPhoto = ProfileBigPhoto(frame: .zero)
    private let night = ProfileNightView(frame: .zero)
    private let head: HeadView
    /// The theme in other colours (AppTheme.colored), and the window's own.
    public var themes: ((ProfileLook?) -> LoomTheme)?
    /// The profile fills the pane, with Back at the left, instead of standing beside the chat.
    public var fillsPane = false { didSet { bar.runtime.set("page", .bool(fillsPane)) } }
    /// The rating's level was clicked.
    public var onRating: (() -> Void)?

    /// The tab's document under the strip.
    final class MediaView: LoomCoreView {
        let strip: LoomView
        var content: LoomView? {
            didSet {
                guard oldValue !== content else { return }
                oldValue?.removeFromSuperview()
                if let content { addSubview(content) }
                place()
            }
        }
        init(strip: LoomView) {
            self.strip = strip
            super.init(frame: .zero)
            clipsToBounds = true
            addSubview(strip)
        }
        required init?(coder: NSCoder) { nil }
        override func setFrameSize(_ newSize: CGSize) {
            super.setFrameSize(newSize)
            place()
        }
        private func place() {
            let top = CGFloat(ProfileLibrary.stripHeight)
            strip.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top)
            strip.runtime.set("w", .num(Double(bounds.width)))
            // As wide as the cards, with their corners above (PeerMediaLoomTabsBar.contentFrame).
            let width = max(0, min(674, bounds.width - 40))
            content?.frame = CGRect(x: ((bounds.width - width) / 2).rounded(.down), y: top, width: width, height: max(0, bounds.height - top))
            content?.clipsToBounds = true
            content?.layer?.cornerRadius = 20
            for name in ["w", "width"] { content?.runtime.set(name, .num(Double(width))) }
        }
    }

    /// `make` compiles a document against the profile's libraries (`ProfileLibrary.libraryNames`) with the host text
    /// registry `library.texts.registry`.
    public init(library: ProfileLibrary, make: @escaping (_ document: String) -> LoomView) {
        self.library = library
        self.make = make
        fill = make("alkugram.backdrop")
        page = make("peer.info.page")
        photo = make("alkugram.profile.photo")
        backdrop = make("alkugram.backdrop")
        bar = make("alkugram.profile.bar")
        media = MediaView(strip: make("alkugram.profile.tabs"))
        widgetCard = make("alkugram.profile.widget")
        verifier = make("alkugram.profile.mark")
        level = make("alkugram.profile.mark")
        status = make("alkugram.profile.mark")
        pattern = make("alkugram.profile.pattern")
        orbit = GiftOrbit(page: page)
        head = HeadView([orbit.back, photo, bigPhoto, orbit.rim], photo: photo)
        super.init(frame: .zero)
        clipsToBounds = true
        for view in [fill, page, orbit.front, widgetCard, bar] { addSubview(view) }
        orbit.library = library
        orbit.onBeat = { [weak self] in self?.beat = $0 }
        orbit.onNight = { [weak self] night, pulse, lights in
            guard let self else { return }
            self.night.update(night, avatar: self.orbit.avatarFrame.offsetBy(dx: 0, dy: -self.orbit.offset), pulse: pulse, lights: lights, fallback: self.shownLook?.gradient[0] ?? .white)
        }
        bigPhoto.onReady = { [weak self] in self?.placePhoto() }
        widgetCard.isHidden = true
        widgetCard.passesThroughUnpainted = true
        page.passesThroughUnpainted = true
        // The buttons, the song and the worn gift's balloon stand over the photo, as on the Mac.
        page.aboveNativesInScrolls = true
        page.mediaFollowsScroll = true
        page.liftsContentOverMedia = true
        bar.passesThroughUnpainted = true
        backdrop.passesThroughUnpainted = true
        // It is as tall as the header: the round buttons under the photo are the page's.
        photo.passesThroughUnpainted = true
        let photo = EmbeddedView(head), backdrop = EmbeddedView(backdrop), media = EmbeddedView(media)
        let verifier = EmbeddedView(verifier), level = EmbeddedView(level), status = EmbeddedView(status), pattern = EmbeddedView(StackView([night, pattern]))
        page.media = { element, _ in
            switch element.style.image {
            case "peerHeader": return photo
            case "peerHeader:navigationBackdrop": return backdrop
            case "peerMedia": return media
            case "peerHeader:identity:left": return verifier
            case "peerHeader:identity:rating": return level
            case "peerHeader:identity:right": return status
            case "peerHeader:profilePattern": return pattern
            default: return nil
            }
        }
        page.onScroll = { [weak self] _ in self?.scrolled() }
        page.onEmit = { [weak library] name, args in if name == "headerPill" { library?.tapPill(args.first?.asString ?? "") } }
        self.level.onEmit = { [weak self] _, _ in self?.onRating?() }
        self.status.onEmit = { [weak library] _, _ in library?.perform("identity:badge") }
        library.column = self
    }

    public required init?(coder: NSCoder) { nil }

    /// The views the page takes in where it draws them. Until a profile opens they are in no view, so a new theme or
    /// language has to be given to them apart from the window's.
    public var embeddedViews: [LoomView] { LiveRestyle.loomViews(in: photo) + LiveRestyle.loomViews(in: backdrop) + LiveRestyle.loomViews(in: media) + [verifier, level, status, pattern] }

    /// The glass's fill over the page.
    public var tint: Value = .null { didSet { if shownLook == nil { for view in [bar, media.strip] { view.runtime.set("tint", tint) } } } }

    /// Views over each other, all as large as the slot they stand in.
    class StackView: LoomCoreView {
        init(_ views: [LoomCoreView]) {
            super.init(frame: .zero)
            for view in views { addSubview(view) }
        }
        required init?(coder: NSCoder) { nil }
        override func setFrameSize(_ newSize: CGSize) {
            super.setFrameSize(newSize)
            for view in subviews { view.frame = CGRect(origin: .zero, size: newSize) }
        }
        override func hitTest(_ point: CGPoint) -> LoomCoreView? { let hit = super.hitTest(point); return hit === self ? nil : hit }
    }

    /// The header's slot: the gifts behind the photo, the photo, the gifts' light on its edge.
    final class HeadView: StackView {
        private let photo: LoomCoreView, light: LoomCoreView
        init(_ views: [LoomCoreView], photo: LoomCoreView) {
            self.photo = photo
            light = views[views.count - 1]
            super.init(views)
        }
        required init?(coder: NSCoder) { nil }
        override func setFrameSize(_ newSize: CGSize) {
            let light = light.frame
            super.setFrameSize(newSize)
            self.light.frame = light
        }
        /// Only the photo takes the pointer: the gifts are taken through GiftOrbit.front.
        override func hitTest(_ point: CGPoint) -> LoomCoreView? {
            photo.hitTest(CGPoint(x: point.x - frame.minX, y: point.y - frame.minY))
        }
        /// The photo and its light grow and shrink round the photo's middle.
        func scalePhoto(_ scale: CGFloat, around c: CGPoint) {
            LoomTransaction.begin()
            LoomTransaction.setDisableActions(true)
            for view in [photo, light] {
                guard let layer = view.layer else { continue }
                let dx = c.x - layer.position.x, dy = c.y - layer.position.y
                layer.setAffineTransform(scale == 1 ? .identity : CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: dx * (1 - scale), ty: dy * (1 - scale)))
            }
            LoomTransaction.commit()
        }
    }

    /// The photo with a beat of the music, and as it goes on scrolling a coloured page.
    private var beat: CGFloat = 1 { didSet { if beat != oldValue { scalePhoto() } } }
    private var photoScale: CGFloat = 1 { didSet { if photoScale != oldValue { scalePhoto(); scaleRing() } } }
    /// The stories' ring keeps to the photo.
    private func scaleRing() { if library.hasRing { page.runtime.set("headerAvatar", library.avatarRecord(scale: Double(photoScale), loading: library.isRingLoading)) } }
    private func scalePhoto() { head.scalePhoto(beat * photoScale * pull.scale, around: CGPoint(x: orbit.avatarFrame.midX, y: orbit.avatarFrame.midY)) }

    // MARK: - The entrance of a profile with a worn collectible

    private lazy var intro = ProfileIntro { [weak self] shown in
        guard let self else { return }
        self.page.runtime.set("headerTooltip", shown ? self.library.balloon() : .null)
    }
    private var spread = 1.0
    private func playIntro() {
        guard library.wornGift != nil else { intro.hide(); return }
        guard !intro.didRun, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        orbit.enter()
        intro.run(in: page, moves: !PlatformAccessibilitySettings.reduceMotion) { [weak self] spread in
            guard let self else { return }
            self.spread = spread
            self.pattern.runtime.set("items", self.library.patternRecord(offset: self.offset, spread: spread))
        }
    }

    // MARK: - The photo opened to the page's width

    private var pull = PhotoPull()
    /// Fingers past the page's top, and the opening or closing under way (the Mac takes no other for 0.35 s).
    private var pulled: CGFloat = 0
    private var isToggling = false
    private var stopOpening: (() -> Void)?
    private var round = 0.0
    public var isPhotoOpen: Bool { library.isPhotoOpen }

    private func take(_ step: PhotoPull.Step) {
        switch step {
        case .none: break
        case .pull: scalePhoto()
        case .expand: openPhoto(true)
        case .collapse: openPhoto(false)
        }
    }

    /// setAvatarExpanded: the header takes the photo's height in 0.2 s.
    public func openPhoto(_ open: Bool, animated: Bool = true) {
        guard library.isPhotoOpen != open, !open || library.canOpenPhoto, !animated || !isToggling else { return }
        library.isPhotoOpen = open
        dressBar()
        scalePhoto()
        stopOpening?(); stopOpening = nil
        let from = library.photoOpening, roundFrom = round, to = open ? 1.0 : 0
        guard animated, window != nil, !PlatformAccessibilitySettings.reduceMotion else {
            isToggling = false
            library.photoOpening = to; round = to
            library.publishNow()
            return
        }
        isToggling = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.isToggling = false; self?.scrolled() }
        library.publishNow()
        let began = MediaClock.now()
        stopOpening = page.loomFrames(maxFps: 60) { [weak self] _ in
            guard let self else { return }
            let t = MediaClock.now() - began
            self.library.photoOpening = from + (to - from) * ProfileBigPhoto.easeOut(t / 0.2)
            self.round = roundFrom + (to - roundFrom) * ProfileBigPhoto.easeOut(t / 0.25)
            self.apply()
            if t >= 0.25 { self.stopOpening?(); self.stopOpening = nil }
        }
    }

    private func placePhoto() {
        let open = library.isPhotoOpen
        if open || library.photoOpening > 0 || round > 0 { bigPhoto.show(library.largePhoto.flatMap { library.avatars.path($0) }) } else { bigPhoto.show(nil) }
        bigPhoto.place(amount: CGFloat(library.photoOpening), round: CGFloat(round), avatar: orbit.avatarFrame, radius: orbit.avatarFrame.width / 2,
                       size: CGSize(width: Double(bounds.width), height: library.bigPhotoHeight), opening: open)
        photo.runtime.set("covered", .bool(open && bigPhoto.isReady))
        orbit.hidesRim = library.photoOpening > 0
    }

    /// Over the large photo the bar's buttons are white on dark glass.
    private func dressBar() {
        guard let theme = themes?(library.isPhotoOpen ? ProfileLook(overPhoto: library.palette()) : shownLook) else { return }
        LiveRestyle.apply(theme, to: bar)
        bar.runtime.set("tint", library.isPhotoOpen ? .list([.double(0), .double(0), .double(0), .double(0.3)]) : barTint)
    }
    private var barTint: Value { shownLook.map { let c = $0.control; return .list([.double(c.r), .double(c.g), .double(c.b), .double(c.a)]) } ?? tint }

    /// The wheel over the photo's page: true when it was only a pull.
    private func pullPhoto(_ event: LoomInputEvent) -> Bool {
        let now = event.timestamp, height = bounds.height, dy = event.scrollingDeltaY
        guard event.hasPreciseScrollingDeltas, !event.phase.isEmpty else {
            if dy != 0, !isToggling { take(PhotoPull.notch(down: dy < 0, offset: CGFloat(offset), expanded: library.isPhotoOpen, canExpand: library.canOpenPhoto)) }
            return false
        }
        var at: CGFloat { pulled > 0 ? -PhotoPull.give(pulled, height: height) : CGFloat(offset) }
        if event.phase.contains(.began) {
            pulled = 0
            take(pull.began(at: at, down: dy < 0, expanded: library.isPhotoOpen, toggling: isToggling))
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            pulled = 0
            take(pull.ended())
            return false
        }
        let past = offset <= 0 && dy > 0 && library.canOpenPhoto && !library.isPhotoOpen || pulled > 0
        if past { pulled = max(0, pulled + dy) } else { DispatchQueue.main.async { [weak self] in self?.pullChanged(at: now) } }
        if past { take(pull.changed(to: at, at: now, expanded: library.isPhotoOpen, toggling: isToggling, canExpand: library.canOpenPhoto)) }
        return past
    }
    /// After the page has moved.
    private func pullChanged(at now: TimeInterval) {
        take(pull.changed(to: CGFloat(offset), at: now, expanded: library.isPhotoOpen, toggling: isToggling, canExpand: library.canOpenPhoto))
    }

    // MARK: - The profile's colours

    private var shownLook: ProfileLook?
    private var lookViews: [LoomView] { [page, bar, strip, verifier, level, status] + (media.content.map { [$0] } ?? []) }
    /// The page takes the look of the profile shown; `force`: the window's theme changed.
    public func restyle(force: Bool = false) {
        let look = library.look
        guard force ? look != nil || shownLook != nil : look != shownLook else { return }
        shownLook = look
        guard let theme = themes?(look) else { return }
        for view in lookViews { LiveRestyle.apply(theme, to: view) }
        fill.runtime.set("color", .string(look?.edge.hex ?? "background"))
        backdrop.runtime.set("color", .string(look.map { $0.gradient[0].mixed(with: $0.edge, 0.3).hex } ?? "background"))
        for view in [bar, media.strip] { view.runtime.set("tint", barTint) }
        if library.isPhotoOpen { dressBar() }
    }

    public override func setFrameSize(_ newSize: CGSize) {
        let changed = newSize != bounds.size
        super.setFrameSize(newSize)
        for view in [fill, page, orbit.front, widgetCard, bar] { view.frame = CGRect(origin: .zero, size: newSize) }
        for view in [bar, widgetCard] {
            view.runtime.set("w", .num(Double(newSize.width)))
            view.runtime.set("h", .num(Double(newSize.height)))
        }
        photo.runtime.set("w", .num(Double(newSize.width)))
        library.width = Double(newSize.width)
        if changed { apply() }
    }

    // MARK: - The page's records

    private var searching = false
    private var laidOut = ProfileLibrary.Page()

    func apply() {
        applyWidget()
        guard library.isOpen, bounds.height > 0 else { return }
        library.look = library.makeLook()
        restyle()
        library.viewport = Double(bounds.height)
        if library.isPhotoOpen, !library.canOpenPhoto { library.isPhotoOpen = false; library.photoOpening = 0; round = 0; dressBar() }
        laidOut = library.page(viewport: Double(bounds.height))
        page.runtime.set("headerAvatar", library.avatarRecord(scale: Double(photoScale), loading: library.isRingLoading))
        page.runtime.set("headerPills", library.pills(top: laidOut.pillsTop))
        page.runtime.set("profileBackdrop", library.look.map { look in .record([
            "x": .num(0), "y": .num(0), "w": .num(Double(bounds.width)), "h": .num(Double(bounds.height)), "viewportW": .num(Double(bounds.width)), "viewportH": .num(Double(bounds.height)),
            "colors": .list(look.gradient.map { .string($0.hex) }), "nativeLighting": .bool(false), "pattern": .bool(look.pattern != 0), "hasPatternLayer": .bool(true),
        ]) } ?? .null)
        orbit.isColored = library.look != nil
        orbit.set(library.orbitGifts)
        playIntro()
        page.handle("updatePage", [.list(laidOut.rows), laidOut.header])
        showContent()
        scrolled()
        // The search field takes the keyboard when it appears.
        if library.searching != searching {
            searching = library.searching
            if searching { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in print("alkugram: profile search field focused:", self?.media.strip.focusField(id: "profile.search") ?? false) } }
        }
    }

    /// The right click that opened the last menu, on the page or in the shared media under it.
    public var menuEvent: LoomInputEvent? {
        [page.menuEvent, media.content?.menuEvent].compactMap { $0 }.max { $0.timestamp < $1.timestamp }
    }

    private var scroll: Element? { Self.scroll(page.runtime.root) }
    private var contentScroll: Element? { media.content.flatMap { Self.scroll($0.runtime.root) } }
    private static func scroll(_ element: Element) -> Element? {
        if element.kind == .scroll { return element }
        for child in element.children { if let found = scroll(child) { return found } }
        return nil
    }
    private var offset: Double { Double(scroll?.scrollOffset.y ?? 0) }
    private var maxOffset: Double { max(0, laidOut.height - Double(bounds.height)) }

    // MARK: - The tab's count under the name

    private var subtitleMove = ProfileSubtitleTransition()
    private var subtitle = ProfileLibrary.Subtitle()
    private var subtitleTab = "", subtitleText: String?, slideEnds = 0.0
    private var stopSubtitle: (() -> Void)?

    private func updateSubtitle() {
        let now = MediaClock.now(), text = library.tabStatus, moves = window != nil && !PlatformAccessibilitySettings.reduceMotion
        subtitleMove.update(distanceToPin: text == nil || library.isPhotoOpen ? nil : CGFloat(laidOut.mediaTop - offset - ProfileLibrary.barHeight), at: now, animated: moves)
        let frame = subtitleMove.frame(at: now, sameText: text == library.who().status), tabs = library.availableTabs.map(\.id)
        if frame.showsPane, moves, !subtitleMove.isAnimating(at: now), subtitle.text != nil, let old = subtitleText, let text, text != old, library.tab != subtitleTab,
           let from = tabs.firstIndex(of: subtitleTab), let to = tabs.firstIndex(of: library.tab) {
            subtitle.old = old; subtitle.direction = to > from ? 1 : -1; subtitle.serial += 1
            slideEnds = now + 0.4
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.41) { [weak self] in self?.scrolled(); LoomTransaction.flush() }
        } else if now >= slideEnds || !frame.showsPane { subtitle.old = nil }
        subtitleTab = library.tab; subtitleText = text
        subtitle.text = frame.showsPane ? text : nil
        subtitle.opacity = Double(frame.opacity); subtitle.offset = Double(frame.offsetY)
        if subtitleMove.isAnimating(at: now) {
            if stopSubtitle == nil { stopSubtitle = page.loomFrames(maxFps: 60) { [weak self] _ in self?.scrolled() } }
        } else { stopSubtitle?(); stopSubtitle = nil }
    }

    /// The name and status move with the page and stop in the bar; the bar gets a backdrop then.
    private func scrolled() {
        guard library.isOpen else { return }
        verifier.runtime.set("side", .num(20)); verifier.runtime.set("media", .string(library.verifierImage))
        level.runtime.set("image", .string(library.ratingImage)); level.runtime.set("label", .string(library.ratingLabel))
        let mark = library.badge()
        status.runtime.set("side", .num(20)); status.runtime.set("tappable", .bool(mark?.tappable ?? false))
        status.runtime.set("media", .string(mark?.isMedia == true ? mark?.image ?? "" : "")); status.runtime.set("label", .string(mark?.label ?? ""))
        let side = library.hasRing ? 114.0 : 120
        orbit.avatarFrame = CGRect(x: (Double(bounds.width) - side) / 2, y: 82 - side / 2, width: side, height: side)
        orbit.offset = CGFloat(offset)
        // PeerInfoHeaderStack.giftCollapseFraction: gone when the name reaches the bar.
        orbit.update(fraction: CGFloat(widgetCard.isHidden && !library.isPhotoOpen && library.kind != .bot ? max(0, offset) / max(1, library.nameCenter - ProfileLibrary.barHeight / 2) : 1))
        // The Mac's photoFraction: on a coloured page the photo shrinks away with the header.
        photoScale = library.look == nil || library.isPhotoOpen ? 1 : CGFloat(1 - min(1, max(0, offset) / max(1, laidOut.headerHeight)))
        placePhoto()
        if library.isPhotoOpen, !isToggling, offset > 30 { DispatchQueue.main.async { [weak self] in self?.openPhoto(false) } }
        pattern.runtime.set("items", library.patternRecord(offset: offset, spread: spread))
        updateSubtitle()
        page.runtime.set("inlineHeaderIdentity", library.identity(offset: offset, subtitle: subtitle))
        // navigationBackdropAlpha: over the last 72 points before the name stops in the bar; over the large photo dark, at once.
        let alpha = library.isPhotoOpen ? min(1, max(0, offset) / 24) : library.backdropAlpha(offset: offset), shown = alpha > 0
        if library.isPhotoOpen != backdropIsDark {
            backdropIsDark = library.isPhotoOpen
            backdrop.runtime.set("color", .string(backdropIsDark ? "#0000002e" : shownLook.map { $0.gradient[0].mixed(with: $0.edge, 0.3).hex } ?? "background"))
        }
        LoomTransaction.begin()
        LoomTransaction.setDisableActions(true)
        backdrop.layer?.opacity = Float(alpha)
        LoomTransaction.commit()
        page.runtime.set("navigationBackdrop", !shown ? .null : .record([
            "x": .num(0), "y": .num(0), "w": .num(Double(bounds.width)), "h": .num(ProfileLibrary.barHeight),
        ]))
    }

    /// How far the page and the list in it are scrolled.
    var scrollState: (page: Double, content: Double) { (offset, Double(contentScroll?.scrollOffset.y ?? 0)) }
    /// Where a profile that comes back is to stand, once its page is as tall as it was.
    var wantedScroll: (page: Double, content: Double)?
    /// After the rows have their sizes; true when something moved.
    func placeWantedScroll() -> Bool {
        guard let wanted = wantedScroll else { return false }
        let before = scrollState
        if wanted.page > 0 { scrollPage(to: min(wanted.page, maxOffset)) }
        if wanted.content > 0, let view = media.content, let scroll = contentScroll { view.scroll(scroll, by: CGFloat(wanted.content) - scroll.scrollOffset.y) }
        let now = scrollState
        if abs(now.page - wanted.page) < 1, abs(now.content - wanted.content) < 1 { wantedScroll = nil }
        return now != before
    }

    private var backdropIsDark = false

    /// Another profile: from the top, its tab's document made anew.
    func reset() {
        wantedScroll = nil
        intro.reset(); spread = 1
        stopSubtitle?(); stopSubtitle = nil
        subtitleMove = ProfileSubtitleTransition(); subtitle = ProfileLibrary.Subtitle(); subtitleTab = ""; subtitleText = nil
        stopOpening?(); stopOpening = nil
        pulled = 0; pull = PhotoPull(); round = 0; library.photoOpening = 0
        if library.isPhotoOpen { library.isPhotoOpen = false; dressBar() }
        bigPhoto.show(nil)
        orbit.reset()
        scrollPage(to: 0)
        shownTab = ""
        media.content = nil
    }

    private func scrollPage(to y: Double) {
        guard let scroll else { return }
        page.scroll(scroll, by: CGFloat(y) - scroll.scrollOffset.y)
    }
    func scrollContentToTop(animated: Bool = false) {
        guard let view = media.content, let scroll = contentScroll else { return }
        if animated { view.scroll(scroll, toOffset: 0, animated: true); return }
        view.scroll(scroll, by: -scroll.scrollOffset.y)
    }
    /// Brings the shared media up under the bar.
    public func showMedia() { scrollPage(to: min(maxOffset, laidOut.mediaTop - ProfileLibrary.barHeight)) }

    // MARK: - Shared media

    private var shownTab = ""
    private var documents: [String: LoomView] = [:]

    static func document(_ tab: String) -> String? {
        switch tab {
        case "": return nil
        case "media", "gifs": return "peermedia.photos"
        case "members": return "peerinfo.groupmembers"
        case "common": return "profile.groupsincommon"
        case "similar": return "channel.similar"
        case "similarBots": return "peerinfo.similarbots"
        case "stories": return "alkugram.profile.grid"
        case "gifts": return "stars.peer_gifts"
        default: return "peermedia.list"
        }
    }

    private func showContent() {
        guard shownTab != library.tab else { return }
        shownTab = library.tab
        guard let name = Self.document(library.tab) else { media.content = nil; return }
        // A new view for every tab: its scroll offset and states are the tab's own.
        let view = make(name)
        if name == "channel.similar" { view.runtime.set("transparent", .bool(true)) }
        if name == "peerinfo.similarbots" { view.runtime.set("inProfile", .bool(true)) }
        if shownLook != nil, let theme = themes?(shownLook) { LiveRestyle.apply(theme, to: view) }
        media.content = view
    }
    public var content: LoomView? { media.content }
    public var strip: LoomView { media.strip }
    public var photoView: LoomView { photo }

    // MARK: - The wheel

    /// The page scrolls first, down to the shared media under the bar; then the list in it. Back up, the list first.
    public func route(_ event: LoomInputEvent) -> Bool {
        wantedScroll = nil
        guard library.isOpen, !isHidden, window != nil, let scroll else { return false }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return false }
        if !widgetCard.isHidden { widgetCard.scrollWheel(with: event); return true }
        if pullPhoto(event) { return true }
        let down = event.scrollingDeltaY < 0
        if let content = media.content, let inner = contentScroll, down ? offset >= maxOffset - 0.5 : inner.scrollOffset.y > 0.5 {
            content.scrollWheel(with: event, scrolling: inner)
        } else {
            page.scrollWheel(with: event, scrolling: scroll)
        }
        return true
    }
}
