import AlkuGramBase
import Foundation
import PlatformServices
import XCTest
@testable import AlkuGramServices

final class AlkuGramPresenceTests: ServiceTestCase {
    private var proofs: [Int64] = []
    private let person: Int64 = 100_001, hash = "e2e79e3444b7a1d1d0960ef453cb28e224012429 2e6f010f29d725dcafa2ac90".replacingOccurrences(of: " ", with: "")
    private var file: URL { folder.appendingPathComponent("presence.json") }

    private func presence(_ service: AlkuGramService? = nil, key: String? = String(format: "%064d", 7)) -> AlkuGramPresence {
        AlkuGramPresence(service: service ?? AlkuGramService(standIn: StandInNetwork()), store: store, file: file,
            key: { key.flatMap(AlkuGramServiceKey.init).map(Result.success) ?? .failure(.absent) }, now: { [unowned self] in time })
    }

    private func account(_ id: Int64, proves: Bool = true) -> AlkuGramAccount {
        AlkuGramAccount(id: id) { [unowned self] parameter, completion in
            XCTAssertNil(parameter)
            proofs.append(id)
            completion(proves ? "proof-\(id)" : nil)
        }
    }

    private func serve(token: String = "pass", list: [String]? = nil) {
        let list = list ?? [hash, "not a hash"]
        StandInServer.start { asked in
            if asked.path == "/presence/session" { return (200, [:], Self.json(["token": token, "expires": 7 * 86400])) }
            if asked.headers["If-None-Match"] == "tag" { return (304, [:], Data()) }
            return asked.headers["Authorization"] == "Bearer pass" ? (200, ["Etag": "tag"], Self.json(["h": list])) : (401, [:], Data())
        }
    }

    func testTheHashIsTheRegistrys() {
        XCTAssertEqual(AlkuGramPresence.hash(of: person), hash)
        XCTAssertTrue(AlkuGramPresence.isHash(hash))
        XCTAssertFalse(AlkuGramPresence.isHash(hash.uppercased()))
    }

    func testAnAccountIsRegisteredDailyAndThePeopleAreFoundHere() throws {
        serve()
        let presence = presence()
        presence.setAccounts([account(1), account(2)])
        wait(for: { StandInServer.requests.count == 3 }); settle()
        XCTAssertEqual(StandInServer.requests.map(\.path), ["/presence/session", "/presence/session", "/presence"])
        XCTAssertEqual(StandInServer.requests[0].body["initData"] as? String, "proof-1")
        XCTAssertEqual(StandInServer.requests[0].body["register"] as? Bool, true)
        XCTAssertEqual(StandInServer.requests[0].headers["X-Alk-Sig"], "1767000000.dbce130fffcfd892dcd0fbf57e9a7e987a752c2378f9c7d3cf8b97c1f3b20d69")
        XCTAssertFalse(presence.uses(person))
        wait(for: { presence.uses(self.person) })
        XCTAssertFalse(presence.uses(3))
        XCTAssertNil(presence.problem)
        presence.update(); settle()
        XCTAssertEqual(StandInServer.requests.count, 3)
        time += 3 * 3600 + 1
        presence.update(); wait(for: { StandInServer.requests.count == 4 }); settle()
        XCTAssertEqual(StandInServer.requests[3].headers["If-None-Match"], "tag")
        XCTAssertTrue(presence.uses(person))
        time += 24 * 3600
        presence.update(); wait(for: { StandInServer.requests.count == 7 })
        #if !os(Windows)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        #endif
        let next = self.presence()
        _ = next.uses(person)
        wait(for: { next.uses(self.person) })
    }

    func testTurningItOffTakesTheAccountOut() {
        serve()
        let presence = presence()
        presence.setAccounts([account(1)])
        wait(for: { StandInServer.requests.count == 2 }); settle()
        store.update { $0.showAlkuGramPresence = false }
        wait(for: { StandInServer.requests.count == 4 }); settle()
        XCTAssertEqual(StandInServer.requests[2].body["unregister"] as? Bool, true)
        store.update { $0.showAlkBadges = false }; settle()
        XCTAssertEqual(StandInServer.requests.count, 4)
        XCTAssertFalse(presence.uses(person))
    }

    func testReadingTheListNeedsOnlyAPass() {
        store.update { $0.showAlkuGramPresence = false }
        serve()
        let presence = presence()
        presence.setAccounts([account(1), account(2)])
        wait(for: { StandInServer.requests.count == 2 })
        XCTAssertEqual(StandInServer.requests[0].body.keys.sorted(), ["initData"])
        XCTAssertEqual(proofs, [1])
    }

    func testNobodyIsAskedWithoutAKeyOrInAShutRun() {
        serve()
        let keyless = presence(key: nil), shut = presence(AlkuGramService(network: { StandInNetwork() }))
        for presence in [keyless, shut] { presence.setAccounts([account(1)]); presence.update(force: true); settle() }
        XCTAssertTrue(StandInServer.requests.isEmpty && proofs.isEmpty)
        XCTAssertEqual(keyless.problem, AlkuGramServiceKey.Problem.absent.words)
        XCTAssertFalse(PlatformFiles.exists(file))
    }

    func testARefusedPassAndAMissingProof() {
        serve(token: "stale")
        let presence = presence()
        presence.setAccounts([account(1)])
        wait(for: { StandInServer.requests.count == 2 }); settle()
        XCTAssertEqual(presence.problem, "HTTP 401")
        presence.update(); settle()
        XCTAssertEqual(StandInServer.requests.count, 2)
        time += 15 * 60 + 1
        serve()
        presence.update(); wait(for: { StandInServer.requests.count == 2 }); settle()
        XCTAssertNil(presence.problem)
        let unproven = AlkuGramPresence(service: AlkuGramService(standIn: StandInNetwork()), store: store, file: nil, key: { AlkuGramServiceKey(String(format: "%064d", 7)).map(Result.success) ?? .failure(.absent) })
        serve()
        unproven.setAccounts([account(9, proves: false)]); settle()
        XCTAssertTrue(StandInServer.requests.isEmpty)
        XCTAssertNotNil(unproven.problem)
    }
}
