@testable import AlkuLoom
import Foundation
import XCTest

/// The attach menu's photo from the camera, with a scripted camera: nothing real is opened.
final class CameraPhotoTests: XCTestCase {
    private func wait(_ camera: CameraPhoto, for phase: CameraPhoto.Phase) {
        let end = Date().addingTimeInterval(5)
        while camera.phase != phase || camera.picture(after: -1) == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(camera.phase, phase)
    }

    func testAPhotoIsTakenAndTheCameraLetGo() throws {
        let device = ScriptedCapture(), camera = CameraPhoto(devices: device)
        XCTAssertEqual(device.opens, 0, "nothing opens before it is asked for")
        camera.open()
        camera.take()
        XCTAssertNotEqual(camera.phase, .taken, "there is no picture yet")
        wait(camera, for: .live)
        XCTAssertNil(camera.save())
        camera.take()
        XCTAssertEqual(camera.phase, .taken)
        XCTAssertEqual(device.openCameras, 0)
        let path = try XCTUnwrap(camera.save()), file = try XCTUnwrap(OutgoingFile(path: path))
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual([file.width, file.height], [640, 480])
        XCTAssertEqual(file.kind, .photo)
        camera.open()
        wait(camera, for: .live)
        camera.close()
        XCTAssertEqual([device.opens, device.openCameras], [2, 0])
    }

    func testNoCameraAndABusyOne() {
        let device = ScriptedCapture(), camera = CameraPhoto(devices: device)
        device.hasCamera = false
        camera.open()
        XCTAssertEqual(camera.phase, .missing)
        device.hasCamera = true
        device.cameraProblem = "busy"
        camera.open()
        let end = Date().addingTimeInterval(5)
        while camera.phase == .opening, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(camera.phase, .failed("busy"))
        XCTAssertEqual(device.openCameras, 0)
    }
}
