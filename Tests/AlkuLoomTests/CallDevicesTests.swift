import AlkuCalls
@testable import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import XCTest

final class CallDevicesTests: SecurityTestCase {
    private final class Engine: CallEngine {
        var versions = ["13.0.0"], maxLayer = 92
        func start(_ config: CallConfig, camera: CallCamera?, onEvent: @escaping (CallEngineEvent) -> Void) -> CallMedia? { nil }
        func openCamera(_ device: String?, onFailure: @escaping () -> Void) -> CallCamera? { nil }
        func devices(input: Bool) -> [CallDevice] {
            [CallDevice(id: "#1", name: "Built-in Audio Analog Stereo"), CallDevice(id: "#2", name: "WH-1000XM5"), CallDevice(id: "#3", name: String(repeating: "x", count: 127))]
        }
        func cameras() -> [CallDevice] { [CallDevice(id: "usb-1", name: "Integrated Camera")] }
    }

    private func devices(_ capture: CaptureDevices?, _ found: @escaping () -> CallDevices.Found = CallDevices.demo) -> CallDevices {
        let devices = CallDevices(settings: settings.settings, list: found)
        devices.capture = capture
        devices.install(into: libraries)
        return devices
    }

    func testThePageListsAndKeepsTheChoice() async throws {
        let devices = devices(nil)
        let view = try page("calls.settings")
        await settle("the devices are listed") { devices.found != nil }
        await settle()
        XCTAssertNotNil(view.element(id: "camera"))
        view.handle("inputPicked", [.string("headset")])
        XCTAssertEqual(devices.chosen(.input), "headset")
        XCTAssertEqual(LocalSettings(url: settings.settings.url).string("calls.input"), "headset", "kept on this device")
        let engine = Engine()
        XCTAssertEqual(devices.engineId(.input, in: engine), "#2")
        XCTAssertEqual(devices.engineId(.output, in: engine), "", "the system's")
        devices.choose(.camera, engineId: "usb-1", in: engine)
        XCTAssertEqual(devices.active(.camera), "camera")
        XCTAssertEqual(devices.engineId(.camera, in: engine), "usb-1")
        devices.choose(.input, engineId: "", in: engine)
        XCTAssertEqual(devices.chosen(.input), "")
        XCTAssertEqual(server.requests.count, 0)
    }

    func testAMissingDeviceFallsBackAndWaits() async {
        var there = true
        let long = String(repeating: "x", count: 200)
        let devices = devices(nil) { [.input: there ? [.init(id: "usb", title: long)] : [.init(id: "other", title: "Other")]] }
        devices.refresh()
        await settle("listed") { devices.found != nil }
        devices.choose(.input, "usb")
        XCTAssertEqual(devices.engineId(.input, in: Engine()), "#3", "WebRTC cuts long names")
        there = false
        devices.refresh()
        await settle("unplugged") { devices.found?[.input]?.first?.id == "other" }
        XCTAssertEqual(devices.active(.input), "")
        XCTAssertEqual(devices.engineId(.input, in: Engine()), "")
        XCTAssertEqual(devices.chosen(.input), "usb", "it comes back with the device")
    }

    /// The microphone and the camera are open only while the page is on screen, and never without `capture`.
    func testThePageLetsGoOfTheDevices() async throws {
        let capture = ScriptedCapture()
        let devices = devices(capture)
        let window = LoomCoreWindow()
        window.contentView = LoomCoreView(frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        XCTAssertEqual(capture.opens, 0)
        func open() async throws -> LoomView {
            let view = try makeView("calls.settings", libraries)
            view.media = { element, _ in devices.control(element) }
            window.contentView?.addSubview(view)
            view.handle("appear")
            view.layoutSubtreeIfNeeded()
            await settle("both are open") { capture.openMicrophones == 1 && capture.openCameras == 1 }
            return view
        }
        var view: LoomView? = try await open()
        await settle("a level") { (view?.runtime.value(of: "level")?.asInt ?? 0) > 0 }
        devices.silence()
        XCTAssertEqual([capture.openMicrophones, capture.openCameras], [0, 0], "a call or the lock")
        view?.removeFromSuperview()
        view = nil
        view = try await open()
        view?.handle("inputPicked", [.string("headset")])
        await settle("another microphone") { capture.openMicrophones == 1 }
        view?.removeFromSuperview()
        view = nil
        await settle("closed") { capture.openMicrophones == 0 && capture.openCameras == 0 }
    }
}
