import AlkuGramBase
import LoomCore
import SwiftSignalKit
import TelegramEngineBackend
import WalletContext
@testable import WalletUI
import XCTest

final class AlkuGramWalletDataTests: XCTestCase {
    private typealias Backend = LoomAppDataAccountBackend

    override func tearDown() { AlkuGramWeb.close() }

    private func answer(_ signal: AppDataSignal) -> Value? {
        var value: Value?
        let told = expectation(description: "told")
        let disposable = (signal |> take(1)).start(next: { value = $0.value; told.fulfill() })
        wait(for: [told], timeout: 5)
        disposable.dispose()
        return value
    }

    func testNoAnswerIsAFailedPageOfItsWallet() {
        XCTAssertFalse(AlkuGramWeb.isOpen)
        XCTAssertEqual(answer(Backend.walletTokens("UQa")), ["address": "UQa", "failed": true, "items": .list([])])
        XCTAssertEqual(answer(Backend.nftTransfers("UQa")), ["address": "UQa", "failed": true, "items": .list([])])
    }

    func testTokensKeepExactAmountsAndTonapisPicturesOnly() {
        AlkuGramWeb.rehearse { _, answer in
            answer(Data("""
            {"balances":[{"balance":"123456789012345678901234567890","price":{"prices":{"USD":2}},"jetton":{"address":"0:01","symbol":"A","name":"Aa","decimals":18,"image":"https://cache.tonapi.io/a.png"}},
            {"balance":"5","jetton":{"address":"0:02","symbol":"B","name":"Bb","decimals":0,"image":"https://tracker.example/b.png"}}]}
            """.utf8))
            return {}
        }
        let items = answer(Backend.walletTokens("UQa"))?.member("items")?.asList ?? []
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first?.member("units"), "123456789012345678901234567890")
        XCTAssertEqual(items.first?.member("image"), "walletToken:https://cache.tonapi.io/a.png")
        XCTAssertEqual(items.last?.member("image"), Value.null)
        XCTAssertEqual(items.last?.member("usd"), Value.null)
    }

    func testPicturesComeFromTonapiOnly() {
        for url in ["http://tonapi.io/a", "https://tonapi.io.example/a", "https://nottonapi.io/a", "file:///etc/hosts", "ipfs://a", ""] { XCTAssertNil(WalletTokenImages.name(url), url) }
        XCTAssertNotNil(WalletTokenImages.name("https://tonapi.io/a"))
    }

    func testARequestTellsWhatItTakes() {
        let comment = "b5ee9c7201010101000600000800000000", jetton = "b5ee9c720101020100650001b40f8a7ea55ecf57d735066d2460246139ca800800f52547902494daa24c332ecb41067ee9b6bae7b244a68ce0c5007ddc22f4b01f001f5d9cc275e5514e8386836ef59caa82e043c006d404f512ab7ee893e38f5f8d8847868c0101000be8e8e46c0020"
        func request(_ payload: WalletContext.TonConnectOperationRequest.Message.Payload) -> Value {
            Backend.transferAssets(.init(id: "1", applicationName: "App", domain: "app.example", icon: nil, method: .sendTransaction,
                                         messages: [.init(id: "m", destination: WalletSamples.otherRaw, amountNanograms: "1", payload: payload, stateInit: nil)],
                                         feeNanograms: "1", validUntil: nil, relayerWillSubmit: false, needsWalletStateInit: false, warnings: [], actions: [], signData: nil), wallet: nil)
        }
        XCTAssertEqual(request(.empty), .list([]))
        XCTAssertEqual(request(.comment("hi")), .list([]))
        XCTAssertEqual(request(.raw(comment)), .list([]))
        let taken = request(.raw(jetton)).asList
        XCTAssertEqual(taken?.count, 1)
        XCTAssertEqual(taken?.first?.member("kind"), "jetton")
        XCTAssertEqual(taken?.first?.member("amount"), "2500000000000")
        XCTAssertEqual(taken?.first?.member("key"), .string(WalletSamples.otherRaw))
        XCTAssertNotEqual(taken?.first?.member("recipient"), Value.null)
        XCTAssertEqual(request(.raw("not a cell")).asList?.first?.member("kind"), "call")
    }
}

private extension Value {
    func member(_ name: String) -> Value? {
        guard case let .record(fields) = self else { return nil }
        return fields[name]
    }
}
