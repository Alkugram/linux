import AlkuCore
import Foundation
import TDClient

/// Demo mode's answers for what the composer asks while the user types: hashtags, inline bots, stickers for an emoji.
public enum DemoComposer {
    public static func install(_ demo: DemoServer, account: Account) {
        let server = demo.server
        server.on("searchHashtags") { request in
            let prefix = (request.string("prefix") ?? "").lowercased()
            return TDObject("hashtags", ["hashtags": ["linux", "loom", "release", "ночь"].filter { $0.hasPrefix(prefix) }])
        }
        server.on("getRecentInlineBots") { _ in TDObject("users", ["total_count": 1, "user_ids": [2004]]) }
        server.on("getStickers") { [weak server] request in
            server?.answer(TDObject("searchStickers", ["sticker_type": request.object("sticker_type")?.fields ?? [:], "emojis": request.string("query") ?? "", "query": "",
                                                       "input_language_codes": [Any](), "offset": 0, "limit": 100])) ?? TDObject("stickers", ["stickers": [Any]()])
        }
    }
}
