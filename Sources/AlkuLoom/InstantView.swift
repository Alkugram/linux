import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// One article of the Instant View window: its page from TDLib, the record its document draws (InstantPageBuilder),
/// its links, pictures, sound and scrolling. The Mac's InstantPageSession over the same document.
public final class InstantArticle {
    public let id: String
    /// The address as it was opened, without its anchor.
    public let url: String
    public private(set) var title: String
    public private(set) var site: String
    public private(set) var page: TDObject?
    public private(set) var document = InstantPageDocument()
    public private(set) var progress: Double = 0
    public private(set) var scrolled = false
    var onChange: (() -> Void)?

    let anchor: String
    private unowned let reader: InstantView
    private var width: CGFloat = 720
    private var sinks: [UUID: (Value) -> Void] = [:]
    private var audioSinks: [UUID: (Value) -> Void] = [:]
    private var rebuilding = false
    private var player: SoundPlayer?
    private var playing: (id: String, waiting: Bool)?
    public weak var view: LoomView? { didSet { watchScroll(oldValue) } }
    private var scrollObserver: Int?

    init(_ reader: InstantView, url: String, title: String, site: String) {
        id = UUID().uuidString
        let parts = InstantPageBuilder.split(url)
        self.url = parts.base
        anchor = parts.anchor
        self.reader = reader
        self.title = title
        self.site = site.isEmpty ? URLComponents(string: parts.base)?.host ?? "" : site
    }

    deinit { MediaClock.shared.remove(self) }

    /// Asks for the page; `done(false)` when Telegram has none for the address.
    func load(_ done: @escaping (Bool) -> Void) {
        progress = 0.07
        reader.account.client.send(TDObject("getWebPageInstantView", ["url": url, "only_local": false])) { [weak self] page in
            guard let self else { return }
            guard page.type == "webPageInstantView" else { done(false); return }
            self.page = page
            if self.title.isEmpty { self.title = Self.title(of: page) }
            self.rebuild()
            done(true)
        }
    }

    static func title(of page: TDObject) -> String {
        page.objects("blocks").first { $0.type == "pageBlockTitle" }.map { InstantPageBuilder.plainText($0.object("title")) } ?? ""
    }

    func rebuild() {
        let builder = InstantPageBuilder(style: reader.style, strings: reader.strings, width: width, texts: reader.texts) { [weak reader] in reader?.path($0) != nil }
        document = builder.build(page, url: url, title: title, site: site, anchor: anchor)
        for (id, picture) in document.pictures { reader.note(id, picture.file, picture.mini) }
        for sink in sinks.values { sink(document.record) }
        onChange?()
    }

    /// Several pictures that come together redraw the page once.
    func setNeedsRebuild() {
        guard !rebuilding else { return }
        rebuilding = true
        DispatchQueue.main.async { [weak self] in
            self?.rebuilding = false
            self?.rebuild()
        }
    }

    // MARK: Scrolling

    private func watchScroll(_ old: LoomView?) {
        guard view !== old else { return }
        if let scrollObserver { old?.removeScrollObserver(scrollObserver) }
        scrollObserver = view?.addScrollObserver { [weak self] scroll in
            guard let self, scroll === self.view?.firstScroll() else { return }
            let now = scroll.scrollOffset.y > 0
            if now != self.scrolled { self.scrolled = now; self.onChange?() }
        }
    }

    func scroll(by delta: CGFloat) {
        guard let view, let scroll = view.firstScroll() else { return }
        view.scroll(scroll, toOffset: scroll.scrollOffset.y + delta, animated: true)
    }

    public func scroll(toBlock block: String, offset: CGFloat, animated: Bool) {
        guard let view, let scroll = view.firstScroll() else { return }
        guard !block.isEmpty else { view.scroll(scroll, toOffset: 0, animated: animated); return }
        view.updateNow()
        func top() -> CGFloat? {
            view.element(id: block).map { view.absoluteFrame($0).minY - view.absoluteFrame(scroll).minY + scroll.scrollOffset.y }
        }
        if let y = top() { view.scroll(scroll, toOffset: y + offset, animated: animated); return }
        // Not built yet: the list goes to its row, then the exact place is known.
        view.scrollList(to: .string(block), offset: -offset)
        view.updateNow()
        if let y = top() { view.scroll(scroll, toOffset: y + offset, animated: false) }
    }

    // MARK: Sound

    func toggle(_ audio: String) {
        if playing?.id == audio, let player {
            if player.isPlaying { player.pause() } else { if player.ended { player.seek(0) }; player.play() }
            sendAudio()
            return
        }
        guard let file = document.audio[audio] else { return }
        stopSound()
        playing = (audio, true)
        sendAudio()
        reader.fetch(file) { [weak self] path in
            guard let self, self.playing?.id == audio else { return }
            guard let path, let player = SoundPlayer(path: path) else { self.stopSound(); return }
            self.player = player
            self.playing?.waiting = false
            player.play()
            var last = -1.0
            MediaClock.shared.add(self) { [weak self] now in
                guard let self, now - last > 0.2 || self.player?.ended == true else { return }
                last = now
                if self.player?.ended == true { self.stopSound() } else { self.sendAudio() }
            }
            self.sendAudio()
        }
    }

    func seek(_ audio: String, _ progress: Double) {
        guard playing?.id == audio, let player, player.duration > 0 else { return }
        player.seek(min(max(0, progress), 1) * player.duration)
        sendAudio()
    }

    func stopSound() {
        player?.pause()
        player = nil
        playing = nil
        MediaClock.shared.remove(self)
        sendAudio()
    }

    private var audioState: Value {
        guard let playing else { return .null }
        let duration = player?.duration ?? 0
        return .record(["id": .string(playing.id), "playing": .bool(playing.waiting || player?.isPlaying == true),
                        "progress": .double(duration > 0 ? min(1, (player?.position ?? 0) / duration) : 0), "clock": .null, "fetching": .double(0)])
    }

    private func sendAudio() { for sink in audioSinks.values { sink(audioState) } }

    // MARK: The document's functions

    func install(into libraries: LoomLibraries) {
        libraries.implementSource("instantPage.document") { [weak self] _, call, emit in
            guard let self else { return {} }
            if let view = call.origin as? LoomView { self.view = view }
            let id = UUID()
            self.sinks[id] = emit
            if self.page != nil { emit(self.document.record) }
            return { [weak self] in self?.sinks[id] = nil }
        }
        libraries.implementSource("instantPage.syncViewport") { [weak self] args, call, emit in
            if let view = call.origin as? LoomView { self?.view = view }
            let next = CGFloat(args.first?.asDouble ?? 720)
            if let self, next > 0, abs(next - self.width) > 0.5 {
                self.width = next
                if self.page != nil { self.setNeedsRebuild() }
            }
            emit(.num(next))
            return {}
        }
        libraries.implementSource("instantPage.audio") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.audioSinks[id] = emit
            emit(self.audioState)
            return { [weak self] in self?.audioSinks[id] = nil }
        }
        // Pictures come by themselves; a small preview stands for one on its way.
        libraries.implementSource("instantPage.mediaStatus") { _, _, emit in emit(.record([:])); return {} }
        libraries.implement("instantPage.containsRTL") { .bool(InstantPageBuilder.containsRTL($0.first?.asString ?? "")) }
        libraries.implement("instantPage.parseLink") { args in
            let parts = InstantPageBuilder.split(args.first?.asString ?? "")
            return .record(["base": .string(parts.base), "anchor": .string(parts.anchor)])
        }
        func record(_ value: Value?) -> [String: Value] {
            var out: [String: Value] = [:]
            if case .record(let fields)? = value { for (key, value) in fields { out[key] = value } }
            return out
        }
        libraries.implement("instantPage.mergeDetails") { args in .record(LoomRecord(record(args.last).merging(record(args.first)) { $1 })) }
        libraries.implement("instantPage.withDetailsExpanded") { args in
            var out = record(args.first)
            for index in args.last?.asList ?? [] { out["\(index.asInt ?? 0)"] = .bool(true) }
            return .record(LoomRecord(out))
        }
        func action(_ name: String, _ body: @escaping (InstantArticle, [Value]) -> Void) {
            libraries.implementAction("instantPage." + name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        action("openUrl") { article, args in
            article.reader.open(link: args.first?.asString ?? "", from: article, cached: args.count > 1 && args[1].asString == "page")
        }
        action("openExternalUrl") { article, args in article.reader.onOpenOutside?(args.first?.asString ?? "") }
        action("openPeer") { article, args in if let id = args.first?.asString.flatMap(Int64.init) { article.reader.onOpenLink?("tg://user?id=\(id)") } }
        action("openMedia") { article, args in
            article.reader.openMedia(article, (args.first?.asInt ?? 0) + (args.count > 1 ? args[1].asInt ?? 0 : 0))
        }
        action("toggleAudio") { article, args in article.toggle(args.first?.asString ?? "") }
        action("seekAudio") { article, args in article.seek(args.first?.asString ?? "", args.count > 1 ? args[1].asDouble ?? 0 : 0) }
        action("scrollToBlock") { article, args in
            guard args.count > 2 else { return }
            let (block, offset, animated) = (args[0].asString ?? "", CGFloat(args[1].asDouble ?? 0), args[2] == .bool(true))
            // After the sections opened for it are laid out.
            DispatchQueue.main.async { article.scroll(toBlock: block, offset: offset, animated: animated) }
        }
        action("scrollBy") { article, args in article.scroll(by: CGFloat(args.first?.asDouble ?? 0)) }
        action("reportProgress") { article, args in article.setProgress(args.first?.asDouble ?? 1) }
        for name in ["syncChrome", "setDetailsExpanded", "expandDetails", "setWebEmbedHeight", "toggleMediaFetch"] { action(name) { _, _ in } }
    }

    func setProgress(_ value: Double) {
        guard progress != value else { return }
        progress = value
        onChange?()
    }
}

/// The Instant View window's insides: the stack of articles, the bar above them and what the articles share
/// (InstantViewWindow on the Mac). The host lays the articles' views under the bar.
public final class InstantView {
    public let account: Account
    public let strings: Strings
    public private(set) var stack: [InstantArticle] = []
    public var current: InstantArticle? { stack.last }
    public private(set) var style: InstantPageStyle
    private var palette: Palette
    private let settings: LocalSettings
    let texts = HostTexts()

    /// The stack changed: the host shows `current`'s view.
    public var onStack: (() -> Void)?
    /// The window closes.
    public var onClose: (() -> Void)?
    /// A link that is not an article: Telegram's and the web's go through the app's opener; the second opens outside only.
    public var onOpenLink: ((String) -> Void)?
    public var onOpenOutside: ((String) -> Void)?
    public var onShare: ((String) -> Void)?
    public var onMenu: ((_ items: [MenuItem], _ pick: @escaping (Int) -> Void) -> Void)?
    public var onMedia: ((_ list: [HistoryMessage], _ index: Int) -> Void)?
    /// The window is on the whole screen.
    public var fullScreen: () -> Bool = { false }
    public var onExitFullScreen: (() -> Void)?

    private var readers: [UUID: (Value) -> Void] = [:], serifs: [UUID: (Value) -> Void] = [:], finds: [UUID: (Value) -> Void] = [:]
    private lazy var finder = InstantFind { [weak self] value in for sink in self?.finds.values.map({ $0 }) ?? [] { sink(value) } }

    static let serifKey = "instantView.serif", spaceKey = "instantView.scrollBySpace"

    public init(account: Account, strings: Strings, palette: Palette, settings: LocalSettings = .shared) {
        self.account = account
        self.strings = strings
        self.palette = palette
        self.settings = settings
        style = InstantPageStyle(palette: palette, serif: settings.bool(Self.serifKey))
        CodeColors.shared.onReady { [weak self] in
            for article in self?.stack ?? [] where article.page?.json().contains("pageBlockPreformatted") == true { article.setNeedsRebuild() }
        }
    }

    // MARK: Articles

    /// Opens an address: a new window's first article, or one more on the stack. Without a page it opens as a link.
    public func open(url: String, title: String = "", site: String = "", fallback: String? = nil) {
        let article = InstantArticle(self, url: url, title: title, site: site)
        article.onChange = { [weak self] in self?.sendReader() }
        finder.close()
        current?.stopSound()
        stack.append(article)
        onStack?()
        sendReader()
        article.load { [weak self, weak article] found in
            guard let self, let article, !found, self.stack.contains(where: { $0 === article }) else { return }
            self.stack.removeAll { $0 === article }
            if self.stack.isEmpty { self.onClose?() } else { self.onStack?() }
            self.sendReader()
            self.onOpenOutside?(fallback.flatMap { $0.isEmpty ? nil : $0 } ?? url)
        }
    }

    func open(link: String, from article: InstantArticle, cached: Bool) {
        let parts = InstantPageBuilder.split(link)
        if parts.base == article.url, parts.anchor.isEmpty {
            article.scroll(toBlock: "", offset: 0, animated: true)
        } else if cached {
            open(url: link)
            article.setProgress(1)
            return
        } else {
            onOpenLink?(link)
        }
        article.setProgress(1)
    }

    public func back() {
        guard stack.count > 1 else { return }
        finder.close()
        stack.removeLast().stopSound()
        onStack?()
        sendReader()
    }

    public func closed() {
        finder.close()
        for article in stack { article.stopSound() }
        stack.removeAll()
    }

    func openMedia(_ article: InstantArticle, _ index: Int) {
        guard article.document.media.indices.contains(index) else { return }
        // The viewer shows messages: one is made of each picture, for this window only.
        let list = article.document.media.enumerated().map { offset, media in
            HistoryMessage(TDObject("message", ["id": Int64(offset + 1), "chat_id": Int64(0), "date": 0, "is_outgoing": false, "content": media.content.fields]))
        }
        onMedia?(list, index)
    }

    public func find(_ words: String) { finder.find(words, in: current?.view, strings: strings, dark: style.dark) }

    public func setPalette(_ palette: Palette) {
        self.palette = palette
        restyle()
    }

    private func restyle() {
        let next = InstantPageStyle(palette: palette, serif: settings.bool(Self.serifKey))
        guard next != style else { return }
        style = next
        images.removeAll()
        for article in stack where article.page != nil { article.rebuild() }
    }

    // MARK: Keys

    /// The document's name for a key, or nil for one it does not want.
    public static func key(_ code: Int, shift: Bool, control: Bool) -> String? {
        switch code {
        case 3 where control: return "search"
        case 5 where control: return shift ? "findPrevious" : "findNext"
        case 36: return shift ? "findShiftReturn" : "findReturn"
        case 53: return "escape"
        case 49: return shift ? "shiftSpace" : "space"
        case 126: return "up"
        case 125: return "down"
        default: return nil
        }
    }

    // MARK: The bar's functions

    private var readerState: Value {
        let article = current
        return .record(["id": .string(article?.id ?? ""), "websiteName": .string(article?.site ?? ""), "stackDepth": .int(stack.count),
                        "scrolled": .bool(article?.scrolled ?? false), "progress": .double(article?.progress ?? 0), "fullScreen": .bool(fullScreen()),
                        "spaceScroll": .bool(settings.value(Self.spaceKey) as? Bool ?? true)])
    }

    public func sendReader() { for sink in readers.values { sink(readerState) } }

    /// The libraries of an article's document.
    public func libraries(for article: InstantArticle) -> LoomLibraries {
        let libraries = Screens.declarations(["instantPage", "ui", "time"])
        article.install(into: libraries)
        return libraries
    }

    public func chromeLibraries() -> LoomLibraries {
        let libraries = Screens.declarations(["instantView", "ui"])
        func source(_ name: String, _ sinks: ReferenceWritableKeyPath<InstantView, [UUID: (Value) -> Void]>, _ value: @escaping (InstantView) -> Value) {
            libraries.implementSource("instantView." + name) { [weak self] _, _, emit in
                guard let self else { return {} }
                let id = UUID()
                self[keyPath: sinks][id] = emit
                emit(value(self))
                return { [weak self] in self?[keyPath: sinks][id] = nil }
            }
        }
        source("reader", \.readers) { $0.readerState }
        source("serif", \.serifs) { .bool($0.style.serif) }
        source("findResult", \.finds) { _ in InstantFind.idle }
        // The articles' views are the host's, laid under the bar.
        libraries.implementSource("instantView.pages") { _, _, emit in emit(.list([])); return {} }
        func action(_ name: String, _ body: @escaping (InstantView, [Value]) -> Void) {
            libraries.implementAction(name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        action("instantView.setSerif") { view, args in
            view.settings.set(Self.serifKey, args.first == .bool(true))
            view.restyle()
            for sink in view.serifs.values { sink(.bool(view.style.serif)) }
        }
        action("instantView.push") { _, _ in }
        action("instantView.back") { view, _ in view.back() }
        action("instantView.share") { view, _ in if let url = view.current?.url { view.onShare?(url) } }
        libraries.implementAction("instantView.openInBrowser") { [weak self] args, call in
            if let article = self?.current {
                self?.onOpenOutside?(article.url)
                call.send(args.first?.asString ?? "", [.string(article.id)])
            }
            call.reply()
        }
        action("instantView.scroll") { view, args in
            // Space and arrows alike move 50 points on the Mac.
            view.current?.scroll(by: args.first?.asString == "up" ? -50 : 50)
        }
        action("instantView.exitFullScreen") { view, _ in view.onExitFullScreen?() }
        action("instantView.find") { view, args in view.find(args.first?.asString ?? "") }
        action("instantView.findNext") { view, args in view.finder.navigate(backwards: args.first == .bool(true)) }
        action("instantView.closeFind") { view, _ in view.finder.close() }
        action("ui.done") { view, _ in view.onClose?() }
        libraries.implementAction("ui.menu") { [weak self] args, call in
            let event = args.first?.asString ?? ""
            let (items, ids) = SettingsUILibrary.menuItems(args.count > 1 ? args[1].asList ?? [] : [])
            self?.onMenu?(items) { index in if ids.indices.contains(index) { call.send(event, [ids[index]]) } }
            call.reply()
        }
        return libraries
    }

    // MARK: Pictures

    private var files: [Int64: (file: TDObject, mini: String?)] = [:]
    private var paths: [Int64: String] = [:]
    private var asked: Set<String> = []
    private var maps: [String: String] = [:]
    private var images: [String: LoomCGImage] = [:]
    /// Demo mode: nothing is downloaded, a picture is drawn by the history's stand-in.
    public var demoImage: ((Int64) -> LoomCGImage?)?
    public var icons: ((String) -> LoomCGImage?)?

    func note(_ id: Int64, _ file: TDObject, _ mini: String?) { files[id] = (file, mini) }

    func path(_ file: TDObject) -> String? {
        if let id = file.int("id"), let path = paths[id] { return path }
        guard let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty else { return nil }
        return path
    }

    /// A file's path, downloading it first; downloading tells nobody anything.
    func fetch(_ file: TDObject, _ done: @escaping (String?) -> Void) {
        if let path = path(file) { done(path); return }
        guard let id = file.int("id") else { done(nil); return }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 16, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] result in
            guard let self, let path = self.path(result) else { done(nil); return }
            self.paths[id] = path
            done(path)
        }
    }

    private func pictureCame() { for article in stack where article.page != nil { article.setNeedsRebuild() } }

    /// "instantPage:<file>:<0|1>", "instantPage:map:…", "instantPage:play". Asked while the picture is on screen.
    public func image(_ name: String) -> LoomCGImage? {
        if let image = images[name] { return image }
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count > 1 else { return nil }
        let image: LoomCGImage?
        if parts[1] == "play" || parts[1] == "pause" {
            image = icons?(parts[1] == "play" ? "icon.audioPlayIn" : "icon.audioPauseIn")
        } else if parts[1] == "formula", parts.count == 6, let color = RGBA(parts[2]), let size = Int(parts[3]), let room = Int(parts[4]), let source = Data(base64Encoded: parts[5]) {
            image = MathFormula.make(String(decoding: source, as: UTF8.self), size: CGFloat(size), display: true)?.fitted(CGFloat(room)).image(color: color, scale: 2)
        } else if parts[1] == "map" {
            guard let path = maps[name] else { askMap(name, parts.count > 2 ? parts[2] : ""); return nil }
            image = Self.decode(FileManager.default.contents(atPath: path))
        } else if let id = Int64(parts[1]), let entry = files[id] {
            if let path = path(entry.file) {
                image = path == "demo" ? demoImage?(id) : Self.decode(FileManager.default.contents(atPath: path))
            } else {
                if asked.insert(parts[1]).inserted { fetch(entry.file) { [weak self] path in if path != nil { self?.pictureCame() } } }
                image = entry.mini.flatMap { Data(base64Encoded: $0) }.flatMap { Self.decode($0) }
            }
        } else { return nil }
        if images.count > 80 { images.removeAll() }
        images[name] = image
        return image
    }

    private static func decode(_ data: Data?) -> LoomCGImage? {
        guard let data, let decoded = ImageCodec.decode([UInt8](data)) else { return nil }
        return LoomCGImage.bgra(decoded.bgra, width: decoded.width, height: decoded.height)
    }

    private func askMap(_ name: String, _ values: String) {
        let numbers = values.split(separator: ",").compactMap { Double($0) }
        guard numbers.count == 5, asked.insert(name).inserted else { return }
        func side(_ value: Double) -> Int { min(1024, max(16, Int(value))) }
        account.client.send(TDObject("getMapThumbnailFile", [
            "location": ["@type": "location", "latitude": numbers[0], "longitude": numbers[1], "horizontal_accuracy": 0], "zoom": min(20, max(13, Int(numbers[2]))),
            "width": side(numbers[3]), "height": side(numbers[4]), "scale": 2, "chat_id": 0,
        ])) { [weak self] file in
            guard let self, file.type == "file" else { return }
            self.fetch(file) { [weak self] path in
                guard let self, let path else { return }
                self.maps[name] = path
                // The name stays; dropping the empty picture makes the page ask again.
                self.images[name] = nil
                self.pictureCame()
            }
        }
    }
}

/// Finding words in an article (InstantPageFind): Loom's search over the rows built and not, every match lit.
final class InstantFind {
    static let idle: Value = .record(["status": .string("idle"), "index": .null, "count": .int(0)])
    private let send: (Value) -> Void
    private weak var view: LoomView?
    private var search: LoomLazyTextSearch?
    private var query = "", strings: Strings?, dark = false
    private var generation = 0
    private var selected: Int?
    private var steps: [Bool] = []
    private var reveals = false
    private var kept: LoomTextFindLocation?

    init(_ send: @escaping (Value) -> Void) { self.send = send }

    func find(_ query: String, in next: LoomView?, strings: Strings, dark: Bool) {
        self.strings = strings
        self.dark = dark
        if view !== next {
            detach()
            view = next
            _ = next?.renderedTextSnapshot()
            next?.onRenderedTextInvalidated = { [weak self] in self?.refresh() }
        }
        edit(query)
    }

    func navigate(backwards: Bool) {
        guard !query.isEmpty, view != nil else { return }
        if search == nil || search?.status == .searching { steps.append(backwards) } else if search?.status == .complete { move(backwards); select() }
    }

    func close() {
        guard view != nil || !query.isEmpty else { return }
        detach()
        view = nil
        query = ""
        kept = nil
        send(Self.idle)
    }

    private func detach() {
        generation += 1
        search?.cancel()
        search = nil
        steps = []
        selected = nil
        view?.onRenderedTextInvalidated = nil
        view?.clearFindHighlights()
    }

    private func publish(_ status: String, _ index: Int? = nil, _ count: Int = 0) {
        send(.record(["status": .string(status), "index": index.map { .int($0) } ?? .null, "count": .int(count)]))
    }

    private func edit(_ query: String, keeping: Bool = false) {
        if !keeping { kept = nil; steps = [] }
        generation += 1
        self.query = query
        search?.cancel()
        search = nil
        selected = nil
        view?.clearFindHighlights()
        guard !query.isEmpty, view != nil else { send(Self.idle); return }
        publish("searching")
        let generation = generation
        DispatchQueue.main.async { [weak self] in self?.begin(generation) }
    }

    private func begin(_ generation: Int) {
        guard generation == self.generation, let view else { return }
        view.updateNow()
        let projection = LoomTextFindProjection(localize: { [strings] key, args in strings.map { AppEnvironment(strings: $0).formatted(key, args) ?? $0(key) } }, evaluate: { name, args in
            name == "instantPage.containsRTL" ? .bool(InstantPageBuilder.containsRTL(args.first?.asString ?? "")) : nil
        })
        guard let list = view.runtime.lazyForEaches.first(where: { $0.layoutParent?.kind == .list }),
              let search = view.makeTextSearch(in: list, query: query, projection: projection) else { publish("incomplete"); return }
        self.search = search
        advance(generation)
    }

    private func advance(_ generation: Int) {
        guard generation == self.generation, let search else { return }
        search.advance(maximumRows: 4)
        switch search.status {
        case .searching: DispatchQueue.main.async { [weak self] in self?.advance(generation) }
        case .complete:
            selected = kept.flatMap { search.match(at: $0) }.flatMap { search.matches.firstIndex(of: $0) } ?? (search.matches.isEmpty ? nil : 0)
            for step in steps { move(step) }
            steps = []
            select()
        case .invalidated: edit(query, keeping: true)
        case .cancelled, .incomplete: view?.clearFindHighlights(); publish("incomplete")
        }
    }

    private func move(_ backwards: Bool) {
        guard let count = search?.matches.count, count > 0 else { return }
        selected = ((selected ?? (backwards ? 0 : -1)) + (backwards ? -1 : 1) + count) % count
    }

    private func select() {
        guard let search, search.status == .complete else { return }
        if let selected, search.matches.indices.contains(selected) {
            reveals = true
            kept = search.location(of: search.matches[selected])
            let shown = search.reveal(search.matches[selected])
            reveals = false
            guard shown != nil else {
                if !search.isCurrent { edit(query, keeping: true) } else { search.cancel(); view?.clearFindHighlights(); publish("incomplete") }
                return
            }
        }
        refresh()
    }

    private func refresh() {
        guard !reveals, let view, let search else { return }
        if !search.isCurrent { edit(query, keeping: true); return }
        guard search.status == .complete else { return }
        let snapshot = view.renderedTextSnapshot()
        let current = selected.flatMap { search.matches.indices.contains($0) ? search.renderedMatch(search.matches[$0], in: snapshot) : nil }
        if search.status == .invalidated { edit(query, keeping: true); return }
        let accent = dark ? RGBA(0.35, 0.78, 0.98, 1) : RGBA(0, 0.49, 0.9, 1)
        _ = view.setFindHighlights(snapshot.matches(query), selected: current, color: accent.withAlpha(0.18).loom, selectedColor: accent.withAlpha(0.4).loom)
        publish("complete", selected, search.matches.count)
    }
}
