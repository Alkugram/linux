import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Checks of AlkuGram's features in demo mode:
///   --alku smartEditHistory=1,longTextMode=2   sets AlkuGram's settings (demo mode keeps them in its own file)
///   --alku-messages                            Marina's chat ends with edited, deleted and long messages and a bot's widget
///   --alku-premium                             the demo's own account has Premium
///   --alku-number 2001                         this person's phone number is a +888 one, bought on Fragment
///   --alku-unread 2003=12                      a chat's unread count (the badge on the sender's avatar in groups); 2003=12=<id>: read up to that message
///   --alku-passcode 1234                       sets the demo's passcode
///   --alku-lock 2003,folder:2                  locks chats and folders with it
///   --alku-rating 2001=12                      a level for a person's rating (points pending too), a photo of data center 4 and
///                                              the registration month of a stranger
enum AlkuGramDemo {
    static func set(_ list: String) {
        for item in list.split(separator: ",") {
            let parts = item.split(separator: "=").map(String.init)
            guard parts.count == 2 else { continue }
            let key = "alkugram." + parts[0]
            if AlkuGramSwitch(rawValue: parts[0]) != nil { LocalSettings.shared.set(key, parts[1] == "1") } else { LocalSettings.shared.set(key, Int(parts[1])) }
        }
    }

    static let edited: Int64 = 850_000 << 20, deleted: Int64 = 850_001 << 20

    static func install(_ app: AppContext) {
        guard let demo = app.demo else { return }
        locks(app)
        for item in (app.option("--alku-unread") ?? "").split(separator: ",") {
            let parts = item.split(separator: "=").compactMap { Int64($0) }
            if parts.count >= 2 { app.after(parts.count > 2 ? 0 : 1) { demo.server.push(TDObject("updateChatReadInbox", ["chat_id": parts[0], "last_read_inbox_message_id": parts.count > 2 ? parts[2] : 1, "unread_count": parts[1]])) } }
        }
        for item in (app.option("--alku-rating") ?? "").split(separator: ",") {
            let parts = item.split(separator: "=").compactMap { Int64($0) }
            if parts.count == 2 { app.after(0) { rating(app, demo.server, parts[0], level: Int(parts[1])) } }
        }
        // Once the demo has its people.
        func change(_ id: Int64, _ field: String, _ value: Any) {
            app.after(0) {
                guard var user = app.account.store.users[id]?.raw.fields else { return }
                user[field] = value
                demo.server.push(TDObject("updateUser", ["user": user]))
            }
        }
        if app.flag("--alku-premium") { change(1000, "is_premium", true) }
        if let id = app.option("--alku-number").flatMap({ Int64($0) }) { change(id, "phone_number", "88800001234") }
        if AlkuGramNumber.deleteUnreadAfter.value(in: .shared) > 0 {
            // Delete Unread waits for the connection, and counts from when the server has a message.
            app.after(0) {
                demo.server.push(TDObject("updateConnectionState", ["state": ["@type": "connectionStateReady"] as [String: Any]]))
                demo.server.push(TDObject("updateChatReadOutbox", ["chat_id": 2001, "last_read_outbox_message_id": 1])) // Marina has not read
            }
            let sent = demo.onSent
            demo.onSent = { message in
                sent?(message)
                app.after(0.3) { demo.server.push(TDObject("updateMessageSendSucceeded", ["message": message.fields, "old_message_id": message.int("id") ?? 0])) }
            }
        }
        if app.flag("--alku-messages") { app.after(0.8) { messages(demo.server) } }
    }

    private static func locks(_ app: AppContext) {
        if let passcode = app.option("--alku-passcode") {
            app.after(0.3) {
                windowLock?.store.set(passcode) { _ in
                    for item in (app.option("--alku-lock") ?? "").split(separator: ",") {
                        if item.hasPrefix("folder:"), let id = Int64(item.dropFirst(7)) {
                            LocalSettings.shared.set(ChatLocks.foldersKey, [id])
                        } else if let id = Int64(item) { ChatRules(.shared).toggle("rule.locked", id) }
                    }
                    print("alkugram: --alku-passcode: set")
                }
            }
        }
    }

    private static func rating(_ app: AppContext, _ server: FakeTDServer, _ user: Int64, level: Int) {
        func rating(_ level: Int, _ stars: Int64) -> [String: Any] {
            ["@type": "userRating", "level": level, "is_maximum_level_reached": false, "rating": stars, "current_level_rating": level * 9000, "next_level_rating": (level + 1) * 9000]
        }
        let before = server.answer("getUserFullInfo")
        server.on("getUserFullInfo", when: { $0.int("user_id") == user }) { request in
            var fields = before?(request).fields ?? ["@type": "userFullInfo"]
            fields["rating"] = rating(level, Int64(level) * 9000 + 5200)
            fields["pending_rating"] = rating(level + 1, Int64(level + 1) * 9000 + 700)
            fields["pending_rating_date"] = Int(Date().timeIntervalSince1970) + 5 * 86_400 + 7300
            return TDObject(fields)
        }
        guard var raw = app.account.store.users[user]?.raw.fields else { return }
        raw["profile_photo"] = ["@type": "profilePhoto", "id": "1", "small": ["@type": "file", "id": 0, "remote": ["@type": "remoteFile", "id": "AgADBAADqqqq"] as [String: Any]] as [String: Any]] as [String: Any]
        server.push(TDObject("updateUser", ["user": raw]))
        server.push(TDObject("updateChatActionBar", ["chat_id": user, "action_bar": ["@type": "chatActionBarReportAddBlock", "can_unarchive": false,
            "account_info": ["@type": "accountInfo", "registration_month": 3, "registration_year": 2021] as [String: Any]] as [String: Any]]))
    }

    static func message(_ id: Int64, _ text: String, chat: Int64 = 2001, from sender: Int64 = 2001, ago: Int = 60) -> [String: Any] {
        ["@type": "message", "id": id, "chat_id": chat, "date": Int(Date().timeIntervalSince1970) - ago, "is_outgoing": sender == 1000,
         "sender_id": ["@type": "messageSenderUser", "user_id": sender] as [String: Any],
         "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": []] as [String: Any]] as [String: Any]]
    }

    /// A widget with everything one may do: its data, its storage, a question to the bot, links; and what none can.
    static let widget = """
    <style>body{font:14px system-ui;padding:12px;color:var(--tg-theme-text-color)} .r{display:flex;gap:8px;margin-top:10px} button{flex:1;padding:8px;border:0;border-radius:10px;background:var(--tg-theme-button-color);color:var(--tg-theme-button-text-color);font:500 13px system-ui} button:hover{opacity:.8} #dot{width:10px;height:10px;border-radius:5px;background:#e33;animation:p 1s infinite alternate} @keyframes p{to{opacity:.2}}</style>
    <div style="display:flex;align-items:center;gap:8px"><div id="dot"></div><b id="where">…</b></div>
    <div id="say">Not asked yet</div>
    <div class="r"><button id="ask">Is it late?</button><button id="more">More</button><button id="map">Map</button></div>
    <script>
    var w = window.TelegramWidget, n = Number(localStorage.getItem('n') || 0);
    var say = document.getElementById('say');
    document.getElementById('where').textContent = (w.chatData || '?') + ', opened ' + (n + 1) + ' times';
    localStorage.setItem('n', String(n + 1));
    document.getElementById('ask').onclick = function () { say.textContent = 'Asking…'; w.request('late').then(function (a) { say.textContent = a.result; }, function (e) { say.textContent = 'Failed: ' + (e && e.message || e); }); };
    document.getElementById('more').onclick = function () { var p = document.createElement('p'); p.textContent = 'One more line'; document.body.appendChild(p); };
    document.getElementById('map').onclick = function () { w.openLink('https://example.com/map'); };
    </script>
    """

    private static func messages(_ server: FakeTDServer) {
        server.on("getWidgetQueryAnswer") { TDObject("widgetQueryAnswer", ["data": $0.object("query_type")?.bool("with_wallet") == false ? "Four minutes late" : ""]) }
        func send(_ id: Int64, _ text: String, ago: Int) { server.push(TDObject("updateNewMessage", ["message": message(id, text, ago: ago)])) }
        send(edited, "The train leaves at six, platform two", ago: 300)
        for text in ["The train leaves at half past six, platform two", "The train leaves at seven, platform four"] {
            server.push(TDObject("updateMessageContent", ["chat_id": 2001, "message_id": edited, "new_content": message(edited, text)["content"]!]))
        }
        server.push(TDObject("updateMessageEdited", ["chat_id": 2001, "message_id": edited, "edit_date": Int(Date().timeIntervalSince1970) - 100]))
        send(deleted, "Forget what I said about the platform, I will write when I know more.", ago: 90)
        server.push(TDObject("updateDeleteMessages", ["chat_id": 2001, "message_ids": [deleted], "is_permanent": true, "from_cache": false]))
        send(deleted + (1 << 20), "It is platform four after all.", ago: 60)
        var bubble = message(deleted + (2 << 20), "", ago: 50)
        bubble["content"] = ["@type": "messageWidget", "width": 0, "height": 0, "html": widget, "chat_data": "Platform 4", "public_data": "", "widget_id": 0, "can_send_queries": true, "caption": ["@type": "formattedText", "text": "Departures today", "entities": []] as [String: Any]] as [String: Any]
        server.push(TDObject("updateNewMessage", ["message": bubble]))
    }
}
