import Foundation

/// What may never be printed: passwords, codes, keys and links that sign someone in. Everything that shows a request
/// or an answer (demo mode's log, FakeTDServer's requests in a failed test, TDSchema's problems, `"\(object)"`) goes
/// through `redacted`; only `json()`, which TDLib reads, keeps the values.
extension TDObject {
    /// Fields whose value is always hidden. `code` only as a text: TDLib's errors have a number of that name.
    static let secretFields: Set<String> = [
        "password", "old_password", "new_password", "new_hint", "password_hint", "secret", "code", "recovery_code", "token",
        "new_encryption_key", "key_hash", "database_encryption_key", "api_hash", "phone_number", "link",
        "new_recovery_email_address", "recovery_email_address", "new_login_email_address", "email_address",
        "ip_address", "location", "stream_key",
        // Orders and what a payment provider gave for a card.
        "verification_url", "street_line1", "street_line2", "postal_code",
    ]
    /// Links are secret only where they carry a sign-in token.
    private static let linkOwners: Set<String> = ["confirmQrCodeAuthentication", "authorizationStateWaitOtherDeviceConfirmation"]
    static let hidden = "<hidden>"

    static func isSecret(_ field: String, of type: String) -> Bool {
        if field == "link" { return linkOwners.contains(type) }
        // A bot's login address and a mini app's carry who the user is, signed by Telegram.
        if field == "url" { return ["httpUrl", "webAppUrl", "paymentProviderOther", "paymentOption"].contains(type) }
        if field == "data" { return type == "inputCredentialsNew" }
        if field == "username" { return type.hasPrefix("proxyType") }
        if field == "location" { return type == "session" || type == "connectedWebsite" || type == "unconfirmedSession" }
        return secretFields.contains(field)
    }

    /// The object with every secret text replaced by `<hidden>`; an empty one stays empty, since that it is missing is
    /// what one looks for.
    public var redacted: TDObject { TDObject(Self.redact(fields)) }

    private static func redact(_ fields: [String: Any]) -> [String: Any] {
        let type = fields["@type"] as? String ?? ""
        return fields.reduce(into: [:]) { result, field in
            let (key, value) = field
            if isSecret(key, of: type), let text = value as? String { result[key] = text.isEmpty ? "" : hidden }
            else { result[key] = redact(value) }
        }
    }

    static func redact(_ value: Any) -> Any {
        if let fields = value as? [String: Any] { return redact(fields) }
        if let list = value as? [Any] { return list.map(redact) }
        return value
    }
}
