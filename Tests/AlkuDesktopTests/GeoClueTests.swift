import AlkuCore
@testable import AlkuDesktop
import Foundation
import XCTest

/// GeoClue over a real session bus, against FakeGeoClue (skipped without one).
final class GeoClueTests: XCTestCase {
    private func bus() throws -> DBusConnection {
        guard ProcessInfo.processInfo.environment["DBUS_SESSION_BUS_ADDRESS"] != nil, case let .success(bus) = DBusConnection.session() else { throw XCTSkip("no session bus") }
        return bus
    }

    func testPositionsComeAndStop() throws {
        let server = FakeGeoClue(bus: try bus()), bus = try bus(), source = GeoClue(bus: { bus })
        guard server.start() else { throw XCTSkip("GeoClue already runs") }
        defer { server.stop() }
        var places: [UserPosition] = [], problems: [LocationProblem] = []
        source.onPosition = { places.append($0) }
        source.onProblem = { problems.append($0) }
        runGLibLoop(for: 0.1)
        XCTAssertEqual(server.calls, [], "nothing is asked before it is started")
        source.start()
        runGLibLoop(for: 5) { server.calls.contains("Start") }
        XCTAssertEqual(server.settings, ["DesktopId": "\"org.alkugram.AlkuGram\"", "RequestedAccuracyLevel": "uint32 8", "DistanceThreshold": "uint32 5"])
        server.move(latitude: 59.95, longitude: 30.31)
        runGLibLoop(for: 5) { !places.isEmpty }
        server.move(latitude: 59.96, longitude: 30.32, accuracy: 7, heading: 0)
        runGLibLoop(for: 5) { places.count > 1 }
        XCTAssertEqual(places, [UserPosition(latitude: 59.95, longitude: 30.31, accuracy: 20), UserPosition(latitude: 59.96, longitude: 30.32, accuracy: 7, heading: 360)])
        source.stop()
        runGLibLoop(for: 5) { server.calls.contains("Stop") }
        server.move(latitude: 1, longitude: 1)
        runGLibLoop(for: 0.2)
        XCTAssertEqual(places.count, 2)
        XCTAssertEqual(problems, [])
    }

    func testProblemsAreNamed() throws {
        let bus = try bus(), server = FakeGeoClue(bus: try self.bus()), source = GeoClue(bus: { bus })
        var problems: [LocationProblem] = []
        source.onProblem = { problems.append($0) }
        source.start()
        runGLibLoop(for: 5) { !problems.isEmpty }
        XCTAssertEqual(problems, [.absent])
        guard server.start() else { throw XCTSkip("GeoClue already runs") }
        defer { server.stop() }
        server.allows = false
        source.start()
        runGLibLoop(for: 5) { problems.count > 1 }
        XCTAssertEqual(problems, [.absent, .denied])
        let none = GeoClue(bus: { nil })
        none.onProblem = { problems.append($0) }
        none.start()
        runGLibLoop(for: 1) { problems.count > 2 }
        XCTAssertEqual(problems.last, .absent)
        XCTAssertEqual(GeoClue.problem(DBusError(message: "x", name: "org.freedesktop.DBus.Error.Spawn.ExecFailed")), .absent)
    }
}
