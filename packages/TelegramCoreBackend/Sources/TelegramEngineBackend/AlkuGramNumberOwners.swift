import AlkuGramBase
import Foundation
import SwiftSignalKit
import TelegramCore

/// Who holds an anonymous +888 number, asked at Fragment and toncenter.com.
public enum AlkuGramNumberOwners {
    private static let kept = Atomic<[String: (value: AlkuGramNumberOwnership, date: Date)]>(value: [:])
    private static let freshness: TimeInterval = 10 * 60

    /// nil when the phone is no anonymous number, the services did not answer or AlkuGram may not ask them. A profile
    /// rebuilds its rows on every update of the peer, so an answer is kept for ten minutes.
    public static func owner(phone: String) -> Signal<AlkuGramNumberOwnership?, NoError> {
        guard AlkuGramWeb.isOpen, let number = AlkuGramNumberOwnership.number(phone: phone) else { return .single(nil) }
        if let entry = kept.with({ $0[number] }), Date().timeIntervalSince(entry.date) < freshness { return .single(entry.value) }
        return lot("number/" + number) |> mapToSignal { lot -> Signal<AlkuGramNumberOwnership?, NoError> in
            if let sale = lot?.sale { return .single(.onSale(address: nil, venue: sale)) }
            guard let address = lot?.owner else { return .single(nil) }
            return alkuGramNftHolderKind(address: address) |> mapToSignal { kind -> Signal<AlkuGramNumberOwnership?, NoError> in
                switch kind {
                case nil: return .single(nil)
                case .wallet: return holdings(address) |> map { .wallet(address: address, numbers: $0, usernames: $1) }
                case .onSale(let venue): return .single(.onSale(address: address, venue: AlkuGramSaleVenue(venue)))
                case .marketappListing: return .single(.marketapp(address: address))
                case .rental, .contract: return .single(.contract(address: address))
                }
            }
        } |> beforeNext { value in
            if let value { _ = kept.modify { $0.merging([number: (value, Date())]) { $1 } } }
        }
    }

    private static func lot(_ path: String) -> Signal<AlkuGramFragmentLot?, NoError> {
        Signal { subscriber in
            ActionDisposable(action: AlkuGramFragmentLot.load(path) {
                subscriber.putNext($0)
                subscriber.putCompletion()
            })
        }
    }

    private static func holdings(_ address: String) -> Signal<(Int?, Set<String>), NoError> {
        func items(_ collection: String) -> Signal<[String: Any]?, NoError> {
            alkuGramToncenterRequest(path: "/api/v3/nft/items", query: ["owner_address": address, "collection_address": collection, "limit": "1000"])
        }
        return combineLatest(items(AlkuGramFragmentLot.numbersCollection), items(AlkuGramFragmentLot.usernamesCollection))
            |> map { (($0?["nft_items"] as? [Any])?.count, AlkuGramFragmentLot.usernames($1)) }
    }
}

public extension AlkuGramSaleVenue {
    init(_ venue: AlkuGramNftSaleVenue) {
        switch venue {
        case .getgems: self = .getgems
        case .getgemsAuction: self = .getgemsAuction
        case .fragmentSale: self = .fragmentSale
        case .fragmentAuction: self = .fragmentAuction
        case .marketplace: self = .marketplace
        }
    }
}
