import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// The camera window without its shutter, for a mini app that asks to scan a QR code (WebAppSession.scan). It lets the camera
/// go like the attach menu's: when it closes, when a call begins and when the app is locked.
///   demo mode: --webapp-code <text>   the scripted camera looks at a QR code with that text
@MainActor
func installQRScanner(_ app: AppContext, apps: WebApps) {
    let system = SystemCaptureDevices(), scripted = ScriptedCapture()
    system.camera = { calls.cameraDevice }
    if let text = app.option("--webapp-code") { scripted.code = QRCode.encode(text) }
    var open: Modal?
    app.onSilence { open?.finish(nil) }
    apps.scanCode = { [unowned app] found in
        guard open == nil else { return }
        let camera = CameraPhoto(devices: app.demo == nil && shot == nil ? system : scripted), strings = app.strings
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var scanner: QRScanner?
            guard let modal = app.modals.open("alkugram.camera", done: { _ in MainActor.assumeIsolated { scanner?.stop() }; camera.close(); open = nil; done.resume() }) else { done.resume(); return }
            open = modal
            let view = CameraPhotoView(camera)
            modal.view.media = { element, _ in element.style.image == "cameraPhoto:preview" ? view : nil }
            modal.title = strings("AlkuGram.Bot.App.ScanTitle", fallback: "Scan a QR Code")
            modal.button = ""
            modal.view.updateNow()
            func show() {
                var text = ""
                switch camera.phase {
                case .missing: text = strings("VoiceChat.Tooltip.NoCameraFound", fallback: "No active and connected camera was found.")
                case let .failed(why): text = strings("AlkuGram.Camera.Failed", fallback: "The camera cannot be used: %@").replacingOccurrences(of: "%@", with: why)
                default: break
                }
                modal.view.runtime.set("text", .string(text))
                LoomTransaction.flush()
            }
            camera.onChange = show
            camera.open()
            scanner = QRScanner(camera) { text in print("alkugram: mini app: a QR code was read"); found(text) }
            show()
        }
    }
    // Settings ▸ Devices ▸ Link Another Device.
    app.settings.scanLink = { [weak settings = app.settings] in
        Task { @MainActor in
            var found: String?
            await apps.scanCode?({ text in
                guard found == nil, SettingsLibrary.isLoginLink(text) else { return }
                found = text
                open?.finish(nil)
            })
            if let found { _ = settings?.scanned(found) }
        }
    }
    apps.stopScan = { open?.finish(nil) }
}
