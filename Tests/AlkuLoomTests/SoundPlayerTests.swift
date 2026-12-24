@testable import AlkuLoom
import Foundation
import Glibc
import XCTest

final class SoundPlayerTests: XCTestCase {
    /// A sound server that takes the connection and never answers, as one does whose sound card has stalled. The window's
    /// thread asks for the position and closes the player; neither may wait for the server.
    func testAHangingSoundServerHoldsUpNobody() throws {
        let path = NSTemporaryDirectory() + "pulse-\(getpid())"
        unlink(path)
        let server = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        defer { close(server); unlink(path) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(server, 4), 0)
        let before = ProcessInfo.processInfo.environment["PULSE_SERVER"]
        setenv("PULSE_SERVER", "unix:" + path, 1)
        defer { if let before { setenv("PULSE_SERVER", before, 1) } else { unsetenv("PULSE_SERVER") } }

        let file = try XCTUnwrap(TonePlayer.bundled("sent", "mp3")?.path)
        var player = SoundPlayer(path: file)
        XCTAssertNotNil(player)
        player?.play()
        // Its thread is in the connection now.
        var waiting = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
        XCTAssertEqual(poll(&waiting, 1, 5000), 1, "the player did not connect")
        let start = Date()
        XCTAssertEqual(player?.position, 0)
        player = nil
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }

    /// Without a server the clock runs, and closing in the middle or after the end is fine.
    func testManyPlayersOpenAndClose() throws {
        let file = try XCTUnwrap(TonePlayer.bundled("sent", "mp3")?.path)
        for i in 0 ..< 40 {
            let player = try XCTUnwrap(SoundPlayer(path: file))
            player.play()
            if i % 4 == 0 { usleep(20_000); player.seek(0); XCTAssertGreaterThanOrEqual(player.position, 0) }
        }
    }
}
