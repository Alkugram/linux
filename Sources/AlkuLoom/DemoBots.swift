import AlkuCore
import Foundation
import TDClient

/// Demo mode's bot: the Weather Bot (2004) with a button of every kind under its messages, and TDLib's answers to them.
public enum DemoBots {
    public static let bot: Int64 = 2004
    public static let buttonsMessage: Int64 = 800_001

    static func button(_ text: String, _ type: String, _ fields: [String: Any] = [:], style: String = "Default") -> [String: Any] {
        ["@type": "inlineKeyboardButton", "text": text, "style": ["@type": "buttonStyle" + style], "type": TDObject("inlineKeyboardButtonType" + type, fields).fields]
    }

    public static var rows: [[[String: Any]]] {
        let chosen: [String: Any] = ["@type": "targetChatChosen", "types": ["@type": "targetChatTypes", "allow_user_chats": true, "allow_bot_chats": false, "allow_group_chats": true, "allow_channel_chats": false]]
        return [
            [button("Toast", "Callback", ["data": data("toast")]), button("Alert", "Callback", ["data": data("alert")]), button("Address", "Callback", ["data": data("url")])],
            [button("Website", "Url", ["url": "https://weather.example.org/today"]), button("Channel", "Url", ["url": "https://t.me/alkugram"])],
            [button("Log in", "LoginUrl", ["url": "https://weather.example.org/login", "id": 7, "forward_text": ""])],
            [button("Search here", "SwitchInline", ["query": "Moscow", "target_chat": ["@type": "targetChatCurrent"]]), button("Share the forecast", "SwitchInline", ["query": "Moscow", "target_chat": chosen])],
            [button("Copy the coordinates", "CopyText", ["text": "55.7558, 37.6173"]), button("Author", "User", ["user_id": 2001])],
            [button("Yes", "Callback", ["data": data("toast")], style: "Success"), button("No", "Callback", ["data": data("none")], style: "Danger"), button("Maybe later, when the weather is better", "Callback", ["data": data("slow")], style: "Primary")],
            [button("Pay 100 ₽", "Buy"), button("Open the map", "WebApp", ["url": "https://weather.example.org/app"])],
        ]
    }

    /// TDLib's `bytes` are Base64 in JSON.
    static func data(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    public static func message(_ id: Int64, _ text: String, markup: [String: Any]? = nil, ago: Int = 60, outgoing: Bool = false) -> TDObject {
        var fields: [String: Any] = [
            "@type": "message", "id": id, "chat_id": bot, "date": Int(Date().timeIntervalSince1970) - ago, "is_outgoing": outgoing,
            "sender_id": ["@type": "messageSenderUser", "user_id": outgoing ? 1000 : bot] as [String: Any],
            "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": []] as [String: Any]] as [String: Any],
        ]
        if let markup { fields["reply_markup"] = markup }
        return TDObject(fields)
    }

    /// The bot's user and its messages, over Demo's own.
    public static func fill(_ account: Account) {
        account.store.apply(TDObject("updateUser", ["user": [
            "@type": "user", "id": bot, "first_name": "Weather Bot", "last_name": "", "usernames": ["@type": "usernames", "active_usernames": ["weatherbot"], "editable_username": "weatherbot"] as [String: Any],
            "type": ["@type": "userTypeBot", "is_inline": true, "inline_query_placeholder": "City", "can_be_edited": false, "has_main_web_app": true] as [String: Any],
            "status": ["@type": "userStatusEmpty"],
        ] as [String: Any]]))
        // The user's own number, so that sharing it can be tried.
        if let me = account.store.myId, var user = account.store.users[me]?.raw, (user.string("phone_number") ?? "").isEmpty {
            user.fields["phone_number"] = "99966" + "10000"
            account.store.apply(TDObject("updateUser", ["user": user.fields]))
        }
        account.history.insert([message(buttonsMessage, "Tomorrow: +3°, light snow", markup: ["@type": "replyMarkupInlineKeyboard", "rows": rows])])
    }

    public static let description = "This bot knows the weather in any city.\n\nSend it a city's name, or type @weatherbot in any chat."
    /// The title of a mini app for the menu button, in place of the commands.
    nonisolated(unsafe) public static var menuApp: String?
    /// The bot has a widget in place of its profile (`--bot-widget`).
    nonisolated(unsafe) public static var showsWidget = false
    static var profileWidget: [String: Any] {
        let html = """
        <style>body{margin:0;font:14px system-ui;color:#fff;background:linear-gradient(#3f8ae0,#1b3f73)} .top{padding:calc(var(--tg-content-safe-area-inset-top, 64px) + 24px) 20px 16px;text-align:center} .t{font-size:52px;font-weight:300} .d{display:flex;justify-content:space-between;padding:14px 20px;border-top:1px solid #ffffff33} button{margin-top:14px;padding:10px 18px;border:0;border-radius:12px;background:#ffffff33;color:#fff;font:500 14px system-ui}</style>
        <div class="top"><div id="city">Moscow</div><div class="t">+3°</div><div id="say">Light snow</div><button id="more">Refresh</button></div>
        <div id="days"></div>
        <script>
        var days = document.getElementById('days');
        for (var i = 1; i <= 14; i++) { var d = document.createElement('div'); d.className = 'd'; var a = document.createElement('span'), b = document.createElement('b'); a.textContent = 'Day ' + i; b.textContent = '+' + (i * 7 % 9) + '°'; d.appendChild(a); d.appendChild(b); days.appendChild(d); }
        document.getElementById('more').onclick = function () { window.TelegramWidget.request('refresh').then(function (a) { document.getElementById('say').textContent = a.result; }); };
        </script>
        """
        return ["@type": "botProfileWidget", "html": html, "chat_data": "", "public_data": "", "can_send_queries": true, "can_send_background_queries": false]
    }
    static var commands: [[String: Any]] {
        [("today", "The weather today"), ("tomorrow", "The weather tomorrow"), ("week", "Seven days ahead"), ("city", "Choose another city"), ("settings", "Units and notifications"), ("help", "How to use the bot")]
            .map { ["@type": "botCommand", "command": $0.0, "description": $0.1] }
    }

    /// The demo's mini app: a page from memory that uses the bridge directly.
    public static let page = """
    <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width"><style>
    body { font: 15px sans-serif; margin: 20px; } button { display: block; width: 100%; margin: 8px 0; padding: 10px; font: inherit; } pre { white-space: pre-wrap; font-size: 12px; }
    </style></head><body><h2>Forecast</h2><p>Tomorrow: +3°, light snow</p>
    <button onclick="post('web_app_request_phone', {})">Phone</button>
    <button onclick="post('web_app_open_link', {url: 'https://example.org/map'})">Link</button>
    <button onclick="post('web_app_open_popup', {title: 'Units', message: 'Choose the units', buttons: [{id: 'c', type: 'default', text: 'Celsius'}, {id: 'f', type: 'default', text: 'Fahrenheit'}]})">Popup</button>
    <button id="pay" onclick="post('web_app_open_invoice', {slug: 'workshop'})">Pay</button>
    <pre id="log"></pre><script>
    function log(text) { document.getElementById('log').textContent += text + '\\n'; }
    function post(event, data) { TelegramWebviewProxy.postEvent(event, JSON.stringify(data)); }
    window.TelegramGameProxy = { receiveEvent: function (event, data) {
        log(event + ' ' + JSON.stringify(data).slice(0, 90));
        if (event === 'theme_changed') { document.body.style.background = data.theme_params.bg_color; document.body.style.color = data.theme_params.text_color; }
        if (event === 'main_button_pressed') post('web_app_request_phone', {});
    } };
    post('web_app_ready', {}); post('web_app_request_theme', {});
    post('web_app_setup_main_button', {is_visible: true, is_active: true, text: 'Send the forecast', color: '#2481cc', text_color: '#ffffff'});
    </script></body></html>
    """

    /// Nobody has written to the bot; Start is answered.
    public static func empty(_ account: Account) {
        account.history.forget(bot, account.history.messages(bot).map(\.id))
        account.store.apply(TDObject("updateChatLastMessage", ["chat_id": bot, "positions": [Any]()]))
    }

    // MARK: The keyboard

    static func key(_ text: String, _ type: String = "Text", _ fields: [String: Any] = [:], style: String = "Default") -> [String: Any] {
        ["@type": "keyboardButton", "text": text, "style": ["@type": "buttonStyle" + style], "type": TDObject("keyboardButtonType" + type, fields).fields]
    }

    public static let keyboardMessage: Int64 = 800_002

    /// A key of every kind.
    public static var keys: [[[String: Any]]] {
        [
            [key("Today"), key("Tomorrow", style: "Primary")],
            [key("Share my phone", "RequestPhoneNumber"), key("Send my location", "RequestLocation")],
            [key("Make a poll", "RequestPoll", ["force_regular": false, "force_quiz": false])],
            [key("Choose people", "RequestUsers", ["id": 11, "restrict_user_is_bot": true, "user_is_bot": false, "restrict_user_is_premium": false, "user_is_premium": false, "max_quantity": 3, "request_name": true, "request_username": true, "request_photo": false]),
             key("Choose a group", "RequestChat", ["id": 12, "chat_is_channel": false, "restrict_chat_is_forum": false, "chat_is_forum": false, "restrict_chat_has_username": false, "chat_has_username": false, "chat_is_created": false, "bot_is_member": true, "request_title": true, "request_username": true, "request_photo": false])],
            [key("Open the map", "WebApp", ["url": "https://weather.example.org/app"])],
            [key("Help"), key("Make a bot", "RequestManagedBot", ["id": 13, "suggested_name": "Rain Alerts", "suggested_username": "rain_alerts"])],
        ]
    }

    /// `updateChatReplyMarkup` with a keyboard (nil takes it away).
    public static func keyboard(_ rows: [[[String: Any]]]?, id: Int64 = keyboardMessage, oneTime: Bool = false, persistent: Bool = false, placeholder: String = "", force: Bool = false) -> TDObject {
        var shown: Any = NSNull()
        if let rows {
            let markup: [String: Any] = force ? ["@type": "replyMarkupForceReply", "is_personal": false, "input_field_placeholder": placeholder]
                : ["@type": "replyMarkupShowKeyboard", "rows": rows, "is_persistent": persistent, "resize_keyboard": true, "one_time": oneTime, "is_personal": false, "input_field_placeholder": placeholder]
            shown = message(id, "What would you like to know?", markup: markup, ago: 30).fields
        }
        return TDObject("updateChatReplyMarkup", ["chat_id": bot, "reply_markup_message": shown])
    }

    /// TDLib's answers.
    public static func install(_ demo: DemoServer, account: Account) {
        let server = demo.server
        server.on("getCallbackQueryAnswer") { request in
            let encoded = request.object("payload")?.string("data") ?? ""
            let data = Data(base64Encoded: encoded).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            func answer(_ text: String, alert: Bool = false, url: String = "") -> TDObject { TDObject("callbackQueryAnswer", ["text": text, "show_alert": alert, "url": url]) }
            switch data {
            case "toast": return answer("Snow after noon")
            case "alert": return answer("Strong wind tonight. Take care outside.", alert: true)
            case "url": return answer("", url: "https://weather.example.org/map")
            case "slow": return TDObject("error", ["code": 502, "message": "BOT_RESPONSE_TIMEOUT"])
            default: return answer("")
            }
        }
        server.on("getLoginUrlInfo") { _ in
            TDObject("loginUrlInfoRequestConfirmation", ["url": "https://weather.example.org/login", "domain": "weather.example.org", "bot_user_id": bot, "request_write_access": true])
        }
        server.on("getUserFullInfo", when: { $0.int("user_id") == bot }) { _ in
            var info: [String: Any] = ["@type": "botInfo", "short_description": "Weather for any city", "description": description, "commands": commands]
            if let menuApp { info["menu_button"] = ["@type": "botMenuButton", "text": menuApp, "url": "https://weather.example.org/app"] }
            if showsWidget { info["profile_widget"] = profileWidget }
            return TDObject("userFullInfo", ["bot_info": info])
        }
        let site: [String: Any] = ["@type": "webAppUrl", "url": "https://weather.example.org/app#tgWebAppVersion=9.0", "require_same_origin": false]
        server.on("openWebApp") { _ in TDObject("webAppInfo", ["launch_id": "42", "url": site]) }
        server.on("getMainWebApp") { _ in TDObject("mainWebApp", ["url": site, "mode": ["@type": "webAppOpenModeCompact"]]) }
        for type in ["getWebAppUrl", "getWebAppLinkUrl", "getGuardBotWebAppUrl"] { server.on(type, TDObject(site)) }
        server.on("getBotProfileWidgetQueryAnswer", TDObject("widgetQueryAnswer", ["data": "Snow after noon"]))
        server.on("canBotSendMessages", TDObject("error", ["code": 404, "message": "Not Found"]))
        server.on("sendWebAppCustomRequest", TDObject("customRequestResult", ["result": "{\"units\":\"c\"}"]))
        server.on("sendBotStartMessage") { [weak demo] request in
            let chat = request.int("chat_id") ?? 0
            let sent = demo?.sent(request, TDObject("inputMessageText", ["text": ["@type": "formattedText", "text": "/start", "entities": [Any]()] as [String: Any]]))
            if chat == bot { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { server.push(TDObject("updateNewMessage", ["message": message(1 << 45, "Hello! Which city?", ago: 0).fields])) } }
            return sent ?? TDObject("ok")
        }
        server.on("createPrivateChat", when: { $0.int("user_id") == bot }) { [weak account] request in
            request.int("user_id").flatMap { account?.store.chats[$0]?.raw } ?? TDObject("error", ["code": 400, "message": "USER_ID_INVALID"])
        }
        server.on("downloadFile", when: { (990_000...990_002).contains($0.int("file_id") ?? 0) }) { request in
            let id = request.int("file_id") ?? 0
            return DemoServer.mapFile(latitude: 55.75 + Double(id - 990_000) * 0.01, longitude: 37.61, zoom: 15, scale: 1, width: 320, height: 200)
        }
        server.on("getInlineQueryResults", when: { $0.int("bot_user_id") == bot }) { request in
            let query = request.string("query") ?? "", page = Int(request.string("offset") ?? "") ?? 0
            var answer: [String: Any] = ["inline_query_id": "77\(page)", "next_offset": page < 2 ? String(page + 1) : ""]
            if query == "map" {
                // Pictures: the grid.
                answer["results"] = (0..<12).map { index -> [String: Any] in
                    ["@type": "inlineQueryResultPhoto", "id": "p\(page)-\(index)", "title": "Map \(index)", "description": "",
                     "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "type": "m", "width": [320, 200, 240][index % 3], "height": 200, "photo": ["@type": "file", "id": 990_000 + index % 3]] as [String: Any]]] as [String: Any]]
                }
            } else {
                answer["button"] = ["@type": "inlineQueryResultsButton", "text": "Choose a city", "type": ["@type": "inlineQueryResultsButtonTypeStartBot", "parameter": "city"]] as [String: Any]
                answer["results"] = (0..<10).map { index -> [String: Any] in
                    ["@type": "inlineQueryResultArticle", "id": "a\(page)-\(index)", "url": "", "title": "\(query.isEmpty ? "City" : query.capitalized) \(page * 10 + index + 1)", "description": "+\(index)°, light snow"]
                }
            }
            return TDObject("inlineQueryResults", answer)
        }
        server.on("sendInlineQueryResultMessage") { [weak demo] request in
            demo?.sent(request, TDObject("inputMessageText", ["text": ["@type": "formattedText", "text": "Result \(request.string("result_id") ?? "")", "entities": [Any]()] as [String: Any]])) ?? TDObject("ok")
        }
        server.on("getTextEntities") { request in
            let text = request.string("text") ?? ""
            guard let range = text.range(of: "@weatherbot") else { return TDObject("textEntities", ["entities": [Any]()]) }
            return TDObject("textEntities", ["entities": [["@type": "textEntity", "offset": text[..<range.lowerBound].utf16.count, "length": 11, "type": ["@type": "textEntityTypeMention"]] as [String: Any]]])
        }
        server.on("checkBotUsername") { request in TDObject(request.string("username") == "weatherbot" ? "checkChatUsernameResultUsernameOccupied" : "checkChatUsernameResultOk") }
        server.on("createBot") { [weak server] request in
            let user = TDObject("user", ["id": 2090, "first_name": request.string("name") ?? "", "last_name": "", "usernames": ["@type": "usernames", "active_usernames": [request.string("username") ?? ""], "editable_username": ""] as [String: Any],
                                         "status": ["@type": "userStatusEmpty"], "type": ["@type": "userTypeBot"]])
            server?.push(TDObject("updateUser", ["user": user.fields]))
            return user
        }
        server.on("createPrivateChat", when: { $0.int("user_id") == 2090 }) { _ in
            let chat = TDObject("chat", ["id": 2090, "title": "Rain Alerts", "type": ["@type": "chatTypePrivate", "user_id": 2090]])
            account.store.apply(TDObject("updateNewChat", ["chat": chat.fields]))
            return chat
        }
        for type in ["shareUsersWithBot", "shareChatWithBot"] { server.on(type) { _ in TDObject("ok", [:]) } }
        server.on("deleteChatReplyMarkup") { [weak server] request in
            if request.int("chat_id") == bot { server?.push(keyboard(nil)) }
            return TDObject("ok", [:])
        }
        server.on("getLoginUrl") { _ in TDObject("httpUrl", ["url": "https://weather.example.org/login?hash=demo"]) }
    }
}
