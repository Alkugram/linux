@testable import AlkuLoom
import AlkuCore
import Foundation
import TDClient
import XCTest

/// An account on a stand-in Telegram whose helper bot signs, and AlkuGram's stand-in server. Every key is invented.
@MainActor
final class CloudBench {
    static let bot = AlkuGramProof.botId, me: Int64 = 1000
    let telegram = FakeTDServer(), account: Account, folder: URL, settings: LocalSettings
    let key = AlkuGramClientKey(hex: String(repeating: "0b", count: 32))!

    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-\(UUID().uuidString)")
        settings = LocalSettings(url: folder.appendingPathComponent("settings.json"))
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: telegram))
        account.store.apply(TDObject("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": "\(Self.me)"]]))
        user(Self.me, "Me")
        telegram.on("searchPublicChat") { _ in TDObject("chat", ["id": Self.bot, "title": "Helper", "type": ["@type": "chatTypePrivate", "user_id": Self.bot]]) }
        telegram.on("openWebApp") { request in
            TDObject("webAppInfo", ["launch_id": "7", "url": ["@type": "webAppUrl", "url": "https://127.0.0.1/keys/auth#tgWebAppData=query_id%3DA%26user%3D%257B%2522id%2522%253A1000%257D%26hash%3Dab&tgWebAppVersion=9.0", "require_same_origin": false]])
        }
    }
    static let initData = "query_id=A&user=%7B%22id%22%3A1000%7D&hash=ab"

    func user(_ id: Int64, _ name: String, bot: Bool = false) {
        account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": id, "first_name": name, "last_name": "", "type": ["@type": bot ? "userTypeBot" : "userTypeRegular"]] as [String: Any]]))
    }
    func chat(_ id: Int64, _ name: String, bot: Bool = false) {
        user(id, name, bot: bot)
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": name, "type": ["@type": "chatTypePrivate", "user_id": id],
                                                               "permissions": ["@type": "chatPermissions", "can_send_basic_messages": true]] as [String: Any]]))
    }
    func wait(_ what: String = "", _ seconds: Double = 5, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }
}

@MainActor
final class AlkuGramPresenceTests: XCTestCase {
    var time = 1_700_000_000.0
    let bench = CloudBench()

    func presence(_ server: AlkuGramStandIn, isOpen: Bool = true) -> AlkuGramPresence {
        let service = AlkuGramService(standIn: server.port, isOpen: isOpen), proof = AlkuGramProof(bench.account, service), key = bench.key
        let presence = AlkuGramPresence(service: service, settings: bench.settings, file: bench.folder.appendingPathComponent("alkugram/presence.json"), clientKey: { .success(key) }) { await proof.initData() }
        presence.now = { [unowned self] in time }
        return presence
    }
    func registry(_ ids: [Int64]) throws -> AlkuGramStandIn {
        let hashes = ids.compactMap { AlkuGramPresence.hash(of: $0) }
        return try XCTUnwrap(AlkuGramStandIn { request in
            if request.path == "/presence/session" { return .init(200, ["token": "t1", "expires": 7 * 86400]) }
            if request.headers["if-none-match"] == "\"e1\"" { return .init(304) }
            return .init(200, ["v": 3, "h": hashes + ["not a hash"]], headers: ["Etag": "\"e1\""])
        })
    }

    /// Made on the Mac from the C code of the Mac's own registry client (HiddenSpaceArgon2).
    func testTheHashIsTheMacs() {
        XCTAssertEqual(AlkuGramPresence.hash(of: 1000), "3551f1c468cb07a5361d17e177f7552d030d9e9a57017d55ea63640b27cc4f65")
        XCTAssertEqual(AlkuGramPresence.hash(of: 7_777_777_777), "e0c18a4e01e3215aeade239e29bf727ae644f872f173ee79f306427e346add58")
    }

    /// HMAC-SHA256, case 1 of RFC 4231 has another message: this one was made with `openssl dgst`.
    func testSignature() throws {
        let key = try XCTUnwrap(AlkuGramClientKey(hex: String(repeating: "0b", count: 32)))
        XCTAssertEqual(key.signature("GET", "/presence", time: 1_700_000_000), "1700000000.9ec68d4402bd2c714ef199ba4e2afde350ecc78935561abec019b0415c7c6265")
        XCTAssertFalse("\(key) \(String(reflecting: key))".contains("0b"))
        var dumped = ""
        dump(key, to: &dumped)
        XCTAssertFalse(dumped.contains("11"), "a key is never printed")
    }

    func testTheKeysPlace() throws {
        let file = bench.folder.appendingPathComponent("client-key"), hex = String(repeating: "Ab", count: 32)
        func problem(_ environment: [String: String] = [:]) -> AlkuGramClientKey.Problem? { if case let .failure(problem) = AlkuGramClientKey.load(environment: environment, file: file) { return problem }; return nil }
        XCTAssertEqual(problem(), .missing)
        XCTAssertTrue(AlkuGramClientKey.Problem.missing.words.contains("client-key"))
        guard case let .success(brought) = AlkuGramClientKey.load(environment: [:], file: file, builtIn: [UInt8](repeating: 0x0b, count: 32)) else { return XCTFail("the package's key") }
        XCTAssertEqual(brought.signature("GET", "/presence", time: 1_700_000_000), AlkuGramClientKey(hex: String(repeating: "0b", count: 32))?.signature("GET", "/presence", time: 1_700_000_000))
        try SafeFile.write(Data((hex + "\n").utf8), to: file)
        XCTAssertNil(problem())
        chmod(file.path, 0o644)
        XCTAssertEqual(problem(), .unsafe)
        XCTAssertNil(problem(["ALKUGRAM_CLIENT_KEY": hex]))
        XCTAssertEqual(problem(["ALKUGRAM_CLIENT_KEY": "short"]), .malformed)
        try SafeFile.write(Data("zz".utf8), to: file)
        XCTAssertEqual(problem(), .malformed)
    }

    func testRegistersReadsTheListAndMarksPeople() async throws {
        let server = try registry([2001]), presence = presence(server)
        await presence.update()
        XCTAssertEqual(server.requests.map { "\($0.method) \($0.path)" }, ["POST /presence/session", "GET /presence"])
        let session = server.requests[0], list = server.requests[1]
        XCTAssertEqual(session.object["register"] as? Bool, true)
        XCTAssertEqual(session.object["initData"] as? String, CloudBench.initData)
        XCTAssertEqual(Set(session.object.keys), ["register", "initData"])
        XCTAssertEqual(session.headers["x-alk-sig"], bench.key.signature("POST", "/presence/session", time: Int(time)))
        XCTAssertEqual(list.headers["x-alk-sig"], bench.key.signature("GET", "/presence", time: Int(time)))
        XCTAssertEqual(list.headers["authorization"], "Bearer t1")
        // The bot was looked up and its page signed and closed; nothing was written to it.
        XCTAssertEqual(bench.telegram.requests.map(\.type), ["searchPublicChat", "openWebApp", "closeWebApp"])
        for request in bench.telegram.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], []) }
        XCTAssertEqual(bench.telegram.requests[1].string("url"), "http://127.0.0.1:\(server.port)/keys/auth")

        var changes = 0
        presence.onChange = { changes += 1 }
        XCTAssertFalse(presence.uses(2001), "not known before it was hashed")
        XCTAssertFalse(presence.uses(2002))
        await bench.wait("a badge came") { changes > 0 && presence.uses(2001) }
        XCTAssertFalse(presence.uses(2002))
        XCTAssertEqual(server.requests.count, 2, "people are looked up here")

        // Kept for the next launch, for this user's eyes only.
        let file = bench.folder.appendingPathComponent("alkugram/presence.json")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let next = self.presence(server)
        XCTAssertTrue(next.isRegistered)
        await next.update()
        XCTAssertEqual(server.requests.count, 2, "nothing is due")
        time += 4 * 3600
        await next.update()
        XCTAssertEqual(server.requests.count, 3)
        XCTAssertEqual(server.requests[2].headers["if-none-match"], "\"e1\"")
        time += 21 * 3600
        await next.update()
        XCTAssertEqual(server.requests[3].path, "/presence/session", "renewed after a day")
    }

    func testTheSwitches() async throws {
        let server = try registry([2001]), presence = presence(server)
        await presence.update()
        bench.settings.set(AlkuGramSwitch.showAlkuGramPresence.key, false)
        await presence.update(force: true)
        XCTAssertEqual(server.requests[2].object["unregister"] as? Bool, true)
        XCTAssertFalse(presence.isRegistered)
        bench.settings.set(AlkuGramSwitch.showAlkBadges.key, false)
        XCTAssertFalse(presence.uses(2001))
        let count = server.requests.count
        time += 10 * 86400
        await presence.update(force: true)
        XCTAssertEqual(server.requests.count, count, "both off: nothing is asked")
        // Only the badges of others: a token without being registered.
        bench.settings.set(AlkuGramSwitch.showAlkBadges.key, true)
        await presence.update(force: true)
        XCTAssertEqual(Set(server.requests[count].object.keys), ["initData"])
    }

    func testFailures() async throws {
        let server = try XCTUnwrap(AlkuGramStandIn { $0.path == "/presence/session" ? .init(200, ["token": "t", "expires": 7 * 86400]) : .init(401) }), presence = presence(server)
        await presence.update()
        XCTAssertEqual(presence.problem, "HTTP 401")
        await presence.update()
        XCTAssertEqual(server.requests.count, 2, "not again at once")
        time += 3600
        await presence.update()
        XCTAssertEqual(Set(server.requests[2].object.keys), ["initData"], "the token was dropped, a new one is asked for")

        // No key, no signature of Telegram's, or another bot of that name: nothing is sent.
        let quiet = try registry([])
        let service = AlkuGramService(standIn: quiet.port), proof = AlkuGramProof(bench.account, service)
        let keyless = AlkuGramPresence(service: service, settings: bench.settings, file: nil, clientKey: { .failure(.missing) }) { await proof.initData() }
        await keyless.update()
        XCTAssertEqual(keyless.problem, AlkuGramClientKey.Problem.missing.words)
        bench.telegram.on("searchPublicChat") { _ in TDObject("chat", ["id": 5, "type": ["@type": "chatTypePrivate", "user_id": 5]]) }
        let before = bench.telegram.requests("openWebApp").count
        await self.presence(quiet).update()
        XCTAssertTrue(quiet.requests.filter { $0.path == "/presence/session" }.isEmpty)
        XCTAssertEqual(bench.telegram.requests("openWebApp").count, before)
    }

    func testMarks() {
        bench.chat(2001, "Marina"); bench.chat(2002, "Bot", bot: true)
        PeerMarks.usesAlkuGram = { _ in true }
        defer { PeerMarks.usesAlkuGram = { _ in false } }
        let marks = PeerMarks(alku: 2001, bench.account.store)
        XCTAssertEqual(marks.any, "peerStatus:2001:alk")
        XCTAssertEqual(marks.badge, "")
        XCTAssertEqual(marks.width, PeerMarks.alkuWidth)
        XCTAssertEqual(PeerMarks.peer(in: marks.any, bench.account.store)?.alku, true)
        XCTAssertEqual(PeerMarks(alku: 2002, bench.account.store).any, "", "a bot has none")
        XCTAssertEqual(PeerMarks(2001, bench.account.store).any, "", "only where it is asked for")
    }
}
