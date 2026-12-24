import AlkuCore
import Foundation
import TDClient

extension DemoBusiness {
    static let sampleLinks: [[String: Any]] = [
        link("https://t.me/m/AbCdEf12345", "Hello! I'd like to know the price of a repair.", "Website", 128, bold: 28..<33),
        link("https://t.me/m/GhIjKl67890", "", "", 0),
    ]

    private static func link(_ url: String, _ text: String, _ title: String, _ clicks: Int, bold: Range<Int>? = nil) -> [String: Any] {
        let entities: [[String: Any]] = bold.map { [["@type": "textEntity", "offset": $0.lowerBound, "length": $0.count, "type": ["@type": "textEntityTypeBold"]]] } ?? []
        return ["@type": "businessChatLink", "link": url, "title": title, "view_count": clicks, "text": ["@type": "formattedText", "text": text, "entities": entities] as [String: Any]]
    }

    func installLinks() {
        server.on("getBusinessChatLinks") { [weak self] _ in TDObject("businessChatLinks", ["links": self?.links ?? []]) }
        server.on("createBusinessChatLink") { [weak self] request in
            guard let self else { return TDObject("ok") }
            guard self.links.count < 5 else { return TDObject("error", ["code": 400, "message": "CHATLINKS_TOO_MUCH"]) }
            var made = Self.link("https://t.me/m/New\(self.demo.newId())", "", request.object("link_info")?.string("title") ?? "", 0)
            made["text"] = request.object("link_info")?.object("text")?.fields
            self.links.append(made)
            return TDObject(made)
        }
        server.on("editBusinessChatLink") { [weak self] request in
            guard let self, let index = self.links.firstIndex(where: { $0["link"] as? String == request.string("link") }), let info = request.object("link_info") else {
                return TDObject("error", ["code": 400, "message": "CHATLINK_SLUG_EXPIRED"])
            }
            self.links[index]["text"] = info.object("text")?.fields
            self.links[index]["title"] = info.string("title") ?? ""
            return TDObject(self.links[index])
        }
        server.on("deleteBusinessChatLink") { [weak self] request in self?.links.removeAll { $0["link"] as? String == request.string("link") }; return TDObject("ok") }
    }
}
