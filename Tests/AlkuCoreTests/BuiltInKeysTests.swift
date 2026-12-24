import XCTest
@testable import AlkuCore

/// The keys a package brings, with invented ones.
final class BuiltInKeysTests: XCTestCase {
    private func file(_ plain: [UInt8]) -> Data {
        let mask = (0..<plain.count).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) }
        return Data(BuiltInKeys.magic + mask + zip(plain, mask).map { $0 ^ $1 })
    }

    func testReadsWhatThePackagerWrites() throws {
        let hash = (0..<16).map { UInt8($0) }, client = (0..<32).map { UInt8(200 - $0) }
        let keys = try XCTUnwrap(BuiltInKeys(file([0x39, 0x30, 0, 0] + hash + client)))
        XCTAssertEqual(keys.api.id, 12345)
        XCTAssertEqual(keys.api.hash, "000102030405060708090a0b0c0d0e0f")
        XCTAssertEqual(keys.client, client)
    }

    func testRefusesAnythingElse() {
        let good = file([1, 0, 0, 0] + [UInt8](repeating: 7, count: 48))
        XCTAssertNotNil(BuiltInKeys(good))
        XCTAssertNil(BuiltInKeys(Data()))
        XCTAssertNil(BuiltInKeys(good.dropLast()))
        XCTAssertNil(BuiltInKeys(Data([0]) + good.dropFirst()))
        XCTAssertNil(BuiltInKeys(file([UInt8](repeating: 0, count: 52))), "no api_id")
        XCTAssertNil(BuiltInKeys.shared, "a build from source has none")
    }
}
