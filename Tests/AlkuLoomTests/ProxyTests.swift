import AlkuCore
@testable import AlkuLoom
import LoomCore
import LoomUI
import TDClient
import XCTest

final class ProxyTests: XCTestCase {
    private let secret = "000102030405060708090a0b0c0d0e0f"

    func testLinks() {
        let mtp = ProxyServer(link: "https://t.me/proxy?server=a.example.org&port=443&secret=dd" + secret)
        XCTAssertEqual(mtp?.kind, .mtp)
        XCTAssertEqual(mtp?.link, "https://t.me/proxy?server=a.example.org&port=443&secret=dd" + secret)
        let socks = ProxyServer(link: "tg://socks?server=10.0.0.1&port=1080&user=me&pass=a%26b")
        XCTAssertEqual(socks?.password, "a&b")
        XCTAssertEqual(socks?.link, "https://t.me/socks?server=10.0.0.1&port=1080&user=me&pass=a%26b")
        XCTAssertEqual(socks.flatMap { ProxyServer(link: $0.link) }, socks)
        for wrong in ["https://t.me/durov", "https://t.me/proxy?server=a&port=443", "https://t.me/proxy?server=a&port=99999&secret=" + secret,
                      "https://evil.example/proxy?server=a&port=1&secret=" + secret, ""] {
            XCTAssertNil(ProxyServer(link: wrong), wrong)
        }
    }

    func testWebProxies() {
        let root = ProxyServer(link: "https://t.me/webproxy?server=Relay.Example.com&secret=" + secret)
        XCTAssertEqual(root?.kind, .web)
        XCTAssertEqual(root?.link, "https://t.me/webproxy?server=relay.example.com&secret=" + secret)
        let folder = ProxyServer(link: "tg://webproxy?server=relay.example.com%2Fa%2Fb_c&secret=cAABAgMEBQYHCAkKCwwNDg8")
        XCTAssertEqual(folder?.path, "a/b_c")
        XCTAssertEqual(folder?.secret, secret)
        XCTAssertEqual(folder?.link, "https://t.me/webproxy?server=relay.example.com%2Fa%2Fb_c&secret=cAABAgMEBQYHCAkKCwwNDg8")
        for td in [root?.td, folder?.td] { XCTAssertEqual(TDSchema.shared?.problems(TDObject("addProxy", ["proxy": td ?? [:], "enable": true, "comment": ""])) ?? [], []) }
        // A folder's secret must carry its mark.
        XCTAssertNil(ProxyServer(link: "https://t.me/webproxy?server=relay.example.com/a&secret=" + secret))
        for wrong in ["localhost", "10.0.0.1", "a..b", "-a.com", "a.com:80", "https://a.com", "a.com//x", "a.com/-x", "a.com/x y", "user@a.com", ""] {
            XCTAssertNil(ProxyServer.webAddress(wrong), wrong)
        }
        XCTAssertEqual(ProxyServer.webAddress(" A.com/x/ ")?.path, "x")
    }

    func testSecrets() {
        XCTAssertEqual(ProxyServer.secretHex(secret.uppercased()), secret)
        XCTAssertEqual(ProxyServer.secretHex("AAECAwQFBgcICQoLDA0ODw=="), secret)
        XCTAssertEqual(ProxyServer.secretHex("7gABAgMEBQYHCAkKCwwNDg9hLmV4YW1wbGU")?.hasPrefix("ee" + secret), true)
        for wrong in ["", "zz", "0011", "aa" + secret, "ee" + secret] { XCTAssertNil(ProxyServer.secretHex(wrong), wrong) }
    }

    /// The list, its changes and that TDLib understands every request.
    func testList() {
        let server = FakeTDServer(), demo = DemoSecurity(server)
        let account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        let proxy = ProxyLibrary(account: account), libraries = Screens.declarations(["proxy", "ui", "navigate"])
        proxy.install(into: libraries)
        func settle() { for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        proxy.load(checking: true)
        settle()
        XCTAssertEqual(proxy.servers.map(\.id), [1, 2, 3])
        XCTAssertEqual(proxy.active?.id, 1)
        guard case let .list(rows) = proxy.serversList(), case let .record(first) = rows[0], case let .record(third) = rows[2] else { return XCTFail() }
        XCTAssertEqual(first["availability"], .string("available"))
        XCTAssertEqual(third["availability"], .string("unavailable"))
        proxy.add(ProxyServer(link: "https://t.me/proxy?server=new.example.org&port=443&secret=" + secret)!)
        settle()
        XCTAssertEqual(proxy.active?.host, "new.example.org")
        XCTAssertEqual(demo.proxies.count, 4)
        proxy.apply(TDObject("updateConnectionState", ["state": ["@type": "connectionStateReady"]]))
        XCTAssertTrue(proxy.isOnline)
        for request in server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [], request.type) }
    }
}
