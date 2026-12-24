@testable import AlkuCore
import TDClient
import XCTest

final class AccountsDirectoryTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-accounts-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    func testFoldersListSignedInAccountsMainFirst() {
        let accounts = AccountsDirectory(root: root)
        XCTAssertEqual(accounts.folders(), [])
        for name in ["10", "main", "2", "test-x"] {
            AccountsDirectory.save(AccountInfo(userId: Int64(name.count), firstName: name, lastName: "", phone: "1", testDC: name == "2"),
                                   at: root.appendingPathComponent(name))
        }
        // A folder without account.json is a sign-in that never finished: not listed.
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("3/db"), withIntermediateDirectories: true)
        XCTAssertEqual(accounts.folders().map(\.name), ["main", "2", "10", "test-x"])
        XCTAssertEqual(accounts.folders()[1].info?.testDC, true)
        // The next new folder is the smallest free number.
        XCTAssertEqual(accounts.newFolder().lastPathComponent, "4")
    }

    func testActiveFolder() {
        let accounts = AccountsDirectory(root: root)
        XCTAssertEqual(accounts.defaultFolder().lastPathComponent, "main")
        accounts.active = "2"
        XCTAssertEqual(accounts.active, "2")
        // A missing folder falls back to main.
        XCTAssertEqual(accounts.defaultFolder().lastPathComponent, "main")
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("2"), withIntermediateDirectories: true)
        XCTAssertEqual(accounts.defaultFolder().lastPathComponent, "2")
        accounts.remove(root.appendingPathComponent("2"))
        XCTAssertNil(accounts.active)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("2").path))
        // Only folders of this directory are removed.
        let outside = root.deletingLastPathComponent().appendingPathComponent("alkugram-keep-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        accounts.remove(outside)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        try? FileManager.default.removeItem(at: outside)
    }

    func testDefaultRootAndLegacy() {
        XCTAssertEqual(AccountsDirectory.defaultRoot(environment: [:], home: "/home/u").path, "/home/u/.local/share/AlkuGram/accounts")
        XCTAssertEqual(AccountsDirectory.defaultRoot(environment: ["XDG_DATA_HOME": "/d"], home: "/home/u").path, "/d/AlkuGram/accounts")
        let legacy = root.appendingPathComponent("legacy-main")
        try? FileManager.default.createDirectory(at: legacy.appendingPathComponent("db"), withIntermediateDirectories: true)
        let accounts = AccountsDirectory(root: root.appendingPathComponent("accounts"))
        accounts.adoptLegacy(legacy)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("accounts/main/db").path))
    }

    func testTitle() {
        XCTAssertEqual(AccountInfo(userId: 1, firstName: "Ann", lastName: "B", phone: "1", testDC: false).title, "Ann")
        XCTAssertEqual(AccountInfo(userId: 1, firstName: "", lastName: "B", phone: "1", testDC: false).title, "B")
        XCTAssertEqual(AccountInfo(userId: 1, firstName: "", lastName: "", phone: "999", testDC: false).title, "+999")
    }
}

final class ScriptedAuthTests: XCTestCase {
    private func run(_ server: ScriptedAuthServer, _ type: String, _ fields: [String: Any] = [:]) -> TDObject {
        var answer = TDObject("none")
        server.send(TDObject(type, fields)) { answer = $0 }
        return answer
    }

    func testCodeThenPasswordThenReady() {
        let server = ScriptedAuthServer()
        var states: [String] = []
        server.onState = { states.append($0.type) }
        server.start()
        XCTAssertEqual(run(server, "setAuthenticationPhoneNumber", ["phone_number": "123"]).string("message"), "PHONE_NUMBER_INVALID")
        XCTAssertEqual(run(server, "setAuthenticationPhoneNumber", ["phone_number": "+1 555 000 0000"]).int("code"), 429)
        XCTAssertEqual(run(server, "setAuthenticationPhoneNumber", ["phone_number": "+1 555 123 4562"]).type, "ok")
        XCTAssertEqual(server.state.object("code_info")?.object("type")?.type, "authenticationCodeTypeSms")
        XCTAssertEqual(run(server, "checkAuthenticationCode", ["code": "11111"]).string("message"), "PHONE_CODE_INVALID")
        XCTAssertEqual(run(server, "checkAuthenticationCode", ["code": ScriptedAuthServer.code]).type, "ok")
        XCTAssertEqual(server.state.string("password_hint"), "pet's name")
        XCTAssertEqual(run(server, "checkAuthenticationPassword", ["password": "nope"]).string("message"), "PASSWORD_HASH_INVALID")
        XCTAssertEqual(run(server, "checkAuthenticationPassword", ["password": ScriptedAuthServer.password]).type, "ok")
        XCTAssertEqual(states, ["authorizationStateWaitPhoneNumber", "authorizationStateWaitCode", "authorizationStateWaitPassword", "authorizationStateReady"])
    }

    func testRecoverySignUpAndQr() {
        let server = ScriptedAuthServer()
        server.start()
        _ = run(server, "setAuthenticationPhoneNumber", ["phone_number": "15551234562"])
        _ = run(server, "checkAuthenticationCode", ["code": ScriptedAuthServer.code])
        XCTAssertEqual(run(server, "recoverAuthenticationPassword", ["recovery_code": "1"]).string("message"), "PASSWORD_RECOVERY_NA")
        XCTAssertEqual(run(server, "requestAuthenticationPasswordRecovery").string("email_address_pattern"), "a***@example.com")
        XCTAssertEqual(run(server, "recoverAuthenticationPassword", ["recovery_code": "1"]).string("message"), "CODE_INVALID")
        XCTAssertEqual(run(server, "recoverAuthenticationPassword", ["recovery_code": ScriptedAuthServer.recoveryCode]).type, "ok")
        XCTAssertEqual(server.state.type, "authorizationStateReady")

        let signup = ScriptedAuthServer()
        signup.start()
        _ = run(signup, "setAuthenticationPhoneNumber", ["phone_number": "15551234563"])
        _ = run(signup, "checkAuthenticationCode", ["code": ScriptedAuthServer.code])
        XCTAssertEqual(signup.state.type, "authorizationStateWaitRegistration")
        XCTAssertEqual(run(signup, "registerUser", ["first_name": " "]).string("message"), "FIRSTNAME_INVALID")
        XCTAssertEqual(run(signup, "registerUser", ["first_name": "Ann", "last_name": "Lee"]).type, "ok")
        XCTAssertEqual(signup.registered?.first, "Ann")

        let qr = ScriptedAuthServer()
        qr.start()
        XCTAssertEqual(run(qr, "requestQrCodeAuthentication", ["other_user_ids": []]).type, "ok")
        XCTAssertTrue(qr.state.string("link")?.hasPrefix("tg://login?token=") == true)
        qr.approveQr()
        XCTAssertEqual(qr.state.type, "authorizationStateReady")
    }
}

final class QRCodeTests: XCTestCase {
    func testStructure() throws {
        let link = "tg://login?token=AQKLmNHcJ8y0gtRjH1ksdl3k2jdfhjk3h4k5jh6kj7hk8jh9kj0h_-AB"
        let code = try XCTUnwrap(QRCode.encode(link))
        // 77 bytes at medium correction need version 5 (84 data codewords).
        XCTAssertEqual(code.version, 5)
        XCTAssertEqual(code.size, 37)
        // Finder patterns: dark 7×7 rings with a dark 3×3 centre and a light ring between.
        for (ox, oy) in [(0, 0), (code.size - 7, 0), (0, code.size - 7)] {
            XCTAssertTrue(code[ox, oy] && code[ox + 6, oy + 6] && code[ox + 3, oy + 3])
            XCTAssertFalse(code[ox + 1, oy + 1] || code[ox + 5, oy + 1])
        }
        // Timing pattern and the dark module.
        XCTAssertTrue(code[8, 6] && !code[9, 6] && code[10, 6])
        XCTAssertTrue(code[8, code.size - 8])
        XCTAssertNil(QRCode.encode(String(repeating: "x", count: 3000), correction: .high))
    }

    func testReedSolomon() {
        // The generator polynomial of degree 2 is x² + 3x + 2 (roots 1 and α).
        XCTAssertEqual(QRCode.reedSolomonDivisor(2), [3, 2])
        XCTAssertEqual(QRCode.multiply(0x80, 0x02), 0x1D)
        // "HELLO WORLD"'s version 1-M data codewords and their correction codewords (ISO/IEC 18004 annex I).
        let data: [UInt8] = [32, 91, 11, 120, 209, 114, 220, 77, 67, 64, 236, 17, 236, 17, 236, 17]
        XCTAssertEqual(QRCode.reedSolomonRemainder(data, QRCode.reedSolomonDivisor(10)), [196, 35, 39, 119, 235, 215, 231, 226, 93, 23])
    }
}
