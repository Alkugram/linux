import AlkuPluginKit
import XCTest

final class OldDigestTests: XCTestCase {
    private func text(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    func testKnownAnswers() {
        XCTAssertEqual(text(OldDigest.md5([])), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(text(OldDigest.md5(Array("message digest".utf8))), "f96b697d7cb7938d525a2f31aaf161d0")
        XCTAssertEqual(text(OldDigest.md5(Array(String(repeating: "1234567890", count: 8).utf8))), "57edf4a22be3c955ac49da2e2107b67a")
        XCTAssertEqual(text(OldDigest.sha1([])), "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        XCTAssertEqual(text(OldDigest.sha1(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))), "84983e441c3bd26ebaae4aa1f95129e5e54670f1")
    }
}
