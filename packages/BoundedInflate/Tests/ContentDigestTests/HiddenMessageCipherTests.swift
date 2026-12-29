@testable import ContentDigest
import XCTest

final class HiddenMessageCipherTests: XCTestCase {
    func testAgreesOnTheKeysOfRFC7748() {
        let bob = bytes("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
        let alicePublic = bytes("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"), bobPublic = bytes("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f")
        let shared = bytes("4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742")
        XCTAssertEqual(X25519.publicKey(of: bob), bobPublic)
        XCTAssertEqual(X25519.sharedSecret(bob, with: alicePublic), shared)
        XCTAssertEqual(X25519.sharedSecret(bytes("4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d"), with: bytes("e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493")),
                       bytes("95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957"), "the top bit of a point is ignored")
        var scalar = [9] + [UInt8](repeating: 0, count: 31), point = scalar
        for round in 1 ... 1000 {
            (scalar, point) = (X25519.sharedSecret(scalar, with: point) ?? [], scalar)
            if round == 1 { XCTAssertEqual(scalar, bytes("422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079")) }
        }
        XCTAssertEqual(scalar, bytes("684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51"))
    }

    func testRefusesKeysThatAreNone() {
        let secret = [UInt8](repeating: 7, count: 32)
        for point in [[UInt8](repeating: 0, count: 32), [1] + [UInt8](repeating: 0, count: 31), [UInt8](repeating: 9, count: 31), []] { XCTAssertNil(X25519.sharedSecret(secret, with: point)) }
        XCTAssertNil(X25519.publicKey(of: [1, 2, 3]))
    }

    func testTheOneTimeAuthenticatorOfRFC8439() {
        XCTAssertEqual(ChaCha20Poly1305.poly1305(Array("Cryptographic Forum Research Group".utf8), key: bytes("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b")), bytes("a8061dc1305136c6c22b8baf0c0127a9"))
        let zeros = [UInt8](repeating: 0, count: 16), ones = [UInt8](repeating: 255, count: 16), two = [2] + [UInt8](repeating: 0, count: 15)
        XCTAssertEqual(ChaCha20Poly1305.poly1305(ones, key: two + zeros), [3] + [UInt8](repeating: 0, count: 15))
        XCTAssertEqual(ChaCha20Poly1305.poly1305(two, key: two + ones), [3] + [UInt8](repeating: 0, count: 15))
        let one = [1] + [UInt8](repeating: 0, count: 15)
        XCTAssertEqual(ChaCha20Poly1305.poly1305(ones + [0xf0] + ones.dropFirst() + [0x11] + zeros.dropFirst(), key: one + zeros), [5] + [UInt8](repeating: 0, count: 15))
        XCTAssertEqual(ChaCha20Poly1305.poly1305(ones + [0xfb] + [UInt8](repeating: 0xfe, count: 15) + [UInt8](repeating: 1, count: 16), key: one + zeros), zeros)
        XCTAssertEqual(ChaCha20Poly1305.poly1305([0xfd] + ones.dropFirst(), key: two + zeros), [0xfa] + ones.dropFirst())
    }

    func testSealsAndOpensLikeRFC8439() throws {
        let key = (0x80 ... 0x9f).map { UInt8($0) }, nonce = bytes("070000004041424344454647"), header = bytes("50515253c0c1c2c3c4c5c6c7")
        let text = Array("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.".utf8)
        let sealed = bytes("""
        d31a8d34648e60db7b86afbc53ef7ec2 a4aded51296e08fea9e2b5a736ee62d6 3dbea45e8ca9671282fafb69da92728b 1a71de0a9e060b2905d6a5b67ecd3b36
        92ddbd7f2d778b8c9803aee328091b58 fab324e4fad675945585808b4831d7bc 3ff4def08e4b7a9de576d26586cec64b 6116 1ae10b594f09e26a7e902ecbd0600691
        """)
        XCTAssertEqual(ChaCha20Poly1305.seal(text, key: key, nonce: nonce, authenticating: header), sealed)
        XCTAssertEqual(ChaCha20Poly1305.open(sealed, key: key, nonce: nonce, authenticating: header), text)
        for index in sealed.indices {
            for bit in 0 ..< 8 {
                var changed = sealed
                changed[index] ^= 1 << UInt8(bit)
                XCTAssertNil(ChaCha20Poly1305.open(changed, key: key, nonce: nonce, authenticating: header), "byte \(index), bit \(bit)")
            }
        }
        for shared in [UInt8(0), 1, 128, 255] { XCTAssertNil(ChaCha20Poly1305.open(sealed.dropLast(16) + [UInt8](repeating: shared, count: 16), key: key, nonce: nonce, authenticating: header)) }
        XCTAssertNil(ChaCha20Poly1305.open(sealed, key: key, nonce: nonce, authenticating: header + [0]))
        XCTAssertNil(ChaCha20Poly1305.open(sealed, key: key.reversed(), nonce: nonce, authenticating: header))
        XCTAssertNil(ChaCha20Poly1305.open([], key: key, nonce: nonce, authenticating: header))
        XCTAssertNil(ChaCha20Poly1305.seal(text, key: [], nonce: nonce, authenticating: header))
    }
}
