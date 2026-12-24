@testable import AlkuCore
import Foundation
import TDClient
import XCTest

/// A TDLib database of an account that never existed, signed in without a server: TDLib's binlog says "auth ok" and names an
/// invented user and a random authorization key no server knows. TDLib opens it as its own; it is kept off the network.
enum OfflineDatabase {
    /// TDLib's binlog events (BinlogEvent.h, BinlogKeyValue.h): size, id, type, flags, extra, data, crc32.
    static func write(to folder: URL) throws {
        var binlog = Data(), id: UInt64 = 1, authKey = Data()
        append(UInt64.random(in: 1 ... .max), &authKey)
        append(UInt32(1), &authKey)
        authKey += string(KeySeal.random(256))
        for (key, value) in [("auth", Data("ok".utf8)), ("my_id", Data("777123456".utf8)), ("main_dc_id", Data("2".utf8)), ("auth2", authKey)] {
            let body = string(Data(key.utf8)) + string(value)
            var event = Data()
            append(UInt32(32 + body.count), &event)
            append(id, &event)
            append(UInt32(0x4327), &event)
            append(UInt32(0), &event)
            append(UInt64(0), &event)
            event += body
            append(crc32(event), &event)
            binlog += event
            id += 1
        }
        let db = folder.appendingPathComponent("db")
        try FileManager.default.createDirectory(at: db, withIntermediateDirectories: true)
        try binlog.write(to: db.appendingPathComponent("td.binlog"))
    }

    private static func append<T: FixedWidthInteger>(_ value: T, _ data: inout Data) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    private static func string(_ bytes: Data) -> Data {
        let size = bytes.count
        var data = Data(size < 254 ? [UInt8(size)] : [254, UInt8(size & 255), UInt8(size >> 8 & 255), UInt8(size >> 16)]) + bytes
        while data.count % 4 != 0 { data.append(0) }
        return data
    }
    private static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { crc, byte in (0 ..< 8).reduce(crc ^ UInt32(byte)) { c, _ in c & 1 == 1 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 } }
    }

    @MainActor static func account(_ folder: URL, keys: [Data] = [Data()]) -> Account {
        let account = Account(config: AccountConfig(directory: folder, testDC: false, credentials: .tdlibSampleForTestDC))
        account.databaseKeys = keys
        // Before the parameters, so that TDLib never connects.
        account.client.send(TDObject("setNetworkType", ["type": ["@type": "networkTypeNone"]]))
        return account
    }

    enum Outcome: Equatable { case opened(Data), refused }

    /// Opens the folder with real TDLib and waits for its answer.
    @MainActor static func open(_ folder: URL, keys: [Data]) async -> (Account, Outcome) {
        let account = account(folder, keys: keys)
        var outcome: Outcome?
        account.onDatabase = { outcome = $0.map(Outcome.opened) ?? .refused }
        account.start()
        for _ in 0 ..< 1000 where outcome == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        if case .opened? = outcome { for _ in 0 ..< 500 where account.authState == .starting { try? await Task.sleep(nanoseconds: 10_000_000) } }
        return (account, outcome ?? .refused)
    }

    @MainActor static func close(_ account: Account) async {
        account.close()
        for _ in 0 ..< 1000 where account.authState != .closed { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
}
