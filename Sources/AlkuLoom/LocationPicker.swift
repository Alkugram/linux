import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The state and the capabilities of the Mac's location.picker.loom (LocationPickerSession): the map, the places near
/// the pin and the pin's address. The picker starts at `start` with the pin loose, as the Mac's does when it may not ask;
/// where the user is is asked only when they press the location button.
public final class LocationPicker {
    let account: Account
    let maps: MapPictures
    let chat: Int64
    let scale: Int
    fileprivate(set) var map: MapView?
    private let start: (latitude: Double, longitude: Double), zoom: Int
    /// The window's height: the picker is at most 500 and leaves 70.
    public var windowHeight: () -> CGFloat = { 570 }

    private var venues: [String: PickedPlace] = [:]
    private var cache: [String: [TDObject]] = [:]
    private var shown: [TDObject] = []
    private var bot: Int64?
    private var asked = 0
    /// Where the user is; nil: there is no button for it.
    private let location: UserLocation?
    private var watch: UserLocation.Watch?
    public var onProblem: ((LocationProblem) -> Void)?

    public init(account: Account, maps: MapPictures, chat: Int64, start: (Double, Double), zoom: Int, scale: Int, location: UserLocation? = nil) {
        self.account = account
        self.maps = maps
        self.location = location
        self.chat = chat
        self.start = start
        self.zoom = zoom
        self.scale = scale
    }

    /// What was chosen, from the document's result.
    public func place(_ result: Value?) -> PickedPlace? {
        guard case let .record(fields)? = result, fields["kind"]?.asString == "location" else { return nil }
        if let id = fields["venue"]?.asString { return venues[id] }
        return Self.coordinate(fields["location"]).map { PickedPlace(latitude: $0.0, longitude: $0.1) }
    }

    static func coordinate(_ value: Value?) -> (Double, Double)? {
        guard case let .record(fields)? = value, let latitude = fields["latitude"]?.asDouble, let longitude = fields["longitude"]?.asDouble,
              abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
        return (latitude, longitude)
    }

    // MARK: Places

    /// "55.75, 37.61", or a map's link with the coordinates in it.
    static func coordinates(in text: String) -> (Double, Double)? {
        let text = text.removingPercentEncoding ?? text
        let isLink = text.contains("://")
        guard let expression = try? NSRegularExpression(pattern: isLink ? #"(-?\d{1,3}\.\d+)\s*,\s*(-?\d{1,3}\.\d+)"# : #"^\s*(-?\d{1,3}(?:\.\d+)?)\s*[,; ]\s*(-?\d{1,3}(?:\.\d+)?)\s*$"#),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let a = Range(match.range(at: 1), in: text).flatMap({ Double(text[$0]) }), let b = Range(match.range(at: 2), in: text).flatMap({ Double(text[$0]) }) else { return nil }
        // Yandex writes the longitude first.
        let (latitude, longitude) = isLink && text.contains("yandex") ? (b, a) : (a, b)
        return abs(latitude) <= 90 && abs(longitude) <= 180 ? (latitude, longitude) : nil
    }

    static func text(_ latitude: Double, _ longitude: Double) -> String { String(format: "%.5f, %.5f", latitude, longitude) }

    private func findBot(_ then: @escaping (Int64?) -> Void) {
        if let bot { then(bot); return }
        let name = account.store.options["venue_search_bot_username"] as? String ?? "foursquare"
        account.client.send(TDObject("searchPublicChat", ["username": name])) { [weak self] chat in
            self?.bot = chat.object("type")?.int("user_id")
            then(self?.bot)
        }
    }

    /// Asks the venue bot, as the Mac does (`requestChatContextResults` with the place).
    func search(_ location: (Double, Double)?, _ query: String, _ ready: Bool, _ update: @escaping (Value) -> Void) -> () -> Void {
        asked += 1
        let mine = asked
        if let found = Self.coordinates(in: query) {
            let id = "coordinates"
            venues[id] = PickedPlace(latitude: found.0, longitude: found.1)
            update(.record(["loading": .bool(false), "query": .string(query), "items": .list([.record([
                "reference": .string("external"), "id": .string(id), "message": .string("mapLocation"), "title": .string(Self.text(found.0, found.1)),
                "address": .string(""), "color": .string("#008df2"), "icon": .null,
            ])])]))
            return {}
        }
        guard ready, let location else { update(record(shown, loading: true, query: "")); return {} }
        let key = String(format: "%.3f,%.3f:", location.0, location.1) + query
        if let known = cache[key] { shown = known; update(record(known, loading: false, query: query)); return {} }
        update(record(shown, loading: true, query: query))
        // While one types or moves the map, the last one counts.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, mine == self.asked else { return }
            self.findBot { [weak self] bot in
                guard let self, mine == self.asked else { return }
                guard let bot else { update(self.record([], loading: false, query: query)); LoomTransaction.flush(); return }
                self.account.client.send(TDObject("getInlineQueryResults", [
                    "bot_user_id": bot, "chat_id": self.chat, "query": query, "offset": "",
                    "user_location": ["@type": "location", "latitude": location.0, "longitude": location.1] as [String: Any],
                ])) { [weak self] answer in
                    guard let self else { return }
                    let list = answer.objects("results")
                    if answer.type != "error" { self.cache[key] = list }
                    guard mine == self.asked else { return }
                    self.shown = list
                    update(self.record(list, loading: false, query: query))
                    LoomTransaction.flush()
                }
            }
        }
        return { [weak self] in if self?.asked == mine { self?.asked += 1 } }
    }

    private func record(_ results: [TDObject], loading: Bool, query: String) -> Value {
        .record(["loading": .bool(loading), "query": .string(query), "items": .list(results.compactMap { result -> Value? in
            guard result.type == "inlineQueryResultVenue", let id = result.string("id"), let venue = result.object("venue"), let place = venue.object("location"),
                  let latitude = place.double("latitude"), let longitude = place.double("longitude") else { return nil }
            venues[id] = PickedPlace(latitude: latitude, longitude: longitude, venue: venue)
            // The categories' pictures are on Foursquare's own server: only the colour is shown.
            return .record(["reference": .string("external"), "id": .string(id), "message": .string("mapLocation"), "title": .string(venue.string("title") ?? ""),
                            "address": .string(venue.string("address") ?? ""), "color": .string(Self.color(venue.string("type") ?? "")), "icon": .null])
        })])
    }

    /// VenueIconColor.swift.
    static func color(_ type: String) -> String {
        if type.isEmpty { return "#008df2" }
        let known = ["building/medical": "#43b3f4", "building/gym": "#43b3f4", "arts_entertainment": "#e56dd6", "travel/bedandbreakfast": "#9987ff", "travel/hotel": "#9987ff",
                     "travel/hostel": "#9987ff", "travel/resort": "#9987ff", "building": "#6e81b2", "education": "#a57348", "event": "#959595", "food": "#f7943f",
                     "education/cafeteria": "#f7943f", "nightlife": "#e56dd6", "travel/hotel_bar": "#e56dd6", "parks_outdoors": "#6cc039", "shops": "#ffb300",
                     "travel": "#1c9fff", "work": "#ad7854", "home": "#00aeef"]
        if let color = known[type] ?? known[type.components(separatedBy: "/")[0]] { return color }
        let random = ["#e56cd5", "#f89440", "#9986ff", "#44b3f5", "#6dc139", "#ff5d5a", "#f87aad", "#6e82b3", "#f5ba21"]
        return random[type.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFFFF } % random.count]
    }

    // MARK: The library

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("locationPicker.venues") { [weak self] args, _, update in
            self?.search(Self.coordinate(args.first), args.count > 1 ? args[1].text : "", args.count > 2 && args[2].isTruthy, update) ?? {}
        }
        libraries.implementSource("locationPicker.storyChoices") { _, _, update in update(.record(["exact": .null, "city": .null])); return {} }
        libraries.implementSource("locationPicker.address") { args, _, update in
            // Telegram has no address for a point: its coordinates stand there.
            update(Self.coordinate(args.first).map { .record(["street": .string(Self.text($0.0, $0.1)), "city": .null, "country": .null]) } ?? .null)
            return {}
        }
        libraries.implementSource("locationPicker.height") { [weak self] _, _, update in
            update(.double(Double(max(200, min((self?.windowHeight() ?? 570) - 70, 500)))))
            return {}
        }
        libraries.implement("locationPicker.distance") { args in .string("\(Int((args.first?.asDouble ?? 0).rounded())) m") }
        libraries.implementAction("locationPicker.focus") { [weak self] args, call in
            if let place = Self.coordinate(args.first) { self?.map?.move(to: place) }
            if args.first?.asString == "user" { self?.locate() }
            if args.first?.asString == "+" { self?.map?.zoom(by: 1) } else if args.first?.asString == "−" { self?.map?.zoom(by: -1) }
            call.reply()
        }
        libraries.implementAction("locationPicker.confirm") { args, call in
            call.send(args.first?.text ?? "", [args.count > 1 ? args[1] : .null])
            call.reply()
        }
        libraries.implementAction("locationPicker.storyVenue") { args, call in call.send(args.first?.text ?? "", []); call.reply() }
    }

    /// The location button: asks where the user is and stays with them until the pin is moved.
    private func locate() {
        guard let map, let location else { return }
        if let place = map.user { map.move(to: (place.latitude, place.longitude)); return }
        guard watch == nil else { return }
        watch = location.watch { [weak self] result in
            guard let self, let map = self.map else { return }
            switch result {
            case let .success(place):
                guard map.user != place else { return }
                map.user = place
                map.report("user", ["latitude": .double(place.latitude), "longitude": .double(place.longitude), "accuracy": .double(place.accuracy)])
            case let .failure(problem):
                self.watch = nil
                map.report("denied", place: true, ["request": .bool(true)])
                self.onProblem?(problem)
            }
        }
    }

    /// The view behind the document's `Media("locationPicker:…")`.
    public func control(_ element: Element, _ changed: @escaping (Value) -> Void) -> LoomNativeControl? {
        guard element.style.image.hasPrefix("locationPicker:") else { return nil }
        if let map { return map }
        let made = MapView(maps: maps, center: start, zoom: zoom, scale: scale, chat: chat, changed: changed)
        map = made
        // Not asked yet.
        DispatchQueue.main.async { [weak made] in made?.report("denied", place: true, ["request": .bool(true)]) }
        return made
    }

    // MARK: Where to start

    /// The city of the computer's time zone (tzdata's zone1970.tab or zone.tab: "+5545+03735").
    public static func timeZonePlace(_ name: String = TimeZone.current.identifier) -> (Double, Double)? {
        for file in ["zone1970.tab", "zone.tab"] {
            guard let table = try? String(contentsOfFile: "/usr/share/zoneinfo/" + file, encoding: .utf8) else { continue }
            for line in table.split(separator: "\n") where !line.hasPrefix("#") {
                let columns = line.split(separator: "\t")
                if columns.count > 2, columns[2] == name { return degrees(String(columns[1])) }
            }
        }
        return nil
    }

    /// ISO 6709: ±DDMM±DDDMM or ±DDMMSS±DDDMMSS.
    static func degrees(_ text: String) -> (Double, Double)? {
        guard let split = text.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }) else { return nil }
        func value(_ part: Substring, _ whole: Int) -> Double? {
            let digits = part.dropFirst()
            guard digits.count >= whole, digits.allSatisfy(\.isNumber), let degrees = Double(digits.prefix(whole)) else { return nil }
            let rest = digits.dropFirst(whole), minutes = Double(rest.prefix(2)) ?? 0, seconds = Double(rest.dropFirst(2)) ?? 0
            return (part.first == "-" ? -1 : 1) * (degrees + minutes / 60 + seconds / 3600)
        }
        guard let latitude = value(text[..<split], 2), let longitude = value(text[split...], 3) else { return nil }
        return (latitude, longitude)
    }
}

/// Web Mercator, 256 points for the world at zoom 0.
enum Mercator {
    static func point(_ place: (latitude: Double, longitude: Double), zoom: Int) -> CGPoint {
        let world = 256 * pow(2, Double(zoom)), sine = sin(min(85.0511, max(-85.0511, place.latitude)) * .pi / 180)
        return CGPoint(x: (place.longitude + 180) / 360 * world, y: (0.5 - log((1 + sine) / (1 - sine)) / (4 * .pi)) * world)
    }

    static func place(_ point: CGPoint, zoom: Int) -> (latitude: Double, longitude: Double) {
        let world = 256 * pow(2, Double(zoom)), y = min(world, max(0, Double(point.y)))
        var x = Double(point.x).truncatingRemainder(dividingBy: world)
        if x < 0 { x += world }
        return (atan(sinh(.pi * (1 - 2 * y / world))) * 180 / .pi, x / world * 360 - 180)
    }
}

/// A map made of one picture larger than the view: dragging moves it, and the next one is asked for when it stops.
final class MapView: LoomPlatformView, LoomNativeControl {
    private let maps: MapPictures
    private let changed: (Value) -> Void
    private let scale: Int, chat: Int64
    private(set) var center: (latitude: Double, longitude: Double)
    private(set) var level: Int
    private let picture = LoomCALayer()
    /// What the picture shows.
    private var shown: (center: (latitude: Double, longitude: Double), level: Int)?
    private var mode = "normal", fullHeight: CGFloat = 0
    private var grabbed: (point: CGPoint, center: CGPoint)?
    private var dragging = false
    private var wheel: CGFloat = 0
    private var request = 0
    /// Where the user is: a blue dot.
    var user: UserPosition? { didSet { place() } }
    private let dot = LoomCALayer()
    static let size = CGSize(width: 720, height: 1000)
    static let levels = 13...20

    var view: LoomPlatformView { self }

    init(maps: MapPictures, center: (Double, Double), zoom: Int, scale: Int, chat: Int64, changed: @escaping (Value) -> Void) {
        self.maps = maps
        self.center = center
        level = min(Self.levels.upperBound, max(Self.levels.lowerBound, zoom))
        self.scale = scale
        self.chat = chat
        self.changed = changed
        super.init(frame: .zero)
        layer?.masksToBounds = true
        layer?.addSublayer(picture)
        dot.bounds = CGRect(x: 0, y: 0, width: 18, height: 18)
        dot.cornerRadius = 9
        dot.borderWidth = 3
        dot.borderColor = LoomCGColor(red: 1, green: 1, blue: 1, alpha: 1)
        dot.backgroundColor = LoomCGColor(red: 0, green: 0.48, blue: 1, alpha: 1)
        dot.shadowOpacity = 0.3
        dot.shadowRadius = 2
        dot.shadowOffset = CGSize(width: 0, height: 1)
        dot.isHidden = true
        layer?.addSublayer(dot)
        load()
    }

    required init?(coder: NSCoder) { nil }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        let parts = element.style.image.split(separator: ":").map(String.init)
        guard parts.count == 3 else { return }
        mode = parts[1]
        fullHeight = CGFloat(Double(parts[2]) ?? 0)
        layer?.backgroundColor = theme.color(nil, default: "grayForeground")
        place()
    }

    override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        place()
    }

    /// Where the pin points (LocationPickerMap.pinCoordinate).
    private var pin: CGPoint {
        let height = max(fullHeight, bounds.height)
        return CGPoint(x: (bounds.width / 2).rounded(.down), y: (mode == "expanded" ? 25 - (height / 2).rounded(.down) : 0) + (height / 2).rounded(.down) - 2)
    }

    private func place() {
        guard let shown else { return }
        let factor = pow(2, CGFloat(level - shown.level)), at = Mercator.point(shown.center, zoom: level), now = Mercator.point(center, zoom: level)
        let size = CGSize(width: Self.size.width * factor, height: Self.size.height * factor)
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        picture.frame = CGRect(x: pin.x + at.x - now.x - size.width / 2, y: pin.y + at.y - now.y - size.height / 2, width: size.width, height: size.height)
        dot.isHidden = user == nil
        if let user {
            let at = Mercator.point((user.latitude, user.longitude), zoom: level)
            dot.position = CGPoint(x: pin.x + at.x - now.x, y: pin.y + at.y - now.y)
        }
        LoomCATransaction.commit()
    }

    private func load() {
        request += 1
        let mine = request, center = center, level = level
        maps.get(latitude: center.latitude, longitude: center.longitude, zoom: level, width: Int(Self.size.width), height: Int(Self.size.height), scale: scale, chat: chat) { [weak self] image in
            guard let self, let image, mine == self.request else { return }
            self.shown = (center, level)
            self.picture.contents = image
            self.place()
        }
    }

    func move(to place: (Double, Double)) {
        center = place
        self.place()
        load()
        report("did", place: true)
    }

    func zoom(by steps: Int) {
        let next = min(Self.levels.upperBound, max(Self.levels.lowerBound, level + steps))
        guard next != level else { return }
        level = next
        place()
        load()
    }

    func report(_ event: String, place: Bool = false, _ more: [String: Value] = [:]) {
        var fields = more
        fields["event"] = .string(event)
        if place { fields["latitude"] = .double(center.latitude); fields["longitude"] = .double(center.longitude) }
        changed(.record(LoomRecord(fields)))
        LoomTransaction.flush()
    }

    // MARK: Pointer

    override func mouseDownCanMoveWindow(at point: CGPoint) -> Bool { false }

    override func mouseDown(with event: LoomInputEvent) {
        if mode == "expanded" { report("collapse", place: true); return }
        grabbed = (event.locationInWindow, Mercator.point(center, zoom: level))
        dragging = false
    }

    override func mouseDragged(with event: LoomInputEvent) {
        guard let grabbed else { return }
        let from = convert(grabbed.point, from: nil), to = convert(event.locationInWindow, from: nil)
        if !dragging {
            guard hypot(to.x - from.x, to.y - from.y) > 2 else { return }
            dragging = true
            report("drag")
            report("will")
        }
        center = Mercator.place(CGPoint(x: grabbed.center.x - (to.x - from.x), y: grabbed.center.y - (to.y - from.y)), zoom: level)
        place()
    }

    override func mouseUp(with event: LoomInputEvent) {
        defer { grabbed = nil; dragging = false }
        guard dragging else { return }
        load()
        report("did", place: true)
    }

    override func scrollWheel(with event: LoomInputEvent) {
        if mode == "expanded" { report("collapse", place: true); return }
        wheel += event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 30)
        while abs(wheel) >= 30 {
            zoom(by: wheel > 0 ? 1 : -1)
            wheel -= wheel > 0 ? 30 : -30
        }
    }
}
