@testable import AlkuGramBase
import XCTest

final class AlkuGramWalletTests: XCTestCase {
    /// Real mainnet bodies, the test vectors of the `ton` crate: 2 500 000 USDT to 0:7a92…580f, an NFT to 0:7105…9510.
    private let jettonBody = "b5ee9c720101020100650001b40f8a7ea55ecf57d735066d2460246139ca800800f52547902494daa24c332ecb41067ee9b6bae7b244a68ce0c5007ddc22f4b01f001f5d9cc275e5514e8386836ef59caa82e043c006d404f512ab7ee893e38f5f8d8847868c0101000be8e8e46c0020"
    private let nftBody = "b5ee9c7201010101006f0000d95fcc3d140000000000000000800e20aaf07ad251d1800fe45e3af334769b7b2069d3ab2ea6c9ee0f73dfd072a21000a1b4b24b6a66313f3e0b49d095f3e8f4294af504b3a0f7b99290129f3aaafcc47312d0040544f4e506c616e65747320676966742077697468206c6f76658"
    private let unknownBody = "b5ee9c72010101010006000008deadbeef"
    private let jettonOwner = "0:7a92a3c8124a6d5126199765a0833f74db5d73d92253467062803eee117a580f"
    private let nftOwner = "0:71055783d6928e8c007f22f1d799a3b4dbd9034e9d5975364f707b9efe839510"

    override func tearDown() { AlkuGramWeb.close() }

    private func raw(_ byte: String) -> String { "0:" + String(repeating: byte, count: 32) }
    private func friendly(_ byte: String) -> String { AlkuGramTonAddress.friendly(raw: raw(byte))! }
    private func json(_ text: String) throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) }

    func testAddresses() {
        let bounceable = "EQCxE6mUtQJKFnGfaROTKOt1lZbDiiX1kCixRv7Nw2Id_sDs", usdt = "0:b113a994b5024a16719f69139328eb759596c38a25f59028b146fecdc3621dfe"
        XCTAssertEqual(AlkuGramTonAddress.raw(bounceable), usdt)
        XCTAssertEqual(AlkuGramTonAddress.raw(usdt.uppercased()), usdt)
        XCTAssertTrue(AlkuGramTonAddress.isSame(AlkuGramTonAddress.friendly(raw: usdt)!, bounceable))
        XCTAssertTrue(AlkuGramTonAddress.friendly(raw: usdt)!.hasPrefix("UQ"))
        XCTAssertNil(AlkuGramTonAddress.raw(bounceable.replacingOccurrences(of: "xE6", with: "xE7")), "the checksum is checked")
        XCTAssertNil(AlkuGramTonAddress.raw("0:12"))
    }

    func testRequestListsEveryAsset() {
        let messages: [AlkuGramTransferAssets.Message] = [
            .init(destination: friendly("11"), body: Data(AlkuGramTonAddress.bytes(hex: jettonBody)!).base64EncodedString(), hasStateInit: false),
            .init(destination: friendly("22"), body: nftBodyData, hasStateInit: false),
            .init(destination: friendly("33"), body: nil, hasStateInit: false),
            .init(destination: friendly("44"), body: unknownBody, hasStateInit: true),
        ]
        let assets = AlkuGramTransferAssets.list(messages, actions: [], wallet: nil)
        XCTAssertEqual(assets, [
            .init(kind: .jetton, amount: "2500000000000", address: friendly("11"), recipient: AlkuGramTonAddress.friendly(raw: jettonOwner)),
            .init(kind: .nft, address: friendly("22"), recipient: AlkuGramTonAddress.friendly(raw: nftOwner)),
            .init(kind: .call, address: friendly("44"), opcode: 0xdeadbeef),
            .init(kind: .deploy, address: friendly("44")),
        ])
        XCTAssertEqual(assets.map(\.movesValue), [true, true, false, false])
    }

    private var nftBodyData: String { nftBody }

    func testDamagedBodyIsNeverSilent() {
        XCTAssertEqual(AlkuGramTransferAssets.asset(body: "not a cell", to: "x")?.kind, .call)
        XCTAssertEqual(AlkuGramTransferAssets.asset(body: "", to: "x")?.kind, .call)
        let bytes = AlkuGramTonAddress.bytes(hex: jettonBody)!
        for length in 0 ..< bytes.count {
            XCTAssertEqual(AlkuGramTransferAssets.asset(body: Data(bytes.prefix(length)).base64EncodedString(), to: "x")?.kind, .call)
        }
        for index in bytes.indices {
            for bit in 0 ..< 8 {
                var damaged = bytes
                damaged[index] ^= 1 << UInt8(bit)
                _ = AlkuGramTransferAssets.asset(body: Data(damaged).base64EncodedString(), to: "x")
            }
        }
        XCTAssertNil(AlkuGramTransferAssets.asset(body: "b5ee9c720101010100020000" + "00", to: "x"), "an empty cell carries nothing")
        XCTAssertNil(AlkuGramTransferAssets.asset(body: "b5ee9c7201010101000600000800000000", to: "x"), "a comment carries nothing")
    }

    func testEmulationAddsOnlyWhatTheBodiesDidNotShow() {
        let own = friendly("aa")
        let actions: [AlkuGramTransferAssets.Action] = [
            .init(kind: "jetton_transfer", details: "{\"sender\":\"\(own)\",\"sender_jetton_wallet\":\"\(raw("11"))\",\"amount\":\"2500000000000\"}"),
            .init(kind: "nft_transfer", details: "{\"old_owner\":\"\(own)\",\"nft_item\":\"\(friendly("55"))\",\"new_owner\":\"\(friendly("66"))\"}"),
            .init(kind: "jetton_transfer", details: "{\"sender\":\"\(friendly("77"))\",\"amount\":\"1\"}"),
            .init(kind: "ton_transfer", details: "{}"),
        ]
        let assets = AlkuGramTransferAssets.list([.init(destination: friendly("11"), body: jettonBody, hasStateInit: false)], actions: actions, wallet: own)
        XCTAssertEqual(assets.map(\.kind), [.jetton, .nft])
        XCTAssertEqual(assets.last?.address, friendly("55"))
        XCTAssertEqual(assets.last?.recipient, friendly("66"))
    }

    func testJettons() throws {
        let answer = try json("""
        {"balances":[
        {"balance":"1500000","price":{"prices":{"USD":1.0}},"wallet_address":{"address":"\(raw("11"))"},"jetton":{"address":"\(raw("01"))","name":"Tether USD","symbol":"USD₮","decimals":6,"verification":"whitelist","image":"https://cache.tonapi.io/a"}},
        {"balance":"9000000000","price":{"prices":{"USD":3.0}},"jetton":{"address":"\(raw("02"))","name":"Note\\u202Ecoin\\n","symbol":"NOT","decimals":9,"verification":"none"}},
        {"balance":"0","jetton":{"address":"a","symbol":"ZERO"}},
        {"balance":"5","jetton":{"address":"b","symbol":"SCAM","verification":"blacklist"}}]}
        """)
        let jettons = try XCTUnwrap(AlkuGramTonapi.jettons(answer))
        XCTAssertEqual(jettons.map(\.symbol), ["NOT", "USD₮"])
        XCTAssertEqual(jettons.map(\.units), ["9000000000", "1500000"])
        XCTAssertEqual(jettons.map(\.decimals), [9, 6])
        XCTAssertEqual(jettons.map(\.usd), [27, 1.5])
        XCTAssertEqual(jettons[0].name, "Notecoin", "a token's name cannot turn the text around")
        let names = AlkuGramTonapi.jettonNames(answer)
        XCTAssertEqual(names[raw("11")], .init(symbol: "USD₮", decimals: 6, isVerified: true))
        XCTAssertEqual(names[raw("01")], names[raw("11")])
        XCTAssertEqual(names[raw("02")]?.isVerified, false)
        XCTAssertNil(AlkuGramTonapi.jettons(["error": "busy"]))
    }

    func testNftHistory() throws {
        let answer = try json("""
        {"operations":[
        {"transaction_hash":"h1","utime":1700000000,"source":{"address":"\(raw("bb"))","name":"alice.ton"},"destination":{"address":"\(raw("aa"))"},"item":{"address":"\(raw("05"))","metadata":{"name":"Cat #1"},"collection":{"address":"\(raw("06"))","name":"Cats"}}},
        {"transaction_hash":"h2","utime":1700000001,"source":{"address":"\(raw("aa"))"},"destination":{"address":"\(raw("cc"))"},"item":{"address":"\(raw("05"))"}},
        {"transaction_hash":"h3","utime":1700000002,"destination":{"address":"\(raw("aa"))"},"item":{"address":"\(raw("05"))","collection":{"address":"\(raw("06"))","name":"Cats"}}},
        {"transaction_hash":"h4","utime":1700000003,"source":{"address":"\(raw("bb"))"},"destination":{"address":"\(raw("cc"))"},"item":{}}]}
        """)
        let history = try XCTUnwrap(AlkuGramTonapi.nftHistory(answer, own: friendly("aa")))
        XCTAssertEqual(history.map(\.hash), ["h1", "h2", "h3"])
        XCTAssertEqual(history.map(\.incoming), [true, false, true])
        XCTAssertEqual(history.map(\.name), ["Cat #1", "NFT", "NFT"])
        XCTAssertEqual(history.map(\.peerName), ["alice.ton", nil, "Cats"])
        XCTAssertEqual(history.map(\.peer), [friendly("bb"), friendly("cc"), friendly("06")])
    }

    func testClosedDoorAsksNobody() {
        XCTAssertFalse(AlkuGramWeb.isOpen)
        var answers = 0
        _ = AlkuGramTonapi.jettons(friendly("aa")) { XCTAssertNil($0); answers += 1 }
        _ = AlkuGramTonapi.nftHistory(friendly("aa")) { XCTAssertNil($0); answers += 1 }
        _ = AlkuGramTonapi.owner(nft: friendly("aa")) { XCTAssertNil($0); answers += 1 }
        _ = AlkuGramTonapi.names(wallet: friendly("aa"), jettons: true, items: [raw("01")]) { _ in XCTFail("nothing was asked") }
        XCTAssertEqual(answers, 3)
    }

    func testQuestionsGoToTonapiOnly() {
        var asked: [String] = []
        AlkuGramWeb.rehearse { request, answer in
            asked.append(request.url!.absoluteString)
            answer(Data("{\"metadata\":{\"name\":\"Cat\"},\"collection\":{\"name\":\"Cats\"},\"owner\":{\"address\":\"\(self.raw("bb"))\"}}".utf8))
            return {}
        }
        var names = AlkuGramAssetNames(), owner: String?
        _ = AlkuGramTonapi.names(wallet: "UQabc", jettons: true, items: [friendly("01"), raw("01"), "junk"]) { names = $0 }
        _ = AlkuGramTonapi.owner(nft: raw("01")) { owner = $0 }
        XCTAssertFalse(AlkuGramWeb.isOpen)
        XCTAssertEqual(asked, ["https://tonapi.io/v2/accounts/UQabc/jettons", "https://tonapi.io/v2/nfts/\(raw("01"))", "https://tonapi.io/v2/nfts/\(raw("01"))"])
        XCTAssertEqual(names.nfts, [raw("01"): "Cat · Cats"])
        XCTAssertEqual(owner, friendly("bb"))
    }

    func testNumberOwnership() {
        alkuGramSetLanguageCode("en")
        let wallet = friendly("aa")
        func verdict(_ value: AlkuGramNumberOwnership, linked: String? = nil) -> AlkuGramNumberOwnership.Verdict { value.verdict(usernames: ["Alice"], linkedWallet: linked) }
        XCTAssertEqual(verdict(.wallet(address: wallet, numbers: 9, usernames: ["alice"])), .ownedConfirmed)
        XCTAssertEqual(verdict(.wallet(address: wallet, numbers: 9, usernames: []), linked: raw("aa")), .ownedConfirmed)
        XCTAssertEqual(verdict(.wallet(address: wallet, numbers: 5, usernames: [])), .rented(numbers: 5))
        XCTAssertEqual(verdict(.wallet(address: wallet, numbers: 4, usernames: [])), .owned)
        XCTAssertEqual(verdict(.wallet(address: wallet, numbers: nil, usernames: [])), .owned)
        XCTAssertEqual(verdict(.contract(address: wallet)), .rented(numbers: nil))
        XCTAssertEqual(AlkuGramNumberOwnership.onSale(address: wallet, venue: .getgems).label(usernames: []), "🏷 sale contract — for sale on GetGems")
        XCTAssertEqual(AlkuGramNumberOwnership.number(phone: "+888 0123 4567"), "88801234567")
        XCTAssertNil(AlkuGramNumberOwnership.number(phone: "+7 888 123"))
    }

    func testFragmentPage() {
        let sold = AlkuGramFragmentLot(page: "<span class=\"tm-section-header-status tm-status-unavail\">Sold</span><th>Owner</th><td><a href=\"https://tonviewer.com/\(friendly("aa"))\" class=\"tm-wallet\">")
        XCTAssertEqual(sold, AlkuGramFragmentLot(owner: friendly("aa")))
        XCTAssertEqual(AlkuGramFragmentLot(page: "<span class=\"tm-section-header-status x\">\nOn auction </span>").sale, .fragmentAuction)
        XCTAssertEqual(AlkuGramFragmentLot(page: "tm-section-header-status").sale, nil)
        XCTAssertEqual(AlkuGramFragmentLot.usernames(["nft_items": [["content": ["uri": "https://nft.fragment.com/username/Alice.json"]], ["content": [:]]]]), ["alice"])
    }

    func testWalletLinksFollowTheChosenExplorer() {
        func link(_ explorer: Int, transactions: Bool, _ rest: String) -> String {
            let link = alkuGramExplorerBase("https://server.example", transactions: transactions, explorer: explorer) + rest
            return alkuGramTonviewerUrl(link, explorer: explorer) ?? link
        }
        XCTAssertEqual(link(0, transactions: false, "/EQabc"), "https://tonviewer.com/EQabc")
        XCTAssertEqual(link(1, transactions: false, "/EQabc"), "https://tonscan.org/address/EQabc")
        XCTAssertEqual(link(2, transactions: false, "/EQabc"), "https://server.example/EQabc")
        XCTAssertEqual(link(0, transactions: true, "/transaction/1f"), "https://tonviewer.com/transaction/1f")
        XCTAssertEqual(link(1, transactions: true, "/transaction/1f"), "https://tonscan.org/tx/1f")
    }

    func testCardDesignIsKept() {
        let suite = "alkugram.tests.\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        AlkuGramSettingsStore(defaults: defaults).update { $0.cardDesign = AlkuGramCardDesign.aurora.rawValue }
        XCTAssertEqual(AlkuGramSettingsStore(defaults: defaults).current.cardDesign, "aurora")
        XCTAssertEqual(AlkuGramCardDesign.ids.first, "")
    }
}
