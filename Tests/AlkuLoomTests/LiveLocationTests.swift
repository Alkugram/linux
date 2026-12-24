@testable import AlkuCore
import Foundation
import TDClient
import XCTest
@testable import AlkuLoom

@MainActor
final class LiveLocationTests: XCTestCase {
    private let home = UserPosition(latitude: 59.9386, longitude: 30.3141, accuracy: 20), near = UserPosition(latitude: 59.93861, longitude: 30.3141), far = UserPosition(latitude: 59.9486, longitude: 30.3141)

    private func make(_ path: [UserPosition]) -> (LiveLocations, FakeTDServer, ScriptedLocation, UserLocation) {
        let server = FakeTDServer(), source = ScriptedLocation(path), location = UserLocation(source)
        let account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)"), testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        accounts.append(account)
        return (LiveLocations(account: account, location: location), server, source, location)
    }
    private var accounts: [Account] = []

    private func active(_ ids: [Int], period: Int = 900, age: Int = 0) -> TDObject {
        TDObject("updateActiveLiveLocationMessages", ["messages": ids.map { id -> [String: Any] in
            ["@type": "message", "id": id, "chat_id": 7, "date": Int(Date().timeIntervalSince1970) - age,
             "content": ["@type": "messageLiveLocation", "location": LiveLocations.content(home, seconds: period)["location"]!, "expires_in": max(0, period - age)] as [String: Any]]
        }])
    }

    private func wait(_ seconds: Double = 3, _ done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }

    func testMovesAreWrittenUntilItIsStopped() {
        let (live, server, source, _) = make([home, near, far])
        live.pace = 0.1
        server.on("editMessageLiveLocation", TDObject("message"))
        server.push(active([1]))
        wait { !live.items.isEmpty }
        wait(0.1) { false }
        XCTAssertEqual(source.starts, 0, "a location kept from before is not followed until the user says so")
        XCTAssertFalse(live.isFollowing)
        live.follow()
        wait { server.requests("editMessageLiveLocation").count == 1 }
        source.step() // a meter
        wait(0.2) { false }
        XCTAssertEqual(server.requests("editMessageLiveLocation").count, 1)
        source.step()
        wait { server.requests("editMessageLiveLocation").count == 2 }
        let edit = server.requests("editMessageLiveLocation").last
        XCTAssertEqual(edit?.object("location")?.object("location")?.double("latitude"), far.latitude)
        XCTAssertEqual(edit?.object("location")?.int("live_period"), 900)
        for request in server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], []) }
        var failure: String?
        live.stop(live.items[0]) { failure = $0 }
        wait { !live.isFollowing }
        XCTAssertNil(failure)
        XCTAssertNil(server.requests("editMessageLiveLocation").last?.object("location"))
        XCTAssertFalse(source.isRunning, "nobody needs the place any more")
        XCTAssertEqual(live.items, [])
    }

    func testEditsKeepThePace() {
        let (live, server, source, _) = make([home, far])
        live.pace = 0.4
        server.on("editMessageLiveLocation", TDObject("message"))
        server.push(active([1]))
        wait { !live.items.isEmpty }
        live.follow()
        wait { server.requests("editMessageLiveLocation").count == 1 }
        source.step()
        wait(0.1) { false }
        XCTAssertEqual(server.requests("editMessageLiveLocation").count, 1)
        // Somebody looks: at once.
        server.push(TDObject("updateMessageLiveLocationViewed", ["chat_id": 7, "message_id": 1]))
        wait(0.2) { server.requests("editMessageLiveLocation").count == 2 }
        XCTAssertEqual(server.requests("editMessageLiveLocation").count, 2)
    }

    func testTimeLeft() {
        let (live, server, _, _) = make([home])
        server.push(active([1, 2], period: 900, age: 890))
        wait { !live.items.isEmpty }
        XCTAssertEqual(live.items.count, 2)
        live.now = { Date().addingTimeInterval(20) }
        XCTAssertEqual(live.items, [], "it has run out")
        server.push(active([3], period: LiveLocations.forever, age: 0))
        wait { !live.items.isEmpty }
        XCTAssertNil(live.items[0].until)
        let ended = TDObject("messageLiveLocation", ["location": ["@type": "liveLocation", "live_period": 900] as [String: Any], "expires_in": 0])
        XCTAssertEqual(LiveLocations.left(ended, date: 100, now: 100), 0)
    }

    func testAProblemEndsTheWatch() {
        let (live, _, source, location) = make([])
        source.problem = .denied
        var problems: [LocationProblem] = []
        live.onProblem = { problems.append($0) }
        live.shared()
        wait { !problems.isEmpty }
        XCTAssertEqual(problems, [.denied])
        XCTAssertFalse(live.isFollowing)
        XCTAssertFalse(source.isRunning)
        source.problem = nil
        location.patience = 0.1
        var late: LocationProblem?
        let watch = location.watch { if case let .failure(why) = $0 { late = why } }
        wait { late != nil }
        XCTAssertEqual(late, .unknown)
        watch.cancel()
        XCTAssertEqual(home.distance(to: far), 1112, accuracy: 5)
    }
}
