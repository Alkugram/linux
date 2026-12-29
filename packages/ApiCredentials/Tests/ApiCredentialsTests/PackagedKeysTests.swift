import XCTest
@testable import ApiCredentials

final class PackagedKeysTests: XCTestCase {
    private let plain = [0x40, 0xE2, 0x01, 0x00] + [UInt8](0..<16) + [UInt8](repeating: 0xAB, count: 32)

    private func file(_ plain: [UInt8]) -> Data {
        let mask = plain.indices.map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }
        return Data(PackagedKeys.magic + mask + zip(plain, mask).map { $0 ^ $1 })
    }

    func testKeysAreReadFromUnderTheirMask() throws {
        let keys = try XCTUnwrap(PackagedKeys(file(plain)))
        XCTAssertEqual(keys.apiId, 123456)
        XCTAssertEqual(keys.apiHash, "000102030405060708090a0b0c0d0e0f")
        XCTAssertEqual(keys.client, String(repeating: "ab", count: 32))
    }

    func testADamagedFileGivesNoKeys() {
        for data in [Data(), file(plain).dropLast(), file(plain) + [0], Data(repeating: 1, count: 112), file([0, 0, 0, 0] + plain.dropFirst(4)), file([0, 0, 0, 0x80] + plain.dropFirst(4))] {
            XCTAssertNil(PackagedKeys(Data(data)))
        }
    }
}
