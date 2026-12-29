import Foundation

/// One thing a request takes out of the wallet besides its Grams.
///
/// A request of a dApp or a bot is a list of messages. Each carries Grams, and its body can tell the contract it goes to
/// to move something else: a jetton wallet `transfer` (TEP-74) moves the user's tokens, an NFT item `transfer` (TEP-62)
/// gives the item away. The bodies are read here, on the device, so the warning does not wait for the emulation; the
/// emulation's own actions add what the bodies cannot show.
public struct AlkuGramTransferAsset: Equatable {
    public enum Kind: String {
        case jetton, burn, nft
        /// A body this reader does not know: the contract may do anything with it.
        case call
        case deploy
    }

    public var kind: Kind
    /// Base units of a jetton.
    public var amount: String?
    /// The jetton (its master or the user's jetton wallet), the NFT item or the contract, as it was written.
    public var address: String
    /// The new owner of the jetton or NFT.
    public var recipient: String?
    public var opcode: UInt32?

    public init(kind: Kind, amount: String? = nil, address: String, recipient: String? = nil, opcode: UInt32? = nil) {
        (self.kind, self.amount, self.address, self.recipient, self.opcode) = (kind, amount, address, recipient, opcode)
    }

    /// Whether something of value leaves the wallet.
    public var movesValue: Bool { kind == .jetton || kind == .burn || kind == .nft }
}

public enum AlkuGramTransferAssets {
    public struct Message {
        public var destination: String
        /// The body as a BOC; nil for an empty body or a text comment.
        public var body: String?
        public var hasStateInit: Bool

        public init(destination: String, body: String?, hasStateInit: Bool) {
            (self.destination, self.body, self.hasStateInit) = (destination, body, hasStateInit)
        }
    }

    public struct Action {
        public var kind, details: String

        public init(kind: String, details: String) { (self.kind, self.details) = (kind, details) }
    }

    private static let jettonTransfer: UInt32 = 0x0f8a7ea5, jettonBurn: UInt32 = 0x595f07bc, nftTransfer: UInt32 = 0x5fcc3d14

    /// What the bodies say, then what only the emulation shows. `wallet` tells which actions start at this wallet.
    public static func list(_ messages: [Message], actions: [Action], wallet: String?) -> [AlkuGramTransferAsset] {
        let read = messages.flatMap { message -> [AlkuGramTransferAsset] in
            let body = message.body.flatMap { asset(body: $0, to: message.destination) }
            return [body, message.hasStateInit ? AlkuGramTransferAsset(kind: .deploy, address: message.destination) : nil].compactMap { $0 }
        }
        return read + emulated(actions, wallet: wallet.flatMap(AlkuGramTonAddress.raw), read: read)
    }

    /// nil for a plain transfer. A body that is known but damaged still goes to the contract, so it is told as a call.
    static func asset(body: String, to destination: String) -> AlkuGramTransferAsset? {
        let call = AlkuGramTransferAsset(kind: .call, address: destination)
        guard let data = boc(body), var cell = AlkuGramBocCell(data) else { return call }
        guard let code = cell.uint(32) else { return cell.isEmpty ? nil : call }
        let opcode = UInt32(code)
        switch opcode {
        case 0: return nil
        case jettonTransfer:
            if cell.skip(64), let amount = cell.coins(), let owner = cell.address() {
                return AlkuGramTransferAsset(kind: .jetton, amount: amount, address: destination, recipient: owner.address)
            }
        case jettonBurn:
            if cell.skip(64), let amount = cell.coins() { return AlkuGramTransferAsset(kind: .burn, amount: amount, address: destination) }
        case nftTransfer:
            if cell.skip(64), let owner = cell.address() { return AlkuGramTransferAsset(kind: .nft, address: destination, recipient: owner.address) }
        default: break
        }
        return AlkuGramTransferAsset(kind: .call, address: destination, opcode: opcode)
    }

    private static func emulated(_ actions: [Action], wallet: String?, read: [AlkuGramTransferAsset]) -> [AlkuGramTransferAsset] {
        let known = Set(read.filter(\.movesValue).compactMap { AlkuGramTonAddress.raw($0.address) })
        return actions.compactMap { action in
            let details = (try? JSONSerialization.jsonObject(with: Data(action.details.utf8))) as? [String: Any] ?? [:]
            func text(_ keys: String...) -> String? {
                keys.lazy.compactMap { details[$0] as? String ?? (details[$0] as? NSNumber)?.stringValue }.first
            }
            func friendly(_ address: String?) -> String? { address.map { AlkuGramTonAddress.friendly(raw: $0) ?? $0 } }
            func isForeign(_ owner: String?) -> Bool {
                guard let wallet, let owner = owner.flatMap(AlkuGramTonAddress.raw) else { return false }
                return owner != wallet
            }
            switch action.kind {
            case "jetton_transfer", "jetton_burn":
                let jettonWallet = text("sender_jetton_wallet", "jetton_wallet")
                guard !isForeign(text("sender")), !(jettonWallet.flatMap(AlkuGramTonAddress.raw).map(known.contains) ?? false) else { return nil }
                let burns = action.kind == "jetton_burn"
                return AlkuGramTransferAsset(kind: burns ? .burn : .jetton, amount: text("amount"), address: jettonWallet ?? text("asset") ?? "",
                                             recipient: burns ? nil : friendly(text("receiver")))
            case "nft_transfer", "nft_item_transfer":
                guard let item = text("nft_item", "nft_address"), !isForeign(text("old_owner", "sender")), !(AlkuGramTonAddress.raw(item).map(known.contains) ?? false) else { return nil }
                return AlkuGramTransferAsset(kind: .nft, address: item, recipient: friendly(text("new_owner")))
            default: return nil
            }
        }
    }

    /// Base64 (TON Connect), base64url or hex.
    static func boc(_ text: String) -> Data? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("b5ee9c72"), let bytes = AlkuGramTonAddress.bytes(hex: text) { return Data(bytes) }
        return AlkuGramTonAddress.base64(text)
    }
}

/// The root cell of a BOC, read bit by bit: every field looked at here is in it. Every read is bounds checked.
struct AlkuGramBocCell {
    private var bytes: ArraySlice<UInt8>
    private let bits, refs: Int
    private var offset = 0

    static let largest = 16 * 1024

    init?(_ data: Data) {
        guard data.count <= Self.largest else { return nil }
        let all = [UInt8](data)
        var at = 0
        func number(_ count: Int) -> Int? {
            guard count > 0, count <= 4, at + count <= all.count else { return nil }
            defer { at += count }
            return all[at ..< at + count].reduce(0) { $0 << 8 | Int($1) }
        }
        guard number(4) == 0xb5ee9c72, let flags = number(1), flags & 0x38 == 0, let offsets = number(1), case let size = flags & 7, (1 ... 4).contains(size), (1 ... 4).contains(offsets),
              let cells = number(size), let roots = number(size), let absent = number(size), let length = number(offsets), let root = number(size),
              cells > 0, roots == 1, absent == 0, root < cells, cells <= length / 2 else { return nil }
        if flags & 0x80 != 0 { at += cells * offsets }
        guard at + length + (flags & 0x40 != 0 ? 4 : 0) == all.count else { return nil }
        let end = at + length
        for index in 0 ... root {
            guard at + 2 <= end else { return nil }
            let refs = Int(all[at]), descriptor = Int(all[at + 1]), start = at + 2, stop = start + (descriptor + 1) / 2
            guard refs <= 4, stop + refs * size <= end else { return nil }
            guard index == root else {
                at = stop + refs * size
                continue
            }
            var bits = (stop - start) * 8
            if descriptor & 1 != 0 {
                guard let last = all[start ..< stop].last, last != 0 else { return nil }
                bits -= last.trailingZeroBitCount + 1
            }
            (self.bytes, self.bits, self.refs) = (all[start ..< stop], bits, refs)
            return
        }
        return nil
    }

    var isEmpty: Bool { bits == 0 && refs == 0 }

    mutating func skip(_ count: Int) -> Bool {
        guard offset + count <= bits else { return false }
        offset += count
        return true
    }

    mutating func uint(_ count: Int) -> UInt64? {
        guard count <= 64, offset + count <= bits else { return nil }
        var value: UInt64 = 0
        for bit in offset ..< offset + count { value = value << 1 | UInt64(bytes[bytes.startIndex + bit / 8] >> (7 - UInt8(bit % 8)) & 1) }
        offset += count
        return value
    }

    /// `VarUInteger 16` as a decimal string: up to 120 bits.
    mutating func coins() -> String? {
        guard let length = uint(4) else { return nil }
        var digits: [UInt8] = [0]
        for _ in 0 ..< length {
            guard let byte = uint(8) else { return nil }
            var carry = Int(byte)
            for index in digits.indices {
                carry += Int(digits[index]) * 256
                digits[index] = UInt8(carry % 10)
                carry /= 10
            }
            while carry > 0 {
                digits.append(UInt8(carry % 10))
                carry /= 10
            }
        }
        return digits.reversed().map { String($0) }.joined()
    }

    struct Destination { var address: String? }

    /// `MsgAddress`: `addr_none` is a destination without an address; other forms than `addr_std` are not used by wallets.
    mutating func address() -> Destination? {
        guard let tag = uint(2) else { return nil }
        if tag == 0 { return Destination(address: nil) }
        guard tag == 2, uint(1) == 0, let workchain = uint(8) else { return nil }
        var hash = ""
        for _ in 0 ..< 32 {
            guard let byte = uint(8) else { return nil }
            hash += AlkuGramTonAddress.hex(UInt8(byte))
        }
        let raw = "\(Int8(truncatingIfNeeded: workchain)):\(hash)"
        return Destination(address: AlkuGramTonAddress.friendly(raw: raw) ?? raw)
    }
}
