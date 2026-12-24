import Foundation

/// What a mini app may ask for, and who may ask (the Mac's WebAppBridgeSecurity). Pages come from bots and are not
/// trusted: an event that is not listed here does nothing, and one that touches the user's data counts only from the
/// site the bot's address led to. docs/bots.md has the same list with what each does.
public enum WebAppBridge {
    /// Events that reach WebAppSession.
    static let allowed: Set<String> = [
        // The window.
        "iframe_ready", "web_app_ready", "web_app_close", "web_app_expand", "web_app_request_theme", "web_app_request_viewport",
        "web_app_request_safe_area", "web_app_request_content_safe_area", "web_app_setup_closing_behavior",
        "web_app_setup_main_button", "web_app_setup_secondary_button", "web_app_setup_back_button", "web_app_setup_settings_button",
        "web_app_set_background_color", "web_app_open_popup",
        // Each asks the user first.
        "web_app_open_link", "web_app_request_phone", "web_app_request_write_access",
        // The app's own data with its bot, and places in this app.
        "web_app_data_send", "web_app_invoke_custom_method", "web_app_switch_inline_query", "web_app_open_tg_link",
        "web_app_device_storage_save_key", "web_app_device_storage_get_key", "web_app_device_storage_clear",
        // The desktop's keyring, and the camera after a question (WebAppSecrets.swift).
        "web_app_secure_storage_save_key", "web_app_secure_storage_get_key", "web_app_secure_storage_restore_key", "web_app_secure_storage_clear", "web_app_open_scan_qr_popup", "web_app_close_scan_qr_popup",
        // Each asks the user first (WebAppSession+Requests.swift).
        "web_app_check_location", "web_app_request_location", "web_app_read_text_from_clipboard", "web_app_request_file_download", "web_app_request_fullscreen", "web_app_exit_fullscreen",
        "web_app_share_to_story", "web_app_set_emoji_status", "web_app_request_emoji_status_access", "web_app_send_prepared_message", "web_app_request_chat", "web_app_open_invoice",
        "share_score", "share_game",
    ]

    /// What a game may send, and nothing else.
    static let games: Set<String> = ["share_score", "share_game"]

    /// Events about the user, their account or their data: only from the app's own site.
    static let sensitive: Set<String> = ["web_app_secure_storage_save_key", "web_app_secure_storage_get_key", "web_app_secure_storage_restore_key", "web_app_secure_storage_clear", "web_app_open_scan_qr_popup", "web_app_close_scan_qr_popup",
                                         "web_app_request_phone", "web_app_request_write_access", "web_app_data_send", "web_app_invoke_custom_method", "web_app_switch_inline_query", "web_app_open_tg_link",
                                         "web_app_device_storage_save_key", "web_app_device_storage_get_key", "web_app_device_storage_clear", "web_app_request_location", "web_app_read_text_from_clipboard",
                                         "web_app_request_file_download", "web_app_share_to_story", "web_app_set_emoji_status", "web_app_request_emoji_status_access", "web_app_send_prepared_message",
                                         "web_app_request_chat", "web_app_open_invoice", "share_score", "share_game"]

    /// What a page is told about everything this app does not do, so that it does not wait.
    static func refusal(_ event: String, _ data: [String: Any]) -> (event: String, data: [String: Any])? {
        let id = data["req_id"] as? String
        func with(_ name: String, _ more: [String: Any]) -> (String, [String: Any])? { id.map { (name, more.merging(["req_id": $0]) { $1 }) } }
        switch event {
        case "web_app_request_phone": return ("phone_requested", ["status": "cancelled"])
        case "web_app_request_write_access": return ("write_access_requested", ["status": "cancelled"])
        case "web_app_invoke_custom_method": return with("custom_method_invoked", ["error": "UNKNOWN_ERROR"])
        case "web_app_open_popup": return ("popup_closed", [:])
        case "web_app_read_text_from_clipboard": return with("clipboard_text_received", [:])
        case "web_app_request_location": return ("location_requested", ["available": false])
        case "web_app_check_location": return ("location_checked", ["available": false])
        case "web_app_open_invoice": return (data["slug"] as? String).map { ("invoice_closed", ["slug": $0, "status": "failed"]) }
        case "web_app_set_emoji_status": return ("emoji_status_failed", ["error": "UNSUPPORTED"])
        case "web_app_request_emoji_status_access": return ("emoji_status_access_requested", ["status": "cancelled"])
        case "web_app_request_file_download": return ("file_download_requested", ["status": "cancelled"])
        case "web_app_send_prepared_message": return ("prepared_message_failed", ["error": "UNSUPPORTED"])
        case "web_app_request_chat": return with("requested_chat_failed", [:])
        case "web_app_request_fullscreen": return ("fullscreen_failed", ["error": "UNSUPPORTED"])
        case "web_app_check_home_screen": return ("home_screen_checked", ["status": "unsupported"])
        case "web_app_add_to_home_screen": return ("home_screen_failed", ["error": "UNSUPPORTED"])
        case "web_app_biometry_get_info": return ("biometry_info_received", ["available": false])
        case "web_app_biometry_request_access": return ("biometry_info_received", ["available": false])
        case "web_app_biometry_request_auth": return ("biometry_auth_requested", ["status": "failed"])
        case "web_app_biometry_update_token": return ("biometry_token_updated", ["status": "failed"])
        case "web_app_start_accelerometer": return ("accelerometer_failed", ["error": "UNSUPPORTED"])
        case "web_app_start_gyroscope": return ("gyroscope_failed", ["error": "UNSUPPORTED"])
        case "web_app_start_device_orientation": return ("device_orientation_failed", ["error": "UNSUPPORTED"])
        case let name where name.hasPrefix("web_app_secure_storage_"): return with("secure_storage_failed", ["error": "UNSUPPORTED"])
        case "web_app_open_scan_qr_popup": return ("scan_qr_popup_closed", [:])
        case let name where name.hasPrefix("web_app_device_storage_"): return with("device_storage_failed", ["error": "UNSUPPORTED"])
        default: return nil
        }
    }

    /// "https://host[:port]" of an address; nil for anything but https.
    public static func origin(_ url: String) -> String? {
        guard let parts = URLComponents(string: url), parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        guard let port = parts.port, port != 443 else { return "https://" + host }
        return "https://\(host):\(port)"
    }

    /// The site, and the same one with or without "www.", where many send their visitors.
    static func isSame(_ launch: String, _ other: String) -> Bool {
        func bare(_ origin: String) -> String { origin.replacingOccurrences(of: "https://www.", with: "https://") }
        return bare(launch) == bare(other)
    }

    /// Whether an event counts. `sender` is where the page that sent it is, `current` where the window is now.
    static func accepts(_ event: String, sameOrigin: Bool, launch: String, sender: String, current: String?) -> Bool {
        guard sender == current else { return false }
        return !(sameOrigin || sensitive.contains(event)) || isSame(launch, sender)
    }

    static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]), let text = String(data: data, encoding: .utf8) else { return "null" }
        // U+2028 and U+2029 end a line in older JavaScript.
        return String(text.dropFirst().dropLast()).replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    /// Hands an answer to the page, only while it is still on the site that asked.
    static func script(_ event: String, _ data: [String: Any]?, origin: String) -> String {
        let call = "window.TelegramGameProxy.receiveEvent(\(json(event)), \(data.map(json) ?? "null"))"
        return "if (window.location.origin === \(json(origin)) && window.TelegramGameProxy && window.TelegramGameProxy.receiveEvent) { \(call) }"
    }

    /// "#rrggbb", or nothing: colours from a page go into the window's style sheet.
    static func color(_ value: Any?) -> String? {
        guard let text = value as? String, text.count == 7, text.first == "#", text.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return text.lowercased()
    }
}
