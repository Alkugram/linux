import AlkuCore
import Foundation
import TDClient

/// Proves to AlkuGram's servers whose account this is, as iOS and the Mac do (`AlkuGramHidden.signedInitData`): Telegram signs
/// the data it gives to a mini app of @AlkuHelperbot, and the server checks that signature. The mini app itself is never
/// loaded and the bot gets no message. The signed data holds the account's id, name, username and language.
@MainActor final class AlkuGramProof {
    static let bot = AlkuGramCloud.demoBot.name, botId = AlkuGramCloud.demoBot.id

    private let account: Account, service: AlkuGramService
    init(_ account: Account, _ service: AlkuGramService) { self.account = account; self.service = service }

    /// Fresh signed data (the servers take it for some minutes only); nil when Telegram gave none, or nothing may be sent anyway.
    func initData() async -> String? {
        guard service.isOpen, let me = account.store.myId,
              let chat = try? await account.client.request(TDObject("searchPublicChat", ["username": Self.bot])), let chatId = chat.int("id"),
              chat.object("type")?.type == "chatTypePrivate", chat.object("type")?.int("user_id") == Self.botId else { return nil }
        let parameters: [String: Any] = ["@type": "webAppOpenParameters", "application_name": "tdesktop", "mode": ["@type": "webAppOpenModeCompact"]]
        guard let info = try? await account.client.request(TDObject("openWebApp", ["chat_id": chatId, "bot_user_id": Self.botId, "url": service.base + "/keys/auth", "parameters": parameters])) else { return nil }
        // TDLib keeps the mini app alive until it is told that it was closed.
        if let launch = info.int("launch_id"), launch != 0 { account.client.send(TDObject("closeWebApp", ["web_app_launch_id": launch])) }
        guard account.store.myId == me, let url = info.object("url")?.string("url") ?? info.string("url") else { return nil }
        return Self.initData(in: url)
    }

    /// `tgWebAppData` of the address' fragment.
    static func initData(in url: String) -> String? {
        guard let fragment = URLComponents(string: url)?.percentEncodedFragment, let parts = URLComponents(string: "?" + fragment)?.queryItems,
              let data = parts.first(where: { $0.name == "tgWebAppData" })?.value, !data.isEmpty else { return nil }
        return data
    }
}

extension AlkuGramCloud {
    /// For the demo's stand-ins: the bot that Telegram is asked about, and the registry's hash of an invented person.
    public nonisolated static var demoBot: (name: String, id: Int64) { ("AlkuHelperbot", 8_923_785_049) }
    public nonisolated static func demoHash(_ id: Int64) -> String { AlkuGramPresence.hash(of: id) ?? "" }
    /// An invented person's key, and a message sealed for a published one.
    public nonisolated static func demoKey(_ id: Int64) -> String { AlkuGramHiddenCrypto.publicKey(of: Data(AlkuGramHiddenCrypto.sha256(Data("demo \(id)".utf8))))?.base64EncodedString() ?? "" }
    public nonisolated static func demoHidden(_ text: String, cover: String, for key: String) -> String? {
        Data(base64Encoded: key).flatMap { AlkuGramHiddenCrypto.seal(text, for: [$0]) }.map { cover + HiddenCarrier.invisible($0) }
    }
}
