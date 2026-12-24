@testable import AlkuDesktop
import XCTest

final class MediaControlsTests: XCTestCase {
    /// Over a real session bus (run under dbus-run-session; skipped without one).
    func testTheDesktopSeesAndDrivesThePlayer() throws {
        guard ProcessInfo.processInfo.environment["DBUS_SESSION_BUS_ADDRESS"] != nil, case let .success(bus) = DBusConnection.session() else { throw XCTSkip("no session bus") }
        let controls = MediaControls(bus: bus)
        var commands: [MediaControls.Command] = [], place = 12.0, signals: [(String, DBusValue)] = []
        controls.position = { place }
        controls.onCommand = { commands.append($0) }
        bus.subscribe(sender: nil, path: MediaControls.path, interface: "org.freedesktop.DBus.Properties", signal: "PropertiesChanged") { signals.append(($0, $1)) }
        bus.subscribe(sender: nil, path: MediaControls.path, interface: MediaControls.player, signal: "Seeked") { signals.append(($0, $1)) }
        XCTAssertNil(controls.busName, "no player without a track")

        let track = MediaControls.Track(id: "-1001:7", title: "Song", artist: "Band", duration: 60, art: "/tmp/a b.jpg")
        controls.update(.init(track: track, isPlaying: true, canNext: true))
        XCTAssertEqual(controls.busName, MediaControls.name)

        func call(_ method: String, _ arguments: [DBusValue] = [], interface: String = MediaControls.player) -> DBusValue? {
            var answer: Result<DBusValue, DBusError>?
            bus.call(MediaControls.name, path: MediaControls.path, interface: interface, method: method, arguments: .tuple(arguments)) { answer = $0 }
            runGLibLoop(for: 3) { answer != nil }
            if case let .success(value)? = answer { return value }
            XCTFail("\(method): \(String(describing: answer))")
            return nil
        }
        let all = call("GetAll", [.string(MediaControls.player)], interface: "org.freedesktop.DBus.Properties")?.description ?? ""
        for part in ["\"PlaybackStatus\": \"Playing\"", "\"xesam:title\": \"Song\"", "\"xesam:artist\": [\"Band\"]", "\"mpris:length\": int64 60000000", "file:///tmp/a%20b.jpg",
                     "objectpath \"/org/alkugram/track/m1001_7\"", "\"Position\": int64 12000000", "\"CanGoNext\": true", "\"CanGoPrevious\": false"] {
            XCTAssertTrue(all.contains(part), "\(part) in \(all)")
        }
        XCTAssertTrue(call("GetAll", [.string(MediaControls.root)], interface: "org.freedesktop.DBus.Properties")?.description.contains("org.alkugram.AlkuGram") == true)

        _ = call("PlayPause"); _ = call("Play"); _ = call("Next"); _ = call("Previous")
        _ = call("Seek", [.int64(5_000_000)])
        _ = call("Seek", [.int64(-50_000_000)])
        _ = call("SetPosition", [.objectPath("/org/alkugram/track/m1001_7"), .int64(30_000_000)])
        _ = call("SetPosition", [.objectPath("/another"), .int64(1)])
        _ = call("Set", [.string(MediaControls.player), .string("Volume"), .variant(.double(0.5))], interface: "org.freedesktop.DBus.Properties")
        XCTAssertEqual(commands, [.playPause, .next, .seek(17), .seek(0), .seek(30), .volume(0.5)], "what cannot be done is not asked for")

        signals = []
        place = 40
        controls.update(.init(track: track, isPlaying: false, canNext: true))
        runGLibLoop(for: 3) { signals.count == 2 }
        XCTAssertEqual(signals.map(\.0), ["PropertiesChanged", "Seeked"])
        XCTAssertTrue(signals.first?.1.description.contains("\"PlaybackStatus\": \"Paused\"") == true)
        XCTAssertFalse(signals.first?.1.description.contains("Metadata") == true, "only what changed")

        controls.update(.init())
        XCTAssertNil(controls.busName)
        runGLibLoop(for: 0.2)
        guard case .failure = bus.callSync(MediaControls.name, path: MediaControls.path, interface: "org.freedesktop.DBus.Peer", method: "Ping") else { return XCTFail("the name is given back") }
    }
}
