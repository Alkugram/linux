import AlkuCore
import Foundation
import TDClient

/// Demo mode's answers for the security pages (the unit tests use it too): the proxies, sessions, privacy rules, the
/// two-step password, … as TDLib keeps them, so the pages run the same code as with an account. All invented.
public final class DemoSecurity {
    /// The window's (demo mode).
    public static var shared: DemoSecurity?
    let server: FakeTDServer
    static func object(_ type: String, _ fields: [String: Any] = [:]) -> [String: Any] { fields.merging(["@type": type]) { $1 } }
    static func error(_ message: String, _ code: Int = 400) -> TDObject { TDObject("error", ["code": code, "message": message]) }
    static let day = 86400
    var now: Int { Int(Date().timeIntervalSince1970) }

    // MARK: Sessions and websites

    public var sessions: [[String: Any]] = []
    public var sessionTtl = 180
    public var websites: [[String: Any]] = []

    private func installSessions() {
        func session(_ id: Int, _ device: String, _ app: String, _ version: String, _ platform: String, _ system: String, _ ip: String, _ place: String,
                     _ ago: Int, _ more: [String: Any] = [:]) -> [String: Any] {
            Self.object("session", ["id": String(id), "is_current": false, "is_password_pending": false, "is_unconfirmed": false, "can_accept_secret_chats": true,
                                    "can_accept_calls": true, "api_id": 1, "application_name": app, "application_version": version,
                                    "is_official_application": app.hasPrefix("Telegram"), "device_model": device, "platform": platform, "system_version": system,
                                    "log_in_date": now - ago - 40 * Self.day, "last_active_date": now - ago, "ip_address": ip, "location": place]).merging(more) { $1 }
        }
        sessions = [
            session(1, "Linux", "AlkuGram for Linux", AlkuGramVersion.string, "Linux", "Ubuntu 24.04", "192.0.2.12", "Amsterdam, Netherlands", 0, ["is_current": true]),
            session(2, "MacBook Pro", "AlkuGram", "12.4", "macOS", "macOS 26.1", "192.0.2.12", "Amsterdam, Netherlands", 3600),
            session(3, "iPhone 17 Pro", "AlkuGram", "12.4", "iOS", "26.1", "198.51.100.7", "Berlin, Germany", 2 * Self.day),
            session(4, "Pixel 9", "Telegram Android", "12.2.1", "Android", "SDK 35", "198.51.100.7", "Berlin, Germany", 9 * Self.day, ["can_accept_calls": false]),
            session(5, "Chrome 143", "Telegram Web", "A 10.9", "Web", "Windows", "203.0.113.44", "Lisbon, Portugal", 20 * Self.day, ["is_password_pending": true]),
        ]
        func site(_ id: Int, _ domain: String, _ bot: Int, _ browser: String, _ platform: String, _ ago: Int) -> [String: Any] {
            Self.object("connectedWebsite", ["id": String(id), "domain_name": domain, "bot_user_id": bot, "browser": browser, "platform": platform,
                                             "log_in_date": now - ago - 30 * Self.day, "last_active_date": now - ago, "ip_address": "192.0.2.12", "location": "Amsterdam, Netherlands"])
        }
        websites = [site(1, "comments.example.org", 2001, "Firefox", "Linux", 7200), site(2, "shop.example.com", 2002, "Chrome", "macOS", 5 * Self.day)]

        func change(_ request: TDObject, _ key: String) -> TDObject {
            guard let i = sessions.firstIndex(where: { $0["id"] as? String == request.string("session_id") ?? request.int("session_id").map({ String($0) }) }) else {
                return Self.error("SESSION_HASH_INVALID")
            }
            sessions[i][key] = request.bool(key)
            return TDObject("ok")
        }
        server.on("getActiveSessions") { [unowned self] _ in TDObject("sessions", ["sessions": sessions, "inactive_session_ttl_days": sessionTtl]) }
        server.on("terminateSession") { [unowned self] request in
            sessions.removeAll { $0["id"] as? String == request.int("session_id").map { String($0) } }
            return TDObject("ok")
        }
        server.on("terminateAllOtherSessions") { [unowned self] _ in sessions.removeAll { $0["is_current"] as? Bool != true }; return TDObject("ok") }
        server.on("setInactiveSessionTtl") { [unowned self] request in sessionTtl = Int(request.int("inactive_session_ttl_days") ?? 180); return TDObject("ok") }
        server.on("toggleSessionCanAcceptCalls") { change($0, "can_accept_calls") }
        server.on("toggleSessionCanAcceptSecretChats") { change($0, "can_accept_secret_chats") }
        server.on("confirmQrCodeAuthentication") { [unowned self] request in
            guard request.string("link")?.contains("expired") != true else { return Self.error("AUTH_TOKEN_EXPIRED") }
            let linked = session(100 + sessions.count, "Windows PC", "Telegram Desktop", "6.4", "Windows", "Windows 11", "192.0.2.12", "Amsterdam, Netherlands", 0)
            sessions.append(linked)
            return TDObject(linked)
        }
        server.on("getConnectedWebsites") { [unowned self] _ in TDObject("connectedWebsites", ["websites": websites]) }
        server.on("disconnectWebsite") { [unowned self] request in
            websites.removeAll { $0["id"] as? String == request.int("website_id").map { String($0) } }
            return TDObject("ok")
        }
        server.on("disconnectAllWebsites") { [unowned self] _ in websites = []; return TDObject("ok") }
    }

    // MARK: Privacy

    /// The rules by TDLib's setting.
    public var rules: [String: TDObject] = [:]
    public var readDates = true
    public var newChats: [String: Any] = object("newChatPrivacySettings", ["allow_new_chats_from_unknown_users": true, "incoming_paid_message_star_count": 0])
    public var blocked: [Int64] = [2004, 2006]
    public var autoDelete = 0
    public var accountTtl = 180
    /// Our own full info; the other users' is DemoInfo's.
    public var me: [String: Any] = object("userFullInfo", [
        "bio": object("formattedText", ["text": "Hello from Linux", "entities": [Any]()]), "birthdate": object("birthdate", ["day": 5, "month": 11, "year": 0]),
        "gift_settings": object("giftSettings", ["show_gift_button": true, "accepted_gift_types": object("acceptedGiftTypes", [
            "unlimited_gifts": true, "limited_gifts": true, "upgraded_gifts": true, "gifts_from_channels": true, "premium_subscription": true])]),
    ])

    private func installPrivacy() {
        for (_, setting) in SettingsLibrary.privacyKeys { rules[setting] = PrivacyRules(mode: .everybody).td }
        for key in ["phoneNumber", "groupInvitations", "birthday"] {
            rules[SettingsLibrary.privacyKeys.first { $0.key == key }!.setting] = PrivacyRules(mode: .contacts).td
        }
        var presence = PrivacyRules(mode: .everybody)
        presence.denied = [2005, 2006]
        rules["userPrivacySettingShowStatus"] = presence.td
        rules["userPrivacySettingAllowPeerToPeerCalls"] = PrivacyRules(mode: .contacts).td
        rules["userPrivacySettingAllowFindingByPhoneNumber"] = PrivacyRules(mode: .everybody).td
        rules["userPrivacySettingAllowUnpaidMessages"] = PrivacyRules(mode: .nobody).td
        server.on("getUserPrivacySettingRules") { [unowned self] in rules[$0.object("setting")?.type ?? ""] ?? Self.error("PRIVACY_KEY_INVALID") }
        server.on("setUserPrivacySettingRules") { [unowned self] request in
            rules[request.object("setting")?.type ?? ""] = request.object("rules")
            return TDObject("ok")
        }
        server.on("getUserFullInfo", when: { $0.int("user_id") == 1000 }) { [unowned self] request in
            request.int("user_id") == 1000 ? TDObject(me) : Self.error("Not found", 404)
        }
        server.on("setGiftSettings") { [unowned self] in me["gift_settings"] = $0.object("settings")?.fields; return TDObject("ok") }
        server.on("getReadDatePrivacySettings") { [unowned self] _ in TDObject("readDatePrivacySettings", ["show_read_date": readDates]) }
        server.on("setReadDatePrivacySettings") { [unowned self] in readDates = $0.object("settings")?.bool("show_read_date") ?? true; return TDObject("ok") }
        server.on("getNewChatPrivacySettings") { [unowned self] _ in TDObject(newChats) }
        server.on("setNewChatPrivacySettings") { [unowned self] in newChats = $0.object("settings")?.fields ?? newChats; return TDObject("ok") }
        server.on("getBlockedMessageSenders") { [unowned self] request in
            let from = Int(request.int("offset") ?? 0), page = blocked.dropFirst(from).prefix(Int(request.int("limit") ?? 100))
            return TDObject("messageSenders", ["total_count": blocked.count, "senders": page.map {
                $0 > 0 ? Self.object("messageSenderUser", ["user_id": $0]) : Self.object("messageSenderChat", ["chat_id": $0])
            }])
        }
        server.on("setMessageSenderBlockList") { [unowned self] request in
            guard let sender = request.object("sender_id") else { return Self.error("PEER_ID_INVALID") }
            let id = SettingsLibrary.senderId(sender)
            blocked.removeAll { $0 == id }
            if request.object("block_list")?.type == "blockListMain" { blocked.insert(id, at: 0) }
            return TDObject("ok")
        }
        server.on("getDefaultMessageAutoDeleteTime") { [unowned self] _ in TDObject("messageAutoDeleteTime", ["time": autoDelete]) }
        server.on("setDefaultMessageAutoDeleteTime") { [unowned self] in
            autoDelete = Int($0.object("message_auto_delete_time")?.int("time") ?? 0)
            return TDObject("ok")
        }
        server.on("getAccountTtl") { [unowned self] _ in TDObject("accountTtl", ["days": accountTtl]) }
        server.on("setAccountTtl") { [unowned self] in accountTtl = Int($0.object("ttl")?.int("days") ?? 180); return TDObject("ok") }
        server.on("setOption") { [unowned self] request in
            server.push(TDObject("updateOption", ["name": request.string("name") ?? "", "value": request.object("value")?.fields ?? [:]]))
            return TDObject("ok")
        }
    }

    // MARK: Two-step verification and the sign-in email

    /// The two-step password; empty: off. The demo's hint says what it is. Every emailed code is 12345 (the sign-in email's
    /// 123456); other codes are refused.
    public var password = "demo"
    public var passwordHint = "the word demo"
    public var recoveryEmail = "me@example.org"
    /// A recovery address waiting for its code, and the password that comes with it.
    public var pendingRecovery: (email: String, password: String?, hint: String)?
    public var resetDate = 0
    public var loginEmail = ""

    private static func pattern(_ email: String) -> String { email.isEmpty ? "" : "\(email.prefix(1))***@\(email.split(separator: "@").last ?? "")" }
    private func codeInfo(_ email: String, _ length: Int) -> [String: Any] {
        Self.object("emailAddressAuthenticationCodeInfo", ["email_address_pattern": Self.pattern(email), "length": length])
    }
    private func passwordState() -> TDObject {
        var fields: [String: Any] = ["has_password": !password.isEmpty, "password_hint": passwordHint, "has_recovery_email_address": !recoveryEmail.isEmpty,
                                     "has_passport_data": false, "login_email_address_pattern": Self.pattern(loginEmail), "pending_reset_date": resetDate]
        if let pendingRecovery { fields["recovery_email_address_code_info"] = codeInfo(pendingRecovery.email, 5) }
        return TDObject("passwordState", fields)
    }

    private func installPassword() {
        let wrong = Self.error("PASSWORD_HASH_INVALID")
        server.on("getPasswordState") { [unowned self] _ in passwordState() }
        server.on("getRecoveryEmailAddress") { [unowned self] request in
            request.string("password") == password ? TDObject("recoveryEmailAddress", ["recovery_email_address": recoveryEmail]) : wrong
        }
        server.on("setPassword") { [unowned self] request in
            guard request.string("old_password") == password else { return wrong }
            let new = request.string("new_password") ?? "", hint = request.string("new_hint") ?? "", email = request.string("new_recovery_email_address") ?? ""
            if request.bool("set_recovery_email_address"), !email.isEmpty {
                guard SettingsLibrary.isEmail(email) else { return Self.error("EMAIL_INVALID") }
                pendingRecovery = (email, new, hint)
            } else {
                (password, passwordHint) = (new, new.isEmpty ? "" : hint)
                if new.isEmpty { recoveryEmail = ""; pendingRecovery = nil }
            }
            return passwordState()
        }
        server.on("setRecoveryEmailAddress") { [unowned self] request in
            guard request.string("password") == password else { return wrong }
            guard let email = request.string("new_recovery_email_address"), SettingsLibrary.isEmail(email) else { return Self.error("EMAIL_INVALID") }
            pendingRecovery = (email, nil, "")
            return passwordState()
        }
        server.on("checkRecoveryEmailAddressCode") { [unowned self] request in
            guard request.string("code") == "12345", let pending = pendingRecovery else { return Self.error("CODE_INVALID") }
            recoveryEmail = pending.email
            if let new = pending.password { (password, passwordHint) = (new, pending.hint) }
            pendingRecovery = nil
            return passwordState()
        }
        server.on("cancelRecoveryEmailAddressVerification") { [unowned self] _ in pendingRecovery = nil; return passwordState() }
        server.on("requestPasswordRecovery") { [unowned self] _ in TDObject(codeInfo(recoveryEmail, 5)) }
        server.on("recoverPassword") { [unowned self] request in
            guard request.string("recovery_code") == "12345" else { return Self.error("CODE_INVALID") }
            (password, passwordHint, recoveryEmail) = (request.string("new_password") ?? "", "", "")
            return passwordState()
        }
        server.on("resetPassword") { [unowned self] _ in
            resetDate = now + 7 * Self.day
            return TDObject("resetPasswordResultPending", ["pending_reset_date": resetDate])
        }
        server.on("cancelPasswordReset") { [unowned self] _ in resetDate = 0; return TDObject("ok") }
        var newLogin = ""
        server.on("setLoginEmailAddress") { [unowned self] request in
            newLogin = request.string("new_login_email_address") ?? ""
            return newLogin.hasSuffix("@example.invalid") ? Self.error("EMAIL_NOT_ALLOWED") : TDObject(codeInfo(newLogin, 6))
        }
        server.on("checkLoginEmailAddressCode") { [unowned self] request in
            guard request.object("code")?.string("code") == "123456" else { return Self.error("EMAIL_CODE_INVALID") }
            loginEmail = newLogin
            return TDObject("ok")
        }
    }

    // MARK: Proxies

    public var proxies: [[String: Any]] = []

    public init(_ server: FakeTDServer) {
        self.server = server
        installProxies()
        installSessions()
        installPrivacy()
        installPassword()
    }

    private func connection(_ state: String) {
        server.push(TDObject("updateConnectionState", ["state": Self.object("connectionState" + state)]))
    }

    private func installProxies() {
        func proxy(_ id: Int, _ host: String, _ port: Int, _ type: [String: Any], enabled: Bool = false) -> [String: Any] {
            Self.object("addedProxy", ["id": id, "last_used_date": now - id * 100, "is_enabled": enabled, "comment": "",
                                       "proxy": Self.object("proxy", ["server": host, "port": port, "type": type])])
        }
        proxies = [
            proxy(1, "proxy.example.org", 443, Self.object("proxyTypeMtproto", ["secret": "dd000102030405060708090a0b0c0d0e0f"]), enabled: true),
            proxy(2, "socks.example.net", 1080, Self.object("proxyTypeSocks5", ["username": "demo", "password": "demo"])),
            proxy(3, "198.51.100.7", 1080, Self.object("proxyTypeSocks5", ["username": "", "password": ""])),
        ]
        func enable(_ id: Int64?) {
            for index in proxies.indices {
                let on = id != nil && (proxies[index]["id"] as? Int).map(Int64.init) == id
                proxies[index]["is_enabled"] = on
                if on { proxies[index]["last_used_date"] = now }
            }
            connection(id == nil ? "Connecting" : "ConnectingToProxy")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.connection("Ready") }
        }
        func index(_ request: TDObject) -> Int? { proxies.firstIndex { ($0["id"] as? Int).map(Int64.init) == request.int("proxy_id") } }
        server.on("getProxies") { [unowned self] _ in TDObject("addedProxies", ["proxies": proxies]) }
        server.on("pingProxy") { request in
            request.object("proxy")?.string("server") == "198.51.100.7" ? Self.error("Connection timed out") : TDObject("seconds", ["seconds": 0.048])
        }
        server.on("enableProxy") { request in
            guard index(request) != nil else { return Self.error("Unknown proxy identifier") }
            enable(request.int("proxy_id"))
            return TDObject("ok")
        }
        server.on("disableProxy") { _ in enable(nil); return TDObject("ok") }
        server.on("removeProxy") { [unowned self] request in
            guard let index = index(request) else { return Self.error("Unknown proxy identifier") }
            if proxies.remove(at: index)["is_enabled"] as? Bool == true { enable(nil) }
            return TDObject("ok")
        }
        func set(_ request: TDObject, at index: Int?) -> TDObject {
            let id = index.flatMap { proxies[$0]["id"] as? Int } ?? (proxies.compactMap { $0["id"] as? Int }.max() ?? 0) + 1
            let added = proxy(id, "", 0, [:]).merging(["proxy": request.object("proxy")?.fields ?? [:], "last_used_date": 0]) { $1 }
            if let index { proxies[index] = added } else { proxies.append(added) }
            if request.bool("enable") { enable(Int64(id)) }
            return TDObject(added)
        }
        server.on("addProxy") { set($0, at: nil) }
        server.on("editProxy") { request in
            guard let index = index(request) else { return Self.error("Unknown proxy identifier") }
            return set(request, at: index)
        }
    }
}
