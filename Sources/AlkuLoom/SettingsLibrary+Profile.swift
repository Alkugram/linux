import AlkuCore
import AlkuTheme
import CAlkuMedia
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import TDClient

/// Edit Profile and what it opens (branch mac7-settings): names and bio, birthday, photo, usernames, the personal channel
/// and the emoji status. `editAccountInfo`, `usernames` and `account` of the Mac over TDLib; colours are in +Colors.
extension SettingsLibrary {
    var me: UserSummary? { account.store.myId.flatMap { account.store.users[$0] } }
    var isPremium: Bool { me?.isPremium ?? false }
    var isDark: Bool { appearance.base(themeName)?.isDark ?? false }
    static let profileNames = ["editAccountInfo.state"]

    /// What TDLib tells about the account while its pages are open; the host passes every update.
    public func take(_ update: TDObject) {
        switch update.type {
        case "updateUserFullInfo" where update.int("user_id") == account.store.myId:
            server["profile.full"] = update.object("user_full_info")
            publish(Self.profileNames)
        case "updateFile":
            guard let file = update.object("file"), var upload = photoUpload, file.int("id") == upload.file else { return }
            let sent = Double(file.object("remote")?.int("uploaded_size") ?? 0), size = Double(file.int("expected_size") ?? 0)
            upload.progress = size > 0 ? min(1, sent / size) : 0
            let done = file.object("remote")?.bool("is_uploading_completed") == true
            photoUpload = upload
            if done { photoUploaded() } else { publish(Self.profileNames) }
        case "updateScopeNotificationSettings", "updateReactionNotificationSettings", "updateChatNotificationSettings", "updateSavedNotificationSounds":
            takeNotifications(update)
        case "updateLanguagePackStrings": takeLanguage(update)
        case "updateAccentColors", "updateProfileAccentColors": publish(["selectColor.state"])
        default: break
        }
    }

    // MARK: State

    func readProfile() {
        guard let me = account.store.myId else { return }
        read("profile.full", TDObject("getUserFullInfo", ["user_id": me]), inDemo: true, publishing: Self.profileNames + ["account.personalChannels"])
        read("profile.birthdayPrivacy", TDObject("getUserPrivacySettingRules", ["setting": ["@type": "userPrivacySettingShowBirthdate"]]), inDemo: true, publishing: Self.profileNames)
    }

    static func formatBirthday(_ birth: TDObject?) -> String? {
        guard let birth, let day = birth.int("day"), let month = birth.int("month"), day > 0 else { return nil }
        let year = birth.int("year").map { $0 > 0 ? ".\($0)" : "" } ?? ""
        return String(format: "%02d.%02d", day, month) + year
    }

    func profileData() -> Value {
        let store = account.store
        guard let me = store.myId, let user = store.users[me] else { return .null }
        let phone = user.raw.string("phone_number") ?? ""
        let full = server["profile.full"]
        var cached: [String: Value] = [:]
        if let full {
            cached["about"] = .string(full.object("bio")?.string("text") ?? "")
            if let text = Self.formatBirthday(full.object("birthdate")) { cached["formattedBirthday"] = .string(text) }
            if let business = full.object("business_info") {
                if let zone = business.object("opening_hours")?.string("time_zone_id") { cached["businessHoursTimeZoneId"] = .string(zone) }
                if let address = business.object("location")?.string("address") { cached["businessLocationAddress"] = .string(address) }
            }
        }
        let channel = (full?.int("personal_chat_id")).flatMap { $0 == 0 ? nil : store.chats[$0] }
        var birthdayPrivacy = Value.null
        if let rules = server["profile.birthdayPrivacy"]?.objects("rules") {
            let types = Set(rules.map(\.type))
            birthdayPrivacy = .string(types.contains("userPrivacySettingRuleAllowAll") ? "enableEveryone"
                : types.contains("userPrivacySettingRuleAllowContacts") ? "enableContacts" : "disableEveryone")
        }
        let limit = Int(store.options["bio_length_max"] as? Int64 ?? 70)
        let color = nameColorImage()
        return .record([
            "firstName": .string(user.firstName), "lastName": user.lastName.isEmpty ? .null : .string(user.lastName),
            "cachedProfile": full == nil ? .null : .record(LoomRecord(cached)),
            "defaultAboutLimit": .int(limit), "premiumAboutLimit": .int(max(limit, 140)),
            "premium": .bool(user.isPremium), "birthdayPrivacy": birthdayPrivacy,
            "username": user.username.map(Value.string) ?? .null, "usernames": .list(usernameItems().map { .record(["username": .string($0.name), "isActive": .bool($0.active)]) }),
            "phone": .string(phone), "formattedPhone": phone.isEmpty ? .null : .string(PhoneNumbers.formatted(phone)),
            "avatar": .string(avatars.name(forUser: user, id: me, size: 60)),
            "nameColor": .string(color.name), "nameColorWidth": .int(color.width),
            "channel": channel.map { .record(["title": .string($0.title)]) } ?? .null,
            "uploadProgress": photoUpload.map { .double($0.progress) } ?? .null, "uploadImage": photoUpload.map { .string("settings:photo:" + $0.path) } ?? .null,
        ])
    }

    func installAccount(_ libraries: LoomLibraries) {
        source(libraries, "editAccountInfo.state", load: { [weak self] in self?.readProfile() }) { [weak self] _ in self?.profileData() ?? .null }
        action(libraries, "editAccountInfo.open") { [weak self] args in self?.openProfilePart(args.first?.text ?? "") }
        libraries.implementAction("editAccountInfo.save") { [weak self] args, call in
            func text(_ i: Int) -> String? { args.indices.contains(i) && !args[i].isNull ? args[i].text : nil }
            self?.saveProfile(first: text(0), last: text(1), about: text(2)) { call.send("saveFinished", [.string($0)]) }
            call.reply()
        }
        libraries.implementAction("editAccountInfo.birthdayPicker") { [weak self] _, call in
            self?.pickBirthday { call.send("birthdayPicked", [.double($0.timeIntervalSince1970)]) }
            call.reply()
        }
        libraries.implementAction("editAccountInfo.setBirthday") { [weak self] args, call in
            self?.setBirthday(BirthdayCalendar.date(args.first)) { call.send("birthdayFinished", [.string($0)]) }
            call.reply()
        }
        action(libraries, "editAccountInfo.bioLimit") { [weak self] args in
            guard let self, let modals = self.modals else { return }
            let length = args.count > 1 ? args[1].text : ""
            modals.info(title: self.strings("Premium.Limits.LimitReached", fallback: "Limit Reached"),
                        text: "\(length) / \(Int(self.account.store.options["bio_length_max"] as? Int64 ?? 70))")
        }
        action(libraries, "editAccountInfo.pickPhoto") { [weak self] args in self?.pickPhoto(args.first?.text ?? "file") }
        action(libraries, "editAccountInfo.cancelPhoto") { [weak self] _ in self?.cancelPhoto() }
        for name in ["setActive", "cancelPending"] { action(libraries, "editAccountInfo." + name) { _ in } }

        installAccountLibrary(libraries)
        installUsernames(libraries)
        installSelectColor(libraries)
        source(libraries, "changePhoneIntro.state") { [weak self] _ in
            let phone = self?.me?.raw.string("phone_number") ?? ""
            return .record(["peer": self?.me == nil ? .null : .record(["formattedPhone": phone.isEmpty ? .null : .string(PhoneNumbers.formatted(phone))]),
                            "showsSticker": .bool(true), "stickerAvailable": .bool(true)])
        }
    }

    /// `account` alone: the personal channel's window has only that.
    func installAccountLibrary(_ libraries: LoomLibraries) {
        source(libraries, "account.canAdd") { [weak self] _ in .bool(self?.canAddAccount() ?? false) }
        source(libraries, "account.isPremium") { [weak self] _ in .bool(self?.isPremium ?? false) }
        source(libraries, "account.personalChannels", load: { [weak self] in
            self?.readProfile()
            self?.read("profile.channels", TDObject("getSuitablePersonalChats"), inDemo: true, publishing: ["account.personalChannels"])
        }) { [weak self] _ in self?.personalChannels() ?? .null }
        action(libraries, "account.setPersonalChannel") { [weak self] args in self?.setPersonalChannel(Int64(args.first?.text ?? "") ?? 0) }
        action(libraries, "account.add") { [weak self] _ in if let add = self?.onAddAccount { add() } else { self?.unbuilt("account.add") } }
        action(libraries, "account.logout") { [weak self] _ in if let logOut = self?.onLogOut { logOut() } else { self?.unbuilt("account.logout") } }
        libraries.implementAsync("account.logoutWarning") { _, call in call.reply(.null) }
    }

    func openProfilePart(_ id: String) {
        switch id {
        case "username": onPush?("settings.username", "EditAccount.Username", [:])
        case "phone": onPush?("settings.phone.intro", "EditAccount.ChangeNumber", [:])
        case "name_color": openColors()
        case "personal_channel": openPersonalChannel()
        case "birthday_privacy": openPrivacy("birthday")
        case "logout": if let onLogOut { onLogOut() } else { unbuilt("editAccountInfo.open(logout)") }
        default: unbuilt("editAccountInfo.open(\(id))")
        }
    }

    // MARK: Changes

    /// One request; "saved", or "failed" ("flood": too many tries).
    private func change(_ request: TDObject) async -> String {
        do {
            _ = try await account.client.request(request)
            return "saved"
        } catch {
            FileHandle.standardError.write(Data("alkugram: \(request.type): \(error)\n".utf8))
            let text = (error as? TDError)?.message ?? ""
            return text.contains("FLOOD") || text.contains("Too Many Requests") ? "flood" : "failed"
        }
    }

    func saveProfile(first: String?, last: String?, about: String?, done: @escaping (String) -> Void) {
        Task { @MainActor in
            var status = "saved"
            if first != nil || last != nil {
                status = await self.change(TDObject("setName", ["first_name": first ?? self.me?.firstName ?? "", "last_name": last ?? self.me?.lastName ?? ""]))
            }
            if status == "saved", let about {
                status = await self.change(TDObject("setBio", ["bio": about]))
                if status == "saved" { self.editFull { $0["bio"] = ["@type": "formattedText", "text": about, "entities": [Any]()] as [String: Any] } }
            }
            done(status == "flood" ? "failed" : status)
        }
    }

    /// Shows a confirmed change before TDLib tells the full profile anew.
    private func editFull(_ body: (inout [String: Any]) -> Void) {
        guard var fields = server["profile.full"]?.fields else { return }
        body(&fields)
        server["profile.full"] = TDObject(fields)
        publish(Self.profileNames)
    }

    func pickBirthday(_ picked: @escaping (Date) -> Void) {
        let dates = BirthdayCalendar(language: strings.language)
        let birth = (server["profile.full"] ?? server["privacy.me"])?.object("birthdate")
        let year = Int(birth?.int("year") ?? 0)
        let current = birth.map { dates.date(year: year > 0 ? year : BirthdayCalendar.noYear, month: Int($0.int("month") ?? 1), day: Int($0.int("day") ?? 1)) } ?? Date()
        modals?.open("calendar.picker", state: dates.state(current, scale: 2), width: 300, libraries: ["calendarPicker"], implement: { libraries in
            libraries.implement("calendarPicker.month") { BirthdayCalendar.date($0.first).map(dates.month) ?? .null }
            libraries.implement("calendarPicker.changeYear") { args in
                guard args.count > 1, let month = BirthdayCalendar.date(args[0]), let day = BirthdayCalendar.date(args[1]) else { return .null }
                return dates.changeYear(month: month, selectedDay: day, year: args.count > 2 ? args[2].asInt : nil)
            }
        }) { value in if let date = BirthdayCalendar.date(value) { picked(date) } }
    }

    func setBirthday(_ date: Date?, done: @escaping (String) -> Void) {
        let birth = date.map { date -> [String: Any] in
            let parts = BirthdayCalendar(language: strings.language).birthdate(date)
            return ["@type": "birthdate", "day": parts.day, "month": parts.month, "year": parts.year]
        }
        Task { @MainActor in
            let status = await self.change(TDObject("setBirthdate", ["birthdate": birth ?? NSNull()]))
            if status == "saved" { self.editFull { $0["birthdate"] = birth } }
            done(status == "saved" && date == nil ? "removed" : status)
        }
    }

    // MARK: Photo

    struct PhotoUpload {
        var photo: PhotoFile
        /// The picture shown while it uploads.
        var path: String { photo.still }
        var file: Int64 = 0
        var progress: Double = 0
    }

    func pickPhoto(_ kind: String) {
        choosePhoto(kind) { [weak self] in self?.uploadPhoto($0) }
    }

    /// A new photo: made in the avatar constructor ("customize"), or a picture or video of the user's cut to a square ("file").
    func choosePhoto(_ kind: String, _ done: @escaping (PhotoFile) -> Void) {
        if kind == "customize" { avatarConstructor?.open(.me, done: done); return }
        pickPicture? { [weak self] path in
            guard let path else { return }
            self?.photoEditors?.photo(path) { if let photo = $0 { done(photo) } }
        }
    }

    /// Lets the user turn, crop and draw on the picture with a round window, then sends the square as a JPEG.
    public func cropPhoto(_ path: String) {
        photoEditors?.square(path) { [weak self] file in if let file { self?.uploadPhoto(PhotoFile(path: file)) } }
    }

    static func picture(_ path: String) -> (bgra: [UInt8], width: Int, height: Int)? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        if let (pixels, w, h) = WebP.decodeAny([UInt8](data)) { return (pixels, w, h) }
        return ImageCodec.decode([UInt8](data)).map { ($0.bgra, $0.width, $0.height) }
    }

    /// A square of the picture as a JPEG of at most 1280 pixels, in the temporary directory.
    static func square(_ picture: (bgra: [UInt8], width: Int, height: Int), x: Double, y: Double, size: Double) -> String? {
        let side = max(160, min(1280, Int(size.rounded())))
        guard let bitmap = Bitmap(bgra: picture.bgra, width: picture.width, height: picture.height, stride: picture.width * 4),
              let canvas = Canvas(width: side, height: side) else { return nil }
        let s = Double(side) / size
        canvas.clear(Color(r: 1, g: 1, b: 1, a: 1))
        canvas.drawBitmap(bitmap, Matrix(s, 0, 0, s, -x * s, -y * s), alpha: 1, smooth: true)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-photo-\(UUID().uuidString).jpg").path
        return am_jpeg_write(path, canvas.pixels(), Int32(side), Int32(side)) == 0 ? path : nil
    }

    /// Uploads first (so the ring shows how far it is and a click can stop it), then sets the photo.
    func uploadPhoto(_ photo: PhotoFile) {
        cancelPhoto()
        let path = photo.still
        photoUpload = PhotoUpload(photo: photo)
        publish(Self.profileNames)
        let request = TDObject("preliminaryUploadFile", ["file": ["@type": "inputFileLocal", "path": photo.path], "file_type": ["@type": photo.fileType], "priority": 32])
        account.client.send(request) { [weak self] file in
            guard let self, self.photoUpload?.path == path else {
                if let id = file.int("id") { self?.account.client.send(TDObject("cancelPreliminaryUploadFile", ["file_id": id])) }
                return
            }
            guard file.type == "file", let id = file.int("id") else { self.photoFailed(); return }
            self.photoUpload?.file = id
            if file.object("remote")?.bool("is_uploading_completed") == true { self.photoUploaded() }
        }
    }

    private func photoFailed() {
        dropUpload()
        onError?(strings("UnknownError", fallback: "An error occurred, please try again later."))
    }

    private func dropUpload() {
        if let photo = photoUpload?.photo { for path in Set([photo.path, photo.still]) { try? FileManager.default.removeItem(atPath: path) } }
        photoUpload = nil
        publish(Self.profileNames)
    }

    private func photoUploaded() {
        guard let upload = photoUpload, upload.progress < 2 else { return }
        photoUpload?.progress = 2 // sent once
        let photo = upload.photo.input(uploaded: upload.file)
        Task { @MainActor in
            let status = await self.change(TDObject("setProfilePhoto", ["photo": photo, "is_public": false]))
            guard self.photoUpload?.path == upload.path else { return }
            if status == "saved" { self.dropUpload() } else { self.photoFailed() }
        }
    }

    func cancelPhoto() {
        // Once the photo is being set there is nothing left to stop.
        guard let upload = photoUpload, upload.progress < 2 else { return }
        if upload.file != 0 { account.client.send(TDObject("cancelPreliminaryUploadFile", ["file_id": upload.file])) }
        dropUpload()
    }

    // MARK: Emoji

    struct EmojiPick {
        /// nil: Remove.
        var id: String?
        /// 0: until it is changed.
        var seconds = 0
    }

    /// The window that chooses one custom emoji: sections of ids TDLib answers with (custom emoji ids, statuses or stickers).
    func chooseEmoji(title: String, sections: [(title: String, request: TDObject)], removes: Bool, timed: Bool = false,
                     done: @escaping (EmojiPick?) -> Void) {
        weak var opened: Modal?
        opened = modals?.open("alkugram.emoji.choose", title: title, state: [
            "removes": .bool(removes), "timed": .bool(timed),
        ]) { value in
            guard case let .record(pick)? = value else { done(nil); return }
            let id = pick["id"]?.text ?? ""
            done(EmojiPick(id: id.isEmpty ? nil : id, seconds: pick["seconds"]?.asInt ?? 0))
        }
        opened?.view.hostedLayers = pageLayers
        Task { @MainActor in
            var records: [Value] = []
            var seen = Set<String>()
            for section in sections {
                guard let result = try? await self.account.client.request(section.request) else { continue }
                let ids = Self.emojiIds(result).filter { seen.insert($0).inserted }.prefix(200)
                if !ids.isEmpty { records.append(.record(["title": .string(section.title), "ids": .list(ids.map(Value.string))])) }
            }
            opened?.view.runtime.set("sections", .list(records))
            opened?.view.runtime.set("ready", .bool(true))
        }
    }

    static func emojiIds(_ result: TDObject) -> [String] {
        func id(_ value: Any?) -> String? { (value as? String) ?? (value as? NSNumber).map { $0.stringValue } }
        if let ids = result["custom_emoji_ids"] as? [Any] { return ids.compactMap(id) }
        if result.type == "stickers" { return result.objects("stickers").compactMap { id($0.object("full_type")?["custom_emoji_id"]) } }
        return result.objects("emoji_statuses").compactMap { id($0.object("type")?["custom_emoji_id"]) }
    }

    /// Settings ▸ Set Emoji Status, and a click on the status by the name.
    public func openEmojiStatus() {
        guard isPremium else { onPremium(); return }
        let has = me?.raw.object("emoji_status") != nil
        chooseEmoji(title: strings(has ? "AccountSettings.ChangeStatus" : "AccountSettings.UpdateStatus"),
                    sections: [("", TDObject("getRecentEmojiStatuses")), ("", TDObject("getThemedEmojiStatuses")), ("", TDObject("getDefaultEmojiStatuses"))],
                    removes: has, timed: true) { [weak self] pick in
            guard let self, let pick else { return }
            var status: Any = NSNull()
            if let id = pick.id {
                status = ["@type": "emojiStatus", "type": ["@type": "emojiStatusTypeCustomEmoji", "custom_emoji_id": id] as [String: Any],
                          "expiration_date": pick.seconds > 0 ? Int(Date().timeIntervalSince1970) + pick.seconds : 0] as [String: Any]
            }
            self.serverChange(TDObject("setEmojiStatus", ["emoji_status": status]), apply: {}, revert: {})
        }
    }

    // MARK: Personal channel

    func personalChannels() -> Value {
        guard let chats = server["profile.channels"] else { return .record(["ready": .bool(false), "channels": .list([]), "selected": .string("")]) }
        let ids = (chats["chat_ids"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value }
        let selected = server["profile.full"]?.int("personal_chat_id") ?? 0
        return .record([
            "ready": .bool(true), "selected": .string(selected == 0 ? "" : String(selected)),
            "channels": .list(ids.compactMap { account.store.chats[$0] }.map { chat in
                let count = chat.raw.object("type")?.int("supergroup_id").flatMap { account.store.memberCounts["s\($0)"] } ?? 0
                return .record(["id": .string(String(chat.id)), "avatar": .string(avatars.name(for: chat, size: 30)), "title": .string(chat.title),
                                "subscribers": count > 0 ? .int(count) : .null])
            }),
        ])
    }

    func openPersonalChannel() {
        modals?.open("settings.personalchannel", libraries: ["account", "navigate"], implement: { [weak self] libraries in
            guard let self else { return }
            self.installAccountLibrary(libraries)
            self.action(libraries, "navigate.createChannel") { [weak self] _ in self?.unbuilt("navigate.createChannel") }
        }) { _ in }?.view.hostedLayers = pageLayers
    }

    func setPersonalChannel(_ id: Int64) {
        let before = server["profile.full"]
        var fields = before?.fields ?? ["@type": "userFullInfo"]
        fields["personal_chat_id"] = id
        let names = Self.profileNames + ["account.personalChannels"]
        serverChange(TDObject("setPersonalChat", ["chat_id": id]), apply: { server["profile.full"] = TDObject(fields); publish(names) },
                     revert: { [weak self] in self?.server["profile.full"] = before; self?.publish(names) })
    }

    // MARK: Usernames

    struct Username: Equatable {
        var name: String
        var active: Bool
        var editable: Bool
    }

    func usernameItems() -> [Username] {
        guard let names = me?.raw.object("usernames") else { return [] }
        let editable = names.string("editable_username") ?? ""
        func list(_ key: String, _ active: Bool) -> [Username] {
            (names[key] as? [String] ?? []).map { Username(name: $0, active: active, editable: $0 == editable) }
        }
        return list("active_usernames", true) + list("disabled_usernames", false)
    }

    /// The format the server asks for, before it is asked (the Mac's AddressNameValidation).
    static func usernameProblem(_ name: String) -> String? {
        if name.hasPrefix("_") { return "underscoreStart" }
        if name.hasSuffix("_") { return "underscoreEnd" }
        if let first = name.first, first.isASCII, first.isNumber { return "digitStart" }
        if name.contains(where: { !($0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "_") }) { return "invalidCharacters" }
        return name.count < 5 ? "tooShort" : nil
    }

    func installUsernames(_ libraries: LoomLibraries) {
        let names = ["usernames.list"] + Self.profileNames
        source(libraries, "usernames.list") { [weak self] _ in
            guard let self, self.me != nil else { return .record(["username": .string(""), "items": .null]) }
            let items = self.usernameItems()
            return .record(["username": .string(items.first { $0.editable }?.name ?? ""),
                            "items": .list(items.map { .record(["username": .string($0.name), "active": .bool($0.active), "editable": .bool($0.editable)]) })])
        }
        libraries.implement("usernames.filter") { args in
            .string((args.first?.text ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_").inverted))
        }
        libraries.implementSource("usernames.check") { [weak self] args, _, emit in
            guard let self, let name = args.first, !name.isNull else { emit(.null); return {} }
            let text = name.text
            func answer(_ fields: [String: Value]) { emit(.record(LoomRecord(fields.merging(["username": name]) { $1 }))) }
            if text.isEmpty || text == self.usernameItems().first(where: \.editable)?.name { answer([:]); return {} }
            if let problem = Self.usernameProblem(text) { answer(["kind": "invalidFormat", "format": .string(problem)]); return {} }
            answer(["kind": "checking"])
            let task = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                let result = try? await self.account.client.request(TDObject("checkChatUsername", ["chat_id": self.account.store.myId ?? 0, "username": text]))
                guard !Task.isCancelled else { return }
                let states = ["checkChatUsernameResultOk": "available", "checkChatUsernameResultUsernameOccupied": "taken", "checkChatUsernameResultUsernamePurchasable": "purchaseAvailable"]
                answer(["kind": "availability", "availability": .string(states[result?.type ?? ""] ?? "invalid")])
            }
            return { task.cancel() }
        }
        action(libraries, "usernames.save") { [weak self] args in
            self?.serverChange(TDObject("setUsername", ["username": args.first?.text ?? ""]), apply: {}, revert: { self?.publish(names) })
        }
        action(libraries, "usernames.setActive") { [weak self] args in
            guard args.count == 2 else { return }
            self?.serverChange(TDObject("toggleUsernameIsActive", ["username": args[0].text, "is_active": args[1].isTruthy]), apply: {}, revert: { self?.publish(names) })
        }
        action(libraries, "usernames.reorder") { [weak self] args in
            guard let self else { return }
            let active = Set(self.usernameItems().filter(\.active).map(\.name))
            let order = (args.first?.asList ?? []).map(\.text).filter(active.contains)
            self.serverChange(TDObject("reorderActiveUsernames", ["usernames": order]), apply: {}, revert: { self.publish(names) })
        }
        action(libraries, "usernames.fragment") { [weak self] args in
            let name = (args.first?.text ?? "").addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "_"))) ?? ""
            self?.onOpenURL?("https://fragment.com/username/" + name)
        }
    }
}

extension SettingsLibrary {
    /// A Settings row that opens a window instead of a page; false: not one of them.
    public func openRow(_ id: String) -> Bool {
        if let open = rowOpeners[id] { return open() }
        switch id {
        case "setStatus", "info-status": openEmojiStatus()
        case "setProfileColor":
            colorDraft = nil // the page starts from what is set
            return false
        default: return false
        }
        return true
    }
}
