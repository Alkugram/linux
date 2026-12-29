import AlkuGramBase
import Foundation
import ImageDecodeXPC
import LoomCore
import LoomTelegramAPI
import LoomUI
import SwiftSignalKit
import TelegramEngineBackend

private func walletAnswers<T>(_ ask: @escaping (@escaping (T) -> Void) -> () -> Void, _ record: @escaping (T) -> Value) -> AppDataSignal {
    Signal { subscriber in
        ActionDisposable(action: ask { subscriber.putNext(LoomAppDataUpdate(record($0))) })
    } |> deliverOnMainQueue
}

@available(macOS 10.15, *)
extension LoomAppDataAccountBackend {
    static func walletTokens(_ address: String) -> AppDataSignal {
        walletAnswers({ AlkuGramTonapi.jettons(address, $0) }, { page(address, $0) { jetton in
            ["address": .string(jetton.address), "symbol": .string(jetton.symbol), "name": .string(jetton.name), "units": .string(jetton.units),
             "decimals": .int(jetton.decimals), "usd": jetton.usd.map(Value.double) ?? .null, "image": .optionalString(jetton.image.flatMap(WalletTokenImages.name))]
        } })
    }

    static func nftTransfers(_ address: String) -> AppDataSignal {
        walletAnswers({ AlkuGramTonapi.nftHistory(address, $0) }, { page(address, $0) { transfer in
            ["hash": .string(transfer.hash), "timestamp": .int(Int(transfer.date)), "incoming": .bool(transfer.incoming), "peer": .string(transfer.peer),
             "peerName": .optionalString(transfer.peerName), "name": .string(transfer.name), "collection": .string(transfer.collection)]
        } })
    }

    static func assetNames(_ wallet: String, jettons: Bool, items: [String]) -> AppDataSignal {
        walletAnswers({ AlkuGramTonapi.names(wallet: wallet, jettons: jettons, items: items, $0) }, { names in
            ["jettons": .record(names.jettons.mapValues { ["symbol": .string($0.symbol), "decimals": .int($0.decimals), "verified": .bool($0.isVerified)] }),
             "nfts": .record(names.nfts.mapValues(Value.string))]
        })
    }

    private static func page<Item>(_ address: String, _ items: [Item]?, _ record: (Item) -> Value) -> Value {
        ["address": .string(address), "failed": .bool(items == nil), "items": .list((items ?? []).map(record))]
    }

    static func transferAsset(_ asset: AlkuGramTransferAsset) -> Value {
        ["kind": .string(asset.kind.rawValue), "amount": .optionalString(asset.amount), "address": .string(asset.address),
         "key": .string(AlkuGramTonAddress.raw(asset.address) ?? asset.address), "recipient": .optionalString(asset.recipient),
         "opcode": asset.opcode.map { .int(Int($0)) } ?? .null]
    }
}

/// Token pictures, from tonapi.io's own copies only: a token's author never learns who looks at it.
@available(macOS 10.15, *)
enum WalletTokenImages {
    private static let prefix = "walletToken:"
    private static let largest = 2 * 1024 * 1024

    static func name(_ url: String) -> String? {
        guard let parts = URLComponents(string: url), parts.scheme == "https", let host = parts.host?.lowercased(), host == "tonapi.io" || host.hasSuffix(".tonapi.io") else { return nil }
        return prefix + url
    }

    static func register(_ images: LoomImagePipeline) {
        images.register(prefix) { name, size, scale, deliver in
            deliver(nil, false)
            let side = Int(max(1, min(256, max(size.width, size.height) * scale)))
            return AlkuGramWeb.data(String(name.dropFirst(prefix.count))) { data in
                ImageDecodeClient.synchronousQueue.async {
                    let image = data.flatMap { $0.count <= largest ? isolatedCGImage(data: $0, maxPixelSize: side) : nil }
                    DispatchQueue.main.async { deliver(image, true) }
                }
            }
        }
    }
}
