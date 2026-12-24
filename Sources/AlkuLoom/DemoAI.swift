import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    static let aiStyles: [[String: Any]] = [("formal", "Formal", "👔"), ("short", "Short", "✂️"), ("savage", "Savage", "🔥"), ("biblical", "Biblical", "📜")].enumerated().map { index, style in
        ["@type": "textCompositionStyle", "name": style.0, "custom_emoji_id": "0", "title": style.1, "is_custom": false, "is_creator": false, "install_count": 0, "prompt": "", "creator_user_id": 0]
    } + [["@type": "textCompositionStyle", "name": "pirate", "custom_emoji_id": "0", "title": "Pirate", "is_custom": true, "is_creator": true, "install_count": 3, "prompt": "Write like a pirate.", "creator_user_id": 2001]]

    /// Demo mode's AI: it marks the text with what was asked, so that a shot shows it. `limited`: the third request and those
    /// after it meet the daily limit.
    public func installAI(limited: Bool) {
        var styles = Self.aiStyles, asked = 0
        func push() { server.push(TDObject("updateTextCompositionStyles", ["styles": styles])) }
        func answer(_ body: () -> TDObject) -> TDObject {
            asked += 1
            return limited && asked > 2 ? TDObject("error", ["code": 400, "message": "AICOMPOSE_FLOOD_PREMIUM"]) : body()
        }
        server.on("composeTextWithAi") { request in
            answer {
                let text = request.object("text")?.string("text") ?? "", to = request.string("translate_to_language_code") ?? "", style = request.string("style_name") ?? ""
                let marks = [to, style].filter { !$0.isEmpty }.joined(separator: ", ")
                return TDObject("formattedText", ["text": (marks.isEmpty ? "" : "[\(marks)] ") + text + (request.bool("add_emojis") ? " ✨🚀" : ""), "entities": [[String: Any]]()])
            }
        }
        server.on("fixTextWithAi") { request in
            answer {
                let text = (request.object("text")?.string("text") ?? "").replacingOccurrences(of: "teh", with: "the").replacingOccurrences(of: " i ", with: " I ")
                let fixed: [String: Any] = ["@type": "formattedText", "text": text, "entities": [[String: Any]]()]
                return TDObject("fixedText", ["text": fixed, "diff_text": ["@type": "diffText", "text": text, "entities": [[String: Any]]()] as [String: Any]])
            }
        }
        func save(_ request: TDObject, _ name: String) -> TDObject {
            let style: [String: Any] = ["@type": "textCompositionStyle", "name": name, "custom_emoji_id": request.string("custom_emoji_id") ?? "0", "title": request.string("title") ?? "", "is_custom": true,
                                        "is_creator": true, "install_count": 0, "prompt": request.string("prompt") ?? "", "creator_user_id": request.bool("show_creator") ? 1 : 0]
            if let index = styles.firstIndex(where: { $0["name"] as? String == name }) { styles[index] = style } else { styles.append(style) }
            push()
            return TDObject("textCompositionStyle", style)
        }
        server.on("createTextCompositionStyle") { save($0, "made\(styles.count)") }
        server.on("editTextCompositionStyle") { save($0, $0.string("name") ?? "") }
        for type in ["deleteTextCompositionStyle", "removeTextCompositionStyle"] {
            server.on(type) { request in
                styles.removeAll { $0["name"] as? String == request.string("name") }
                push()
                return TDObject("ok")
            }
        }
        push()
    }
}
