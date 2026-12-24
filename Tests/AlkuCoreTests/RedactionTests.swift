@testable import TDClient
import XCTest

/// Secrets never show in what is printed about requests, but TDLib still gets them.
final class RedactionTests: XCTestCase {
    private let secret = "hunter2-Пароль"

    private var requests: [TDObject] {
        [
            TDObject("setPassword", ["old_password": secret, "new_password": secret, "new_hint": secret, "set_recovery_email_address": true,
                                     "new_recovery_email_address": secret]),
            TDObject("checkAuthenticationPassword", ["password": secret]),
            TDObject("checkAuthenticationCode", ["code": secret]),
            TDObject("recoverPassword", ["recovery_code": secret, "new_password": secret, "new_hint": ""]),
            TDObject("addProxy", ["enable": true, "comment": "", "proxy": ["@type": "proxy", "server": "example.org", "port": 1080,
                                  "type": ["@type": "proxyTypeSocks5", "username": secret, "password": secret]]]),
            TDObject("editProxy", ["proxy_id": 1, "enable": true, "comment": "", "proxy": ["@type": "proxy", "server": "example.org", "port": 443,
                                   "type": ["@type": "proxyTypeMtproto", "secret": secret]]]),
            TDObject("addedProxies", ["proxies": [["@type": "addedProxy", "proxy": ["@type": "proxy", "type": ["@type": "proxyTypeMtproto", "secret": secret]]]]]),
            TDObject("setTdlibParameters", ["database_encryption_key": secret, "api_hash": secret]),
            TDObject("transferChatOwnership", ["chat_id": 1, "user_id": 2, "password": secret]),
            TDObject("setDatabaseEncryptionKey", ["new_encryption_key": secret]),
            TDObject("confirmQrCodeAuthentication", ["link": secret]),
            TDObject("checkLoginEmailAddressCode", ["code": ["@type": "emailAddressAuthenticationCode", "code": secret]]),
            TDObject("rtmpUrl", ["url": "rtmps://example.org/s/", "stream_key": secret]),
            TDObject("setLoginEmailAddress", ["new_login_email_address": secret]),
        ]
    }

    func testPrintedRequestsHideSecrets() {
        let server = FakeTDServer(), client = TDClient(fake: server)
        var log = ""
        server.onRequest = { print($0, to: &log) }
        for request in requests { client.send(request) }
        var dumped = ""
        dump(server.requests, to: &dumped)
        for text in [log, dumped, "\(server.requests)", String(describing: server.requests), String(reflecting: server.requests)] {
            XCTAssertFalse(text.contains("hunter2"), "a secret was printed")
            XCTAssertTrue(text.contains("setPassword"))
        }
        XCTAssertTrue(log.contains("example.org"), "what is not secret stays")
        // The server itself got them.
        XCTAssertEqual(server.requests("setPassword").first?.string("new_password"), secret)
        XCTAssertTrue(requests[0].json().contains("hunter2"))
    }

    func testSchemaProblemsHideSecrets() {
        let schema = TDSchema("""
        proxyTypeMtproto secret:string = ProxyType;
        setPassword old_password:string new_password:string = PasswordState;
        addProxy type:ProxyType = AddedProxy;
        """)
        let wrong = [TDObject("setPassword", ["old_password": [secret], "new_password": ["text": secret]]),
                     TDObject("addProxy", ["type": [["@type": "proxyTypeMtproto", "secret": secret]]])]
        for request in wrong {
            let problems = schema.problems(request)
            XCTAssertFalse(problems.isEmpty)
            XCTAssertFalse("\(problems)".contains("hunter2"), "a secret was printed")
        }
    }

    func testErrorsKeepTheirCode() {
        XCTAssertEqual(TDObject("error", ["code": 400, "message": "PASSWORD_HASH_INVALID"]).redacted.int("code"), 400)
        XCTAssertEqual(TDObject("recoverPassword", ["new_hint": ""]).redacted.string("new_hint"), "")
    }

    func testSignedAddressesOfBotsAreHidden() {
        let info = TDObject("webAppInfo", ["launch_id": "1", "url": ["@type": "webAppUrl", "url": "https://a.example/#tgWebAppData=signed", "require_same_origin": false]])
        XCTAssertFalse("\(info)".contains("signed"))
        XCTAssertFalse("\(TDObject("httpUrl", ["url": "https://a.example/?hash=signed"]))".contains("signed"))
        XCTAssertTrue("\(TDObject("inlineKeyboardButtonTypeUrl", ["url": "https://a.example/"]))".contains("a.example"))
    }
}
