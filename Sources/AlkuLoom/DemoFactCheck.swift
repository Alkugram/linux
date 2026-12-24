import TDClient

extension DemoServer {
    public static func factCheck(_ chat: Int64, _ message: Int64, long: Bool) -> TDObject {
        let text = long ? "The figures in this message are from an earlier year. The statistics office published newer ones in March, and they show the opposite: see the full table on its site, with a note on how the numbers were counted."
            : "The photo was taken in 2014."
        let entities: [[String: Any]] = long ? [["@type": "textEntity", "offset": 142, "length": 10, "type": ["@type": "textEntityTypeTextUrl", "url": "https://loom.example.org/numbers"]]] : []
        return TDObject("updateMessageFactCheck", ["chat_id": chat, "message_id": message, "fact_check": [
            "@type": "factCheck", "country_code": "DE", "text": ["@type": "formattedText", "text": text, "entities": entities]]])
    }
}
