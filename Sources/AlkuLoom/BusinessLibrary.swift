import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// Telegram Business (branch mac8-biz): the libraries behind the Mac's business.*.loom, over TDLib. This file has what the
/// pages share, the opening hours, the location and the start page; the others are extensions of it: quick replies in
/// BusinessLibrary+Replies, automatic messages in +Messages, links in +Links, the connected bot in +Bot.
///
/// A page that is edited gets its data once, when it is opened: later answers would undo what was typed.
public final class BusinessLibrary {
    let account: Account
    let strings: Strings
    let modals: ModalHost
    let avatars: Avatars
    let emoji: CustomEmoji
    let palette: () -> Palette
    /// Opens a page over the shown one.
    public var push: (_ document: String, _ title: String, _ state: [String: Value]) -> Void = { _, _, _ in }
    /// The pages of the settings column, the top one last.
    public var pages: () -> [LoomView] = { [] }
    public var openURL: (String) -> Void = { _ in }
    /// Shows the map to choose a place on; starts at the given one.
    public var pickPlace: (_ start: (Double, Double)?, _ done: @escaping (PickedPlace?) -> Void) -> Void = { _, done in done(nil) }
    /// Shows the stickers to choose from.
    public var pickSticker: (_ done: @escaping (TDObject) -> Void) -> Void = { _ in }
    /// Opens a room (QuickReplies) as the chat, with the way back to the page.
    public var openRoom: (Int64) -> Void = { _ in }
    /// Chooses the chats a message or a bot is for.
    public var pickers: PeerPicker?
    /// Whether business.message is opened for the greeting or the away message; set before the page.
    public var messageKind = QuickReplies.Kind.greeting
    var contacts: Set<Int64>?
    /// Links to chat, as the server lists them.
    public internal(set) var links: [ChatLink] = []
    var linksLoaded = false
    /// The bot the server has, for disconnecting it.
    var connectedBot: Int64?
    var askedPeople = Set<Int64>()
    /// A link's text was saved (nil) or could not be: then what was written.
    public var onLinkSaved: (_ link: String, _ failed: FormattedText?) -> Void = { _, _ in }
    public var shareLink: (String) -> Void = { _ in }
    public var copyText: (String) -> Void = { _ in }
    let stills: StickerStills
    var emitters: [Int: () -> Void] = [:]
    private var count = 0
    private var scheduled = false
    /// Changes on their way: reading waits for them, or a page opened right after Done would show the old state.
    private var saving = 0
    private var waiting: [() -> Void] = []
    private var zones: [TDObject] = []
    private var picked: PickedPlace?
    /// The stickers of the start page by their `Media` names.
    private var stickers: [String: TDObject] = [:]

    public static let libraryNames = ["business", "businessTimezones", "businessIntro", "premiumBoarding", "quickReplies", "businessMessage", "businessLinks", "businessChatbot"]
    public static let documents = ["business.", "premium.boarding"]

    public init(account: Account, strings: Strings, modals: ModalHost, avatars: Avatars, emoji: CustomEmoji, palette: @escaping () -> Palette) {
        self.account = account
        self.strings = strings
        self.modals = modals
        self.avatars = avatars
        self.emoji = emoji
        self.palette = palette
        stills = StickerStills(emoji)
        stills.onPicture = { [weak self] in self?.setNeedsUpdate() }
        let changed = account.replies.onChange
        account.replies.onChange = { [weak self] in changed?(); self?.setNeedsUpdate() }
    }

    public func install(into libraries: LoomLibraries) {
        installHours(libraries)
        installLocation(libraries)
        installIntro(libraries)
        installReplies(libraries)
        installMessages(libraries)
        installLinks(libraries)
        installBot(libraries)
    }

    // MARK: - Shared

    public func setNeedsUpdate() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.emitters.values.forEach { $0() }
            LoomTransaction.flush()
        }
    }

    /// A source that follows `setNeedsUpdate`.
    func source(_ libraries: LoomLibraries, _ name: String, _ value: @escaping (BusinessLibrary, [Value]) -> Value) {
        libraries.implementSource(name) { [weak self] args, _, emit in
            guard let self else { return {} }
            emit(value(self, args))
            return self.follow { [weak self] in if let self { emit(value(self, args)) } }
        }
    }

    /// Calls `update` with each `setNeedsUpdate` until the returned closure is called.
    func follow(_ update: @escaping () -> Void) -> () -> Void {
        count += 1
        let key = count
        emitters[key] = update
        return { [weak self] in self?.emitters[key] = nil }
    }

    /// A source read once per page: `load` answers when it has the value.
    func once(_ libraries: LoomLibraries, _ name: String, _ load: @escaping (BusinessLibrary, @escaping (Value) -> Void) -> Void) {
        libraries.implementSource(name) { [weak self] _, call, emit in
            // The page starts again (another theme): what was edited stays.
            if case let .record(current) = call.current, current["ready"]?.isTruthy == true { return {} }
            var open = true
            if let self { load(self) { value in if open { emit(value); LoomTransaction.flush() } } }
            return { open = false }
        }
    }

    func action(_ libraries: LoomLibraries, _ name: String, _ body: @escaping (BusinessLibrary, [Value], LoomCall) -> Void) {
        libraries.implementAction(name) { [weak self] args, call in
            if let self { body(self, args, call) }
            call.reply()
        }
    }

    static func text(_ args: [Value], _ index: Int) -> String { args.indices.contains(index) && !args[index].isNull ? args[index].text : "" }
    static func texts(_ value: Value?) -> [String] { (value?.asList ?? []).map(\.text) }

    /// Sends a change; the server's refusal shows as a notice.
    func change(_ request: TDObject, done: ((TDObject?) -> Void)? = nil) {
        saving += 1
        account.client.send(request) { [weak self] answer in
            guard let self else { return }
            self.saving -= 1
            let failed = answer.type == "error"
            if failed {
                FileHandle.standardError.write(Data("alkugram: \(request.type): \(answer)\n".utf8))
                self.modals.toast(self.strings("UnknownError", fallback: "An error occurred, please try again later."))
            }
            done?(failed ? nil : answer)
            if self.saving == 0 {
                let calls = self.waiting
                self.waiting = []
                calls.forEach { $0() }
            }
            LoomTransaction.flush()
        }
    }

    /// The account's own business information; nil when it has none.
    func info(_ body: @escaping (TDObject?) -> Void) {
        full { body($0?.object("business_info")) }
    }

    func full(_ body: @escaping (TDObject?) -> Void) {
        whenSaved { [account] in
            guard let me = account.store.myId else { return }
            account.client.send(TDObject("getUserFullInfo", ["user_id": me])) { info in body(info.type == "userFullInfo" ? info : nil) }
        }
    }

    /// Now, or once the changes on their way are answered.
    func whenSaved(_ body: @escaping () -> Void) {
        if saving == 0 { body() } else { waiting.append { [weak self] in self?.whenSaved(body) } }
    }

    public func stillImage(_ name: String) -> LoomCGImage? { stills.image(name) }

    /// The layers behind the pages' `Media` names.
    public func layer(_ name: String, icon: (String) -> LoomCGImage?, maps: MapPictures) -> LoomHostedLayer? {
        guard name.hasPrefix("map:") else { return nil }
        let place = name.dropFirst(4).split(separator: ",").compactMap { Double($0) }
        return place.count == 2 ? BusinessMapLayer(maps, (place[0], place[1]), pin: icon("icon.locationMapPin")) : nil
    }

    // MARK: - Opening hours

    private func installHours(_ libraries: LoomLibraries) {
        once(libraries, "business.hours") { me, emit in me.info { emit(BusinessHours.editable($0?.object("opening_hours"))) } }
        source(libraries, "business.timezones") { me, _ in
            me.loadZones()
            return .record(["ready": .bool(!me.zones.isEmpty), "items": .list(me.zones.map(Self.zone)), "local": .string(Self.localZone(me.zones))])
        }
        libraries.implement("business.schedule") { args in
            args.count == 3 ? BusinessHours.schedule(enabled: args[0].isTruthy, zone: args[1].text, days: args[2].asList ?? []) : .null
        }
        libraries.implement("business.time") { args in args.first?.asInt.map { .string(BusinessHours.time($0)) } ?? .null }
        action(libraries, "business.save") { me, args, _ in me.change(BusinessHours.request(args.first ?? .null)) }
        action(libraries, "business.pickTimezone") { me, args, call in
            let event = Self.text(args, 0), current = Self.text(args, 1)
            guard !me.zones.isEmpty else { return }
            me.pickZone(current) { call.send(event, [.string($0)]) }
        }
        action(libraries, "business.pickHours") { me, args, call in
            guard args.count == 4, let from = args[1].asInt, let to = args[2].asInt else { return }
            let event = args[0].text
            me.pickRange(from, to, title: args[3].text) { call.send(event, [.int($0), .int($1)]) }
        }
        action(libraries, "business.openDay") { me, args, _ in
            guard args.count == 4 else { return }
            let event = args[0].text, key = args[1], parent = me.pages().last
            me.push("business.hours.day", args[3].text, ["day": args[2], "title": args[3]])
            guard let page = me.pages().last, page !== parent else { return }
            // Each change goes to the week at once, as on the Mac.
            var last = args[2]
            let update = page.onUpdate
            page.onUpdate = { [weak page, weak parent] change in
                update?(change)
                guard let day = page?.runtime.value(of: "day"), day != last else { return }
                last = day
                parent?.handle(event, [key, day])
            }
        }
        libraries.implementSource("businessTimezones.state") { _, _, emit in emit(.record(["ready": .bool(false), "timezones": .list([]), "selected": .null])); return {} }
    }

    private func loadZones() {
        guard zones.isEmpty, asked.insert("zones").inserted else { return }
        account.client.send(TDObject("getTimeZones")) { [weak self] answer in
            guard let self else { return }
            self.asked.remove("zones")
            guard answer.type == "timeZones" else { return }
            self.zones = answer.objects("time_zones")
            self.setNeedsUpdate()
        }
    }
    var asked = Set<String>()

    private static func zone(_ zone: TDObject) -> Value {
        .record(["id": .string(zone.string("id") ?? ""), "offset": .int(Int(zone.int("utc_time_offset") ?? 0)), "title": .string(zone.string("name") ?? "")])
    }

    /// The computer's own zone when the server knows it, else the first one with its offset (the Mac's way for all).
    private static func localZone(_ zones: [TDObject]) -> String {
        let here = TimeZone.current
        return (zones.first { $0.string("id") == here.identifier } ?? zones.first { $0.int("utc_time_offset") == Int64(here.secondsFromGMT()) })?.string("id") ?? ""
    }

    func pickZone(_ current: String, _ done: @escaping (String) -> Void) {
        let list = zones.map { zone -> Value in
            .record(["id": .string(zone.string("id") ?? ""), "title": .string(zone.string("name") ?? ""), "utcOffset": .int(Int(zone.int("utc_time_offset") ?? 0))])
        }
        let selected = zones.firstIndex { $0.string("id") == current }.map { list[$0] } ?? .null
        modals.open("business.timezones", meta: ["height": .double(480)], libraries: ["businessTimezones"], implement: { libraries in
            libraries.implementSource("businessTimezones.state") { _, _, emit in
                emit(.record(["ready": .bool(true), "timezones": .list(list), "selected": selected]))
                return {}
            }
        }) { value in
            if case let .record(zone)? = value, let id = zone["id"]?.asString { done(id) }
        }
    }

    /// The Mac's opening and closing time in one window.
    func pickRange(_ from: Int, _ to: Int, title: String, _ done: @escaping (Int, Int) -> Void) {
        func time(_ minutes: Int) -> Value { .record(["hours": .int(minutes / 60 % 24), "minutes": .int(minutes % 60), "seconds": .null]) }
        func minutes(_ value: Value?) -> Int? {
            guard case let .record(time)? = value, let hours = time["hours"]?.asInt, let minutes = time["minutes"]?.asInt else { return nil }
            return hours * 60 + minutes
        }
        modals.open("app.time_range_picker", title: title, state: [
            "from": time(from), "to": time(to), "fromLabel": .string(strings("Business.Hours.Set.OpeningTime", fallback: "Opening Time")),
            "toLabel": .string(strings("Business.Hours.Set.ClosingTime", fallback: "Closing Time")),
        ]) { value in
            guard case let .record(range)? = value, let from = minutes(range["from"]), let to = minutes(range["to"]) else { return }
            // Midnight closes the day it ends.
            done(from, to == 0 ? BusinessHours.day : to)
        }
    }

    // MARK: - Location

    private func installLocation(_ libraries: LoomLibraries) {
        once(libraries, "business.location") { me, emit in
            me.info { info in
                let place = info?.object("location"), point = place?.object("location")
                emit(.record(["ready": .bool(true), "address": .text(place?.string("address")), "lat": point?.double("latitude").map(Value.double) ?? .null,
                              "lon": point?.double("longitude").map(Value.double) ?? .null]))
            }
        }
        libraries.implementSource("business.address") { [weak self] _, call, emit in
            // Only the first time: the field is the user's after that.
            if call.current.asString?.isEmpty == false { return {} }
            var open = true
            self?.info { info in if open { emit(.string(info?.object("location")?.string("address") ?? "")); LoomTransaction.flush() } }
            return { open = false }
        }
        action(libraries, "business.pickLocation") { me, args, call in
            let event = Self.text(args, 0)
            let start = args.count > 2 ? args[1].asDouble.flatMap { lat in args[2].asDouble.map { (lat, $0) } } : nil
            me.pickPlace(start) { place in
                guard let place else { return }
                me.picked = place
                call.send(event, [.double(place.latitude), .double(place.longitude)])
                LoomTransaction.flush()
            }
        }
        // Telegram has no address for a point; a place chosen from the list has its own.
        action(libraries, "business.geocode") { me, args, call in
            guard let venue = me.picked?.venue, let address = [venue.string("address"), venue.string("title")].compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return }
            call.send(Self.text(args, 0), [.string(address)])
        }
        action(libraries, "business.saveLocation") { me, args, _ in
            me.change(Self.locationRequest(address: Self.text(args, 0), args.count > 1 ? args[1].asDouble : nil, args.count > 2 ? args[2].asDouble : nil))
        }
    }

    static func locationRequest(address: String, _ latitude: Double?, _ longitude: Double?) -> TDObject {
        guard !address.isEmpty else { return TDObject("setBusinessLocation", ["location": NSNull()]) }
        var location: [String: Any] = ["@type": "businessLocation", "address": address]
        if let latitude, let longitude { location["location"] = ["@type": "location", "latitude": latitude, "longitude": longitude, "horizontal_accuracy": 0.0] as [String: Any] }
        return TDObject("setBusinessLocation", ["location": location])
    }

    // MARK: - Start page

    private func installIntro(_ libraries: LoomLibraries) {
        once(libraries, "businessIntro.state") { me, emit in
            me.info { info in
                let page = info?.object("start_page")
                me.greeting { random in
                    emit(.record([
                        "ready": .bool(true),
                        "intro": page.map { page in
                            .record(["title": .string(page.string("title") ?? ""), "text": .string(page.string("message") ?? ""), "sticker": page.object("sticker").map { .string(me.register($0)) } ?? .null])
                        } ?? .record(["title": .string(""), "text": .string(""), "sticker": .null]),
                        "random": random.map { .string(me.register($0)) } ?? .null,
                        "titleLimit": .int(me.option("business_start_page_title_length_max", 32)), "messageLimit": .int(me.option("business_start_page_message_length_max", 70)),
                    ]))
                }
            }
        }
        source(libraries, "businessIntro.thumbnail") { me, args in
            let key = Self.text(args, 0)
            guard let sticker = me.stickers[key], let size = me.stills.size(key, sticker) else { return .null }
            return .record(["sticker": .string(key), "name": .string(StickerStills.prefix + key), "width": .double(Double(size.width)), "height": .double(Double(size.height))])
        }
        action(libraries, "businessIntro.openStickers") { me, args, call in
            let event = Self.text(args, 1)
            me.pickSticker { sticker in
                call.send(event, [.string(me.register(sticker))])
                LoomTransaction.flush()
            }
        }
        action(libraries, "businessIntro.save") { me, args, _ in
            let key = Self.text(args, 2)
            guard key.isEmpty || me.stickers[key] != nil else { return }
            me.change(Self.introRequest(title: Self.text(args, 0), message: Self.text(args, 1), sticker: me.stickers[key]))
        }
    }

    static func introRequest(title: String, message: String, sticker: TDObject?) -> TDObject {
        guard !title.isEmpty || !message.isEmpty || sticker != nil else { return TDObject("setBusinessStartPage", ["start_page": NSNull()]) }
        var page: [String: Any] = ["@type": "inputBusinessStartPage", "title": title, "message": message]
        if let id = sticker?.object("sticker")?.int("id") { page["sticker"] = ["@type": "inputFileId", "id": id] as [String: Any] }
        return TDObject("setBusinessStartPage", ["start_page": page])
    }

    func option(_ name: String, _ usual: Int) -> Int { account.store.options[name].flatMap { TDObject(["v": $0]).int("v") }.map(Int.init) ?? usual }

    private func register(_ sticker: TDObject) -> String {
        let name = emoji.sticker(sticker)
        stickers[name] = sticker
        return name
    }

    /// One of Telegram's greeting stickers, another each time.
    public func greeting(_ body: @escaping (TDObject?) -> Void) {
        if let greetings { body(greetings.randomElement()); return }
        account.client.send(TDObject("getGreetingStickers")) { [weak self] answer in
            if answer.type == "stickers" { self?.greetings = answer.objects("stickers") }
            body(self?.greetings?.randomElement())
        }
    }
    private var greetings: [TDObject]?
}

/// The first frame of a sticker as an `Image` ("businessSticker:<name>"), 25 points at most.
final class StickerStills {
    static let prefix = "businessSticker:"
    private let emoji: CustomEmoji
    private var frames: [String: StickerFrames] = [:]
    var onPicture: (() -> Void)?

    init(_ emoji: CustomEmoji) { self.emoji = emoji }

    /// Its size once the picture is here.
    func size(_ name: String, _ sticker: TDObject) -> CGSize? {
        load(name, sticker)
        guard frames[name]?.image != nil else { return nil }
        let w = Double(max(1, sticker.int("width") ?? 512)), h = Double(max(1, sticker.int("height") ?? 512)), k = 25 / max(w, h)
        return CGSize(width: (w * k).rounded(), height: (h * k).rounded())
    }

    private func load(_ name: String, _ sticker: TDObject) {
        guard frames[name] == nil, let path = emoji.path(sticker.object("sticker"), then: { [weak self] in self?.load(name, sticker); self?.onPicture?() }) else { return }
        let w = Double(max(1, sticker.int("width") ?? 512)), h = Double(max(1, sticker.int("height") ?? 512)), k = 50 / max(w, h)
        let frame = StickerFrames.shared(.init(path: path, width: max(1, Int(w * k)), height: max(1, Int(h * k)), tint: nil))
        frames[name] = frame
        frame.add(self) { [weak self] _ in self?.onPicture?() }
    }

    func image(_ name: String) -> LoomCGImage? { frames[String(name.dropFirst(Self.prefix.count))]?.image }
}

/// A map 200 points high with the place under a pin in its middle.
final class BusinessMapLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    private let pin = LoomCALayer()
    private let maps: MapPictures, place: (Double, Double)
    private var asked = CGSize.zero

    init(_ maps: MapPictures, _ place: (Double, Double), pin image: LoomCGImage?) {
        self.maps = maps
        self.place = place
        layer.contentsGravity = .resizeAspectFill
        layer.masksToBounds = true
        pin.contents = image
        pin.contentsGravity = .resizeAspect
        layer.addSublayer(pin)
    }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        guard size.width > 0, size != asked else { return }
        asked = size
        // The pin's tip is on the place.
        pin.frame = CGRect(x: (size.width - 40) / 2, y: size.height / 2 - 46, width: 40, height: 46)
        maps.get(latitude: place.0, longitude: place.1, zoom: 15, width: Int(size.width), height: Int(size.height), scale: max(1, min(3, Int(scale.rounded(.up))))) { [weak self] image in
            LoomCATransaction.begin()
            LoomCATransaction.setDisableActions(true)
            self?.layer.contents = image
            LoomCATransaction.commit()
        }
    }
}
