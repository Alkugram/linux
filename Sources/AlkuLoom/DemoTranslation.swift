import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    /// Demo mode's translator: it knows the demo chats' own lines, and marks anything else with the language's code.
    public func installTranslation() {
        server.on("translateMessageText") { [weak self] request in
            let message = self?.attached?.history.messages(request.int("chat_id") ?? 0).first { $0.id == request.int("message_id") }
            guard let text = message?.formattedText else { return TDObject("error", ["code": 400, "message": "MSG_ID_INVALID"]) }
            let source = text.string("text") ?? "", to = request.string("to_language_code") ?? ""
            return TDObject("formattedText", ["text": to == "ru" ? Self.russian[source] ?? "[ru] " + source : "[\(to)] " + source, "entities": [[String: Any]]()])
        }
        server.on("toggleChatIsTranslatable") { [weak self] request in
            self?.server.push(TDObject("updateChatIsTranslatable", ["chat_id": request.int("chat_id") ?? 0, "is_translatable": request.bool("is_translatable")]))
            return TDObject("ok")
        }
    }

    static let russian: [String: String] = [
        "Hi! Did you try the Linux build?": "Привет! Ты пробовал сборку для Linux?",
        "Yes, the chat list draws from the Mac documents now. Same rows, same icons, same palette.": "Да, список чатов теперь рисуется по документам с Mac. Те же строки, те же значки, та же палитра.",
        "Nice 👍": "Отлично 👍",
        "Sunset from the office window": "Закат из окна офиса",
        "What about the history?": "А что с историей?",
        "Looks right to me": "По-моему, всё верно",
        "Sure, let's meet at seven near the station 🙂": "Конечно, встретимся в семь у станции 🙂",
        "Morning! TDLib builds in the container now": "Доброе утро! TDLib теперь собирается в контейнере",
        "Took 20 minutes with three jobs": "Заняло 20 минут в три потока",
        "Great. Does the window open under Xvfb?": "Отлично. А окно открывается под Xvfb?",
        "GTK4 window works, menus are next": "Окно на GTK4 работает, дальше меню",
        "See you": "До встречи",
    ]
}
