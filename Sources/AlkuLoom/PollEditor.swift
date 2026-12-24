import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// A place chosen on the map, or found by name.
public struct PickedPlace: Equatable {
    public var latitude: Double
    public var longitude: Double
    /// TDLib's `venue`, for a place with a name.
    public var venue: TDObject?
    public init(latitude: Double, longitude: Double, venue: TDObject? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.venue = venue
    }

    public var location: [String: Any] { ["@type": "location", "latitude": latitude, "longitude": longitude] }
    /// The message.
    public var content: [String: Any] {
        venue.map { ["@type": "inputMessageVenue", "venue": $0.fields] } ?? ["@type": "inputMessageLocation", "location": location]
    }
    public static func == (a: PickedPlace, b: PickedPlace) -> Bool { a.latitude == b.latitude && a.longitude == b.longitude && a.venue?.json() == b.venue?.json() }
}

/// A new poll or quiz, or another option for an open poll: the state and the capabilities of the Mac's poll.new.loom
/// (NewPollLoomLibrary). Attached files go up with the message, so nothing is uploaded while the poll is written.
public final class PollEditor {
    public enum Source { case new, addOption(existing: [String]) }

    let account: Account
    let strings: Strings
    let isChannel: Bool
    let isQuiz: Bool?
    let source: Source

    struct Attachment { var type: String?; var media: [String: Any]?; var image: LoomCGImage?; var revision: Int; var preparing = false }
    private(set) var attachments: [String: Attachment] = [:]
    private var revision = 0
    private var publish: ((Value) -> Void)?
    private var countries: [String: Value] = [:]

    // What the host gives.
    public var pickFile: (_ media: Bool, _ done: @escaping (String?) -> Void) -> Void = { $1(nil) }
    public var pickPlace: (@escaping (PickedPlace?) -> Void) -> Void = { $0(nil) }
    /// The Mac's country picker: the selected records in, the new ones out.
    public var pickCountries: (_ selected: [Value], _ done: @escaping ([Value]) -> Void) -> Void = { _, _ in }
    public var mapPicture: (_ place: PickedPlace, _ done: @escaping (LoomCGImage?) -> Void) -> Void = { $1(nil) }
    public var onNotice: (String) -> Void = { _ in }
    /// The finished `inputMessagePoll`; false: not sent, the poll stays open.
    public var onSend: ([String: Any]) -> Bool = { _ in false }
    /// The finished `inputPollOption`.
    public var onAddOption: ([String: Any]) -> Void = { _ in }
    /// The id of the field with the keyboard.
    public var focusedField: () -> String? = { nil }

    public init(account: Account, strings: Strings, isChannel: Bool, isQuiz: Bool? = nil, source: Source = .new) {
        self.account = account
        self.strings = strings
        self.isChannel = isChannel
        self.isQuiz = isQuiz
        self.source = source
    }

    /// The document's state for the opening.
    public var state: [String: Value] {
        var existing = Value.null
        if case let .addOption(options) = source { existing = .list(options.map(Value.string)) }
        return ["existingOptions": existing, "optionsLimit": .int(account.option("poll_answer_count_max", 10))]
    }

    // MARK: Attachments

    /// `poll:<slot>:<revision>`, for the document's images.
    public func image(_ name: String) -> LoomCGImage? {
        let parts = name.split(separator: ":").map(String.init)
        return parts.count == 3 ? attachments[parts[1]]?.image : nil
    }

    private func changed() {
        publish?(.record(LoomRecord(attachments.mapValues { item in
            .record(["type": item.type.map(Value.string) ?? .null, "hasFilePreview": .bool(item.image != nil), "hasThumbnail": .bool(item.image != nil),
                     "image": .string("poll:\(slot(of: item)):\(item.revision)"), "uploading": .bool(item.preparing), "progress": .double(item.preparing ? 0.3 : 1)])
        })))
        LoomTransaction.flush()
    }
    private func slot(of item: Attachment) -> String { attachments.first { $0.value.revision == item.revision }?.key ?? "" }

    func attach(_ slot: String, type: String?, media: [String: Any]?, image: LoomCGImage? = nil, preparing: Bool = false) {
        revision += 1
        attachments[slot] = Attachment(type: type, media: media, image: image, revision: revision, preparing: preparing)
        changed()
    }

    func remove(_ slot: String) {
        attachments[slot] = nil
        changed()
    }

    /// Attaches a file. An option takes only photos, videos and GIFs.
    func attach(_ slot: String, path: String, asMedia: Bool, done: (() -> Void)? = nil) {
        guard let file = OutgoingFile(path: path) else { onNotice(strings("Error.AnError", fallback: "An error occurred. Please try again later.")); return }
        let isOption = slot != "description" && slot != "solution"
        if isOption, !file.isVisual { onNotice(strings("NewPoll.AttachPhotoVideo", fallback: "Photo or Video")); return }
        attach(slot, type: asMedia && file.isVisual ? (file.kind == .photo ? "other" : "video") : "file", media: nil, preparing: true)
        let mine = revision
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let media = Self.media(file.content(asMedia: asMedia, large: false))
            let picture = file.picture(box: 96)
            DispatchQueue.main.async {
                guard let self, self.attachments[slot]?.revision == mine else { return }
                self.attach(slot, type: self.attachments[slot]?.type, media: media, image: picture.flatMap { LoomCGImage.bgra($0.pixels, width: $0.width, height: $0.height) })
                done?()
            }
        }
    }

    func attach(_ slot: String, place: PickedPlace) {
        let media: [String: Any] = place.venue.map { ["@type": "inputPollMediaVenue", "venue": $0.fields] } ?? ["@type": "inputPollMediaLocation", "location": place.location]
        attach(slot, type: nil, media: media)
        let mine = revision
        mapPicture(place) { [weak self] image in
            guard let self, let image, self.attachments[slot]?.revision == mine else { return }
            self.attach(slot, type: nil, media: media, image: image)
        }
    }

    /// `inputMessagePhoto {photo: inputPhoto}` as `inputPollMediaPhoto {photo: inputPhoto}`, and so on.
    static func media(_ content: [String: Any]) -> [String: Any]? {
        guard let type = content["@type"] as? String, type.hasPrefix("inputMessage") else { return nil }
        let name = String(type.dropFirst("inputMessage".count)), field = name.lowercased()
        return content[field].map { ["@type": "inputPollMedia" + name, field: $0] }
    }

    // MARK: The poll

    /// The `inputMessagePoll` of the document's draft (`pollDraft()`); nil when something is missing.
    func content(_ draft: LoomRecord, now: Date = Date()) -> [String: Any]? {
        func flag(_ name: String) -> Bool { draft[name]?.isTruthy ?? false }
        func text(_ name: String) -> FormattedText { RichFields.text(draft[name]?.asString ?? "", draft[name + "Entities"]).trimmed }
        let question = text("question"), mode = draft["mode"]?.asString ?? "normal"
        var options: [[String: Any]] = [], correct: [Int] = []
        for value in draft["options"]?.asList ?? [] {
            guard case let .record(option) = value, let made = self.option(option) else { continue }
            if mode == "quiz", option["selected"]?.isTruthy == true { correct.append(options.count) }
            options.append(made)
        }
        guard !question.isEmpty, !options.isEmpty, mode != "quiz" || !correct.isEmpty else { return nil }
        let anonymous = isChannel || (draft["isAnonymous"]?.isTruthy ?? true)
        var type: [String: Any] = ["@type": "inputPollTypeRegular", "allow_adding_options": flag("allowAddingOptions") && !anonymous]
        if mode == "quiz" {
            let explanation = text("explanation")
            type = ["@type": "inputPollTypeQuiz", "correct_option_ids": correct]
            if !explanation.isEmpty { type["explanation"] = explanation.td }
            if let media = attachments["solution"]?.media { type["explanation_media"] = media }
        }
        var content: [String: Any] = [
            "@type": "inputMessagePoll", "question": question.td, "options": options, "is_anonymous": anonymous, "allows_multiple_answers": mode == "multiple",
            "allows_revoting": flag("allowRevoting"), "shuffle_options": flag("shuffleOptions"), "type": type,
        ]
        let description = text("description")
        if !description.isEmpty { content["description"] = description.td }
        if let media = attachments["description"]?.media { content["media"] = media }
        if isChannel {
            content["members_only"] = flag("restrictToSubscribers")
            if flag("limitByCountry") {
                content["country_codes"] = (draft["countries"]?.asList ?? []).compactMap { value -> String? in
                    if case let .record(country) = value { return country["id"]?.asString } else { return nil }
                }
            }
        }
        if flag("limitDuration") {
            if let date = draft["deadlineDate"]?.asDouble {
                if date > now.timeIntervalSince1970 { content["close_date"] = Int(date) }
            } else {
                content["open_period"] = draft["deadlineTimeout"]?.asInt ?? 86400
            }
            content["hide_results_until_closes"] = flag("hideResults")
        }
        return content
    }

    func option(_ option: LoomRecord) -> [String: Any]? {
        let text = RichFields.text(option["text"]?.asString ?? "", option["entities"]).trimmed
        guard !text.isEmpty else { return nil }
        var made: [String: Any] = ["@type": "inputPollOption", "text": text.td]
        if let media = attachments[option["id"]?.asString ?? ""]?.media { made["media"] = media }
        return made
    }

    // MARK: The library

    public func install(into libraries: LoomLibraries) {
        RichFields.install(into: libraries)
        let isChannel = isChannel, isQuiz = isQuiz, strings = strings
        // Premium adds custom emoji buttons to the fields; they wait for the emoji panel to open over a modal.
        libraries.implementSource("account.isPremium") { _, _, update in update(.bool(false)); return {} }
        libraries.implementSource("newPoll.preset") { _, _, update in
            update(.record(["isChannel": .bool(isChannel), "isQuiz": isQuiz.map(Value.bool) ?? .null]))
            return {}
        }
        libraries.implementSource("newPoll.attachments") { [weak self] _, _, update in
            self?.publish = update
            self?.changed()
            return { self?.publish = nil }
        }
        libraries.implement("newPoll.formatDeadline") { args in
            guard let seconds = args.first?.asDouble else { return .string("") }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: strings.language)
            formatter.dateFormat = args.dropFirst().first?.asString ?? strings("NewPoll.DateFormat", fallback: "d MMM 'at' HH:mm")
            return .string(formatter.string(from: Date(timeIntervalSince1970: seconds)))
        }
        libraries.implementAction("newPoll.pickMedia") { [weak self] args, call in
            defer { call.reply() }
            guard let self, args.count >= 2 else { return }
            let slot = args[0].text, kind = args[1].text
            if kind == "location" {
                self.pickPlace { [weak self] in if let place = $0 { self?.attach(slot, place: place) } }
            } else {
                self.pickFile(kind == "photoVideo") { [weak self] in if let path = $0 { self?.attach(slot, path: path, asMedia: kind == "photoVideo") } }
            }
        }
        libraries.implementAction("newPoll.removeMedia") { [weak self] args, call in self?.remove(args.first?.text ?? ""); call.reply() }
        libraries.implementAction("newPoll.pickEmoji") { _, call in call.reply() }
        libraries.implementAction("newPoll.pickCountries") { [weak self] args, call in
            defer { call.reply() }
            guard let self, args.count >= 2 else { return }
            let event = args[0].text
            self.pickCountries((args[1].asList ?? []).compactMap { self.countries[$0.text] }) { [weak self] picked in
                let ids = picked.compactMap { value -> (String, Value)? in
                    if case let .record(country) = value, let id = country["id"]?.asString { return (id, value) } else { return nil }
                }
                self?.countries = Dictionary(ids, uniquingKeysWith: { $1 })
                call.send(event, [.list(picked)])
                LoomTransaction.flush()
            }
        }
        libraries.implementAction("newPoll.quizTooltip") { [weak self] args, call in self?.onNotice(args.count > 1 ? args[1].text : ""); call.reply() }
        libraries.implement("newPoll.focusedOption") { [weak self] args in
            let focused = self?.focusedField() ?? ""
            return .string((args.first?.asList ?? []).contains { $0.text == focused } ? focused : "")
        }
        libraries.implementAction("newPoll.send") { [weak self] args, call in
            defer { call.reply() }
            guard let self, args.count >= 2, case let .record(draft) = args[1], let content = self.content(draft) else { return }
            if self.onSend(content) { call.send(args[0].text, []) }
        }
        libraries.implementAction("newPoll.addOption") { [weak self] args, call in
            if let self, case let .record(option)? = args.first, let made = self.option(option) { self.onAddOption(made) }
            call.reply()
        }
        libraries.implementAction("newPoll.cancelRewrite") { _, call in call.reply() }
    }

    /// `countryPicker.countries`, for the Mac's app.country_picker.loom.
    public static func installCountries(into libraries: LoomLibraries, account: Account) {
        libraries.implementSource("countryPicker.countries") { _, _, update in
            account.client.send(TDObject("getCountries")) { answer in
                update(.list(answer.objects("countries").map { country in
                    let name = country.string("name") ?? country.string("english_name") ?? ""
                    return .record([
                        "id": .string(country.string("country_code") ?? ""), "flag": .string(country.string("flag_emoji") ?? ""), "name": .string(name), "localizedName": .string(name),
                        "hidden": .bool(country.bool("is_hidden")),
                        "countryCodes": .list((country["calling_codes"] as? [Any] ?? []).map { .record(["code": .string("\($0)"), "prefixes": .list([]), "patterns": .list([])]) }),
                    ])
                }))
                LoomTransaction.flush()
            }
            return {}
        }
    }
}
