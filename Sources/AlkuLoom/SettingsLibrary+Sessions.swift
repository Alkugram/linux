import AlkuCore
import Foundation
import LoomCore
import LoomUI
import LoomLinux
import TDClient

/// Settings ▸ Devices: the active sessions, ending one or all others, how long an unused one lives, this device's name and
/// linking another device by its sign-in QR code; and the connected websites. `sessions`, `session`, `device` and `webSessions`
/// of the Mac over TDLib. The Mac's documents ask before anything is ended.
extension SettingsLibrary {
    // MARK: Requests

    /// Sends a change and answers a document's event with how it went: "success", "freshReset" (Telegram lets a new session
    /// end others only after a day) or "error".
    func sendChange(_ request: TDObject, _ event: String, _ call: LoomCall, then: (() -> Void)? = nil) {
        account.client.send(request) { result in
            var status = "success"
            if result.type == "error" {
                status = (result.string("message") ?? "").contains("FRESH_RESET") ? "freshReset" : "error"
                FileHandle.standardError.write(Data("alkugram: \(request.type): \(result.string("message") ?? "")\n".utf8))
            }
            if !event.isEmpty { call.send(event, [.string(status)]) }
            if status == "success" { then?() }
        }
        call.reply()
    }

    func reloadSessions() { read("sessions", TDObject("getActiveSessions"), inDemo: true, publishing: ["sessions.list", "notifications.preferences"]) }

    var sessions: [TDObject] { server["sessions"]?.objects("sessions") ?? [] }

    // MARK: List

    func sessionRecord(_ session: TDObject, now: Int) -> Value {
        let current = session.bool("is_current")
        let app = (session.string("application_name") ?? "") + " " + String((session.string("application_version") ?? "").prefix(30))
            + ", " + (session.string("platform") ?? "") + " " + (session.string("system_version") ?? "")
        let date = current ? "" : ChatListLibrary.formatDate(Int(session.int("last_active_date") ?? 0), now: Date(timeIntervalSince1970: TimeInterval(now)))
        let place = (session.string("ip_address") ?? "") + " " + (session.string("location") ?? "")
        return .record([
            "id": .string(session.int("id").map { String($0) } ?? "0"), "icon": .string("settings:session:" + SessionIcons.kind(session)),
            "title": .string(session.string("device_model") ?? ""), "displayTitle": current ? deviceName.map(Value.string) ?? .null : .null,
            "app": .string(app.trimmingCharacters(in: .whitespaces)), "location": .string(place.trimmingCharacters(in: .whitespaces)),
            "date": .string(date), "current": .bool(current),
        ])
    }

    func sessionsData() -> Value {
        let now = Int(Date().timeIntervalSince1970)
        guard let result = server["sessions"] else {
            return .record(["loaded": .bool(false), "current": .null, "incomplete": .list([]), "others": .list([]), "hasOthers": .bool(false), "ttlDays": .int(0)])
        }
        let current = sessions.first { $0.bool("is_current") }
        let others = sessions.filter { !$0.bool("is_current") }.sorted { ($0.int("last_active_date") ?? 0) > ($1.int("last_active_date") ?? 0) }
        return .record([
            "loaded": .bool(true), "current": current.map { sessionRecord($0, now: now) } ?? .null,
            "incomplete": .list(others.filter { $0.bool("is_password_pending") }.map { sessionRecord($0, now: now) }),
            "others": .list(others.filter { !$0.bool("is_password_pending") }.map { sessionRecord($0, now: now) }),
            "hasOthers": .bool(!others.isEmpty), "ttlDays": .int(Int(result.int("inactive_session_ttl_days") ?? 180)),
        ])
    }

    // MARK: This device's name

    /// The name the user gave this device; TDLib sends it with the next start (`device_model`), so other devices see it then.
    var deviceName: String? { settings.string(AccountConfig.deviceNameKey).flatMap { $0.isEmpty ? nil : $0 } }

    func renameDevice() {
        modals?.open("sessions.renamedevice", state: ["name": .string(deviceName ?? "")], libraries: ["device"], implement: { [weak self] libraries in
            libraries.implementSource("device.systemName") { _, _, emit in emit(.string(AccountConfig.defaultDeviceName)); return {} }
            libraries.implementAction("device.rename") { args, call in
                let name = (args.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                self?.settings.set(AccountConfig.deviceNameKey, name)
                self?.publish(["sessions.list"])
                self?.sessionDetailsChanged?()
                call.reply()
            }
        }) { _ in }
    }

    // MARK: One session

    static func longDate(_ date: Int64, language: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = TimeFormat.locale(language: language)
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(date)))
    }

    func sessionDetails(_ session: TDObject) -> Value {
        let current = session.bool("is_current"), kind = SessionIcons.kind(session), active = session.int("last_active_date") ?? 0
        let monochrome = palette?.isMonochrome == true, color = SessionIcons.color(kind)
        let light = Int((0.2126 * Double(color >> 16) + 0.7152 * Double(color >> 8 & 0xff) + 0.0722 * Double(color & 0xff)).rounded())
        let seen = current ? strings("Peer.Status.online") : PeerStatus.presence(TDObject("userStatusOffline", ["was_online": active]), strings: strings).0
        func text(_ key: String) -> Value { .string(session.string(key) ?? "") }
        return .record([
            "device": text("device_model"), "renamedDevice": current ? deviceName.map(Value.string) ?? .null : .null,
            "displayName": .string((current ? deviceName : nil) ?? session.string("device_model") ?? ""), "renamedWhileOpen": .bool(false),
            "app": text("application_name"), "version": text("application_version"), "platform": text("platform"), "system": text("system_version"),
            "official": .bool(session.bool("is_official_application")), "ip": text("ip_address"), "country": text("location"), "region": .string(""),
            "secret": .bool(session.bool("can_accept_secret_chats")), "calls": .bool(session.bool("can_accept_calls")),
            "sticker": .string("device_" + kind), "stickerRGB": .int(monochrome ? light << 16 | light << 8 | light : color), "stickerKeyPaths": .list([]),
            "lastSeen": .string(seen), "firstSignedAt": .string(Self.longDate(session.int("log_in_date") ?? 0, language: strings.language)),
            "lastActive": .string(Self.longDate(active, language: strings.language)),
        ])
    }

    /// The session's window (sessions.session.loom).
    public func openSession(_ id: Int64) {
        guard let session = sessions.first(where: { $0.int("id") == id }) else { return }
        weak var opened: Modal?
        opened = modals?.open("sessions.session", state: ["current": .bool(session.bool("is_current"))], libraries: ["session"], implement: { [weak self] libraries in
            guard let self else { return }
            libraries.implementSource("session.details") { [weak self] _, _, emit in
                let update = { [weak self] in
                    if let self, let now = self.sessions.first(where: { $0.int("id") == id }) { emit(self.sessionDetails(now)) }
                }
                self?.sessionDetailsChanged = update
                update()
                return { [weak self] in self?.sessionDetailsChanged = nil }
            }
            libraries.implementAction("session.setAcceptance") { [weak self] args, call in
                guard let self, args.count == 3 else { call.reply(); return }
                let on = args[2].isTruthy, calls = args[1].text == "calls", field = calls ? "can_accept_calls" : "can_accept_secret_chats"
                self.sendChange(TDObject(calls ? "toggleSessionCanAcceptCalls" : "toggleSessionCanAcceptSecretChats", ["session_id": id, field: on]),
                                args[0].text, call) {
                    self.updateSession(id) { $0[field] = on }
                    self.sessionDetailsChanged?()
                }
            }
            libraries.implementAction("session.terminate") { [weak self] args, call in
                guard let self else { call.reply(); return }
                self.sendChange(TDObject("terminateSession", ["session_id": id]), args.first?.text ?? "", call) { self.updateSession(id, nil) }
            }
            libraries.implementAction("session.rename") { [weak self] _, call in self?.renameDevice(); call.reply() }
            libraries.implementAction("session.reload") { [weak self] _, call in self?.reloadSessions(); call.reply() }
            // The map of an IP address's city needs a geocoder; the button is hidden (patches/sessions.session.patch).
            libraries.implementAction("session.resolveLocation") { args, call in call.send(args.first?.text ?? "", [.bool(false)]); call.reply() }
            libraries.implementAction("session.close") { _, call in opened?.finish(.null); call.reply() }
            for name in ["showLocation", "cancel"] { libraries.implementAction("session." + name) { _, call in call.reply() } }
        }) { _ in }
        opened?.view.hostedLayers = { AuthAnimationLayer.make($0.style.image) }
        opened?.view.handle("appear")
    }

    /// Changes or (nil) removes a session in the list read last, and reads the list again.
    func updateSession(_ id: Int64, _ change: ((inout [String: Any]) -> Void)?) {
        if var result = server["sessions"]?.fields {
            result["sessions"] = sessions.compactMap { session -> [String: Any]? in
                guard session.int("id") == id else { return session.fields }
                guard let change else { return nil }
                var fields = session.fields
                change(&fields)
                return fields
            }
            server["sessions"] = TDObject(result)
            publish(["sessions.list"])
        }
        reloadSessions()
    }

    func installSessions(_ libraries: LoomLibraries) {
        source(libraries, "sessions.list", load: { [weak self] in self?.reloadSessions() }) { [weak self] _ in self?.sessionsData() ?? .null }
        action(libraries, "sessions.loadMore") { _ in }
        action(libraries, "sessions.rename") { [weak self] _ in self?.renameDevice() }
        action(libraries, "sessions.preview") { [weak self] args in
            if args.first?.text == "link" { self?.linkDevice() } else if let id = Int64(args.first?.text ?? "") { self?.openSession(id) }
        }
        libraries.implementAction("sessions.setTtl") { [weak self] args, call in
            guard let self, let days = args.dropFirst().first?.asInt else { call.reply(); return }
            self.sendChange(TDObject("setInactiveSessionTtl", ["inactive_session_ttl_days": days]), args[0].text, call) {
                if var result = self.server["sessions"]?.fields {
                    result["inactive_session_ttl_days"] = days
                    self.server["sessions"] = TDObject(result)
                }
                self.publish(["sessions.list"])
            }
        }
        libraries.implementAction("sessions.terminateOthers") { [weak self] args, call in
            guard let self else { call.reply(); return }
            self.sendChange(TDObject("terminateAllOtherSessions"), args.first?.text ?? "", call) { self.reloadSessions() }
        }
        installWebSessions(libraries)
    }

    // MARK: Linking a device

    /// Signs another device in: its sign-in QR code (a screenshot or photo of it) or the link in the code. Asks first: whoever
    /// showed the code gets the whole account.
    public func linkDevice(_ link: String? = nil) {
        if let link { confirmLink(link); return }
        weak var modal: Modal?
        modal = modals?.open("alkugram.device.link", state: ["camera": .bool(scanLink != nil)]) { [weak self] value in
            if let link = value?.asString, !link.isEmpty { self?.confirmLink(link) }
        }
        modal?.onEmit = { [weak self] name, _ in
            if name == "camera" {
                if let modal { self?.modals?.cancel(modal) }
                self?.scanLink?()
                return
            }
            guard name == "picture" else { return }
            self?.pickPicture? { path in
                guard let path, let modal else { return }
                let link = Self.loginLink(inPicture: path)
                modal.view.runtime.set("link", .string(link ?? ""))
                modal.view.runtime.set("error", .bool(link == nil))
            }
        }
    }

    /// The camera saw a code; true when it was a sign-in link, which is asked about.
    public func scanned(_ text: String) -> Bool {
        guard Self.isLoginLink(text) else { return false }
        confirmLink(text)
        return true
    }

    /// The sign-in link of a QR code in a picture file.
    static func loginLink(inPicture path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path), let picture = ImageCodec.decode([UInt8](data)),
              let text = QRCodeReader.read(bgra: picture.bgra, width: picture.width, height: picture.height) else { return nil }
        return isLoginLink(text) ? text : nil
    }

    public static func isLoginLink(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.hasPrefix("tg://login?token=") || text.hasPrefix("tg:login?token=")
    }

    private func confirmLink(_ link: String) {
        guard Self.isLoginLink(link), let modals else { onError?(strings("AlkuGram.Link.Wrong")); return }
        modals.openAlert(title: strings("AlkuGram.Link.Confirm.Title"), text: strings("AlkuGram.Link.Confirm.Text"),
                         buttons: [.init("ok", strings("AlkuGram.Link.Confirm.OK"), .accent), .init("cancel", strings("Alert.Cancel"))]) { [weak self] button, _ in
            guard let self, button == "ok" else { return }
            self.account.client.send(TDObject("confirmQrCodeAuthentication", ["link": link.trimmingCharacters(in: .whitespacesAndNewlines)])) { result in
                if result.type == "error" {
                    let message = result.string("message") ?? ""
                    self.onError?(self.strings(message.contains("EXPIRED") ? "AlkuGram.Link.Expired" : message.contains("ALREADY") ? "AlkuGram.Link.Used" : "AlkuGram.Link.Wrong"))
                } else {
                    self.modals?.toast(result.string("device_model") ?? "", title: self.strings("NewSessionReview.Accept.Title"))
                    self.reloadSessions()
                }
            }
        }
    }

    // MARK: Connected websites

    func webSessionsData() -> Value {
        guard let result = server["privacy.websites"] else {
            return .record(["ready": .bool(false), "loading": .bool(true), "count": .int(0), "items": .list([])])
        }
        let now = Date(), sites = result.objects("websites")
        return .record([
            "ready": .bool(true), "loading": .bool(false), "count": .int(sites.count),
            "items": .list(sites.map { site in
                func text(_ key: String) -> Value { .string(site.string(key) ?? "") }
                let bot = site.int("bot_user_id") ?? 0, user = account.store.users[bot]
                return .record([
                    "id": .string(site.int("id").map { String($0) } ?? ""), "title": .string(user?.name ?? site.string("domain_name") ?? ""),
                    "avatar": .string(avatars.name(forUser: user, id: bot, size: 16)), "domain": text("domain_name"), "browser": text("browser"),
                    "platform": text("platform"), "ip": text("ip_address"), "region": text("location"),
                    "date": .string(ChatListLibrary.formatDate(Int(site.int("last_active_date") ?? 0), now: now)),
                ])
            }),
        ])
    }

    private func removeWebsites(_ id: Int64?) {
        let left = (server["privacy.websites"]?.objects("websites") ?? []).filter { id != nil && $0.int("id") != id }
        let request = id.map { TDObject("disconnectWebsite", ["website_id": $0]) } ?? TDObject("disconnectAllWebsites")
        serverChange(request, cache: "privacy.websites", value: TDObject("connectedWebsites", ["websites": left.map(\.fields)]),
                     publishing: ["webSessions.state", "privacySecurity.state"])
    }

    private func installWebSessions(_ libraries: LoomLibraries) {
        source(libraries, "webSessions.state", load: { [weak self] in
            self?.read("privacy.websites", TDObject("getConnectedWebsites"), inDemo: true, publishing: ["webSessions.state"])
        }) { [weak self] _ in self?.webSessionsData() ?? .null }
        action(libraries, "webSessions.remove") { [weak self] args in if let id = Int64(args.first?.text ?? "") { self?.removeWebsites(id) } }
        action(libraries, "webSessions.removeAll") { [weak self] _ in self?.removeWebsites(nil) }
    }
}
