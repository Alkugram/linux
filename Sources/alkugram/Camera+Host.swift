import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// "Camera" of the attach menu: a photo for the preview before sending. The camera opens with the click on the item and is let
/// go when the photo is taken, the window closes, a call begins or the app is locked. Demo mode and shots have a scripted one.
///   --attach-open camera   opens it   --camera-problem busy|none   demo: it fails
func installCamera(_ app: AppContext, attach: AttachHost, preview: PreviewHost) {
    let system = SystemCaptureDevices(), scripted = ScriptedCapture()
    system.camera = { calls.cameraDevice }
    switch app.option("--camera-problem") {
    case "busy": scripted.cameraProblem = "Device or resource busy"
    case "none": scripted.hasCamera = false
    default: break
    }
    var open: (((String) -> Void)?) -> Void = { _ in }
    var silence: (() -> Void)?
    app.onSilence { silence?() }
    attach.openCamera = { open(nil) }
    attach.takePhoto = { open($0) }
    open = { [unowned app, unowned preview] use in
        let camera = CameraPhoto(devices: app.demo == nil && shot == nil ? system : scripted), strings = app.strings, place = app.pane.destination
        guard let modal = app.modals.open("alkugram.camera", done: { _ in camera.close(); silence = nil }) else { return }
        let view = CameraPhotoView(camera)
        modal.view.media = { element, _ in element.style.image == "cameraPhoto:preview" ? view : nil }
        modal.view.updateNow()
        silence = { [weak modal] in modal?.finish(nil) }
        func show() {
            let taken = camera.phase == .taken
            var text = ""
            switch camera.phase {
            case .missing: text = strings("VoiceChat.Tooltip.NoCameraFound", fallback: "No active and connected camera was found.")
            case let .failed(why): text = strings("AlkuGram.Camera.Failed", fallback: "The camera cannot be used: %@").replacingOccurrences(of: "%@", with: why)
            default: break
            }
            modal.view.runtime.set("text", .string(text))
            modal.view.runtime.set("ready", .bool(taken || camera.phase == .live))
            modal.button = taken ? strings("AlkuGram.Camera.Use", fallback: "Use Photo") : strings("StoryCreationCamera.TakePhoto", fallback: "Take Photo")
            modal.cancel = taken ? strings("AlkuGram.Camera.Retake", fallback: "Take Again") : ""
            LoomTransaction.flush()
        }
        camera.onChange = show
        modal.onPrimary = { [weak modal] in
            guard camera.phase == .taken else { camera.take(); return true }
            guard let path = camera.save() else { app.modals.toast(strings("Error.AnError", fallback: "An error occurred. Please try again later.")); return true }
            modal?.finish(.null)
            // The preview opens after the window is gone, in the chat it was opened from.
            if let use { app.after(0) { use(path) }; return true }
            app.after(0) { if app.pane.destination == place { preview.open([path], asMedia: true) } }
            return true
        }
        modal.onEmit = { name, _ in if name == "again" { camera.open() } }
        camera.open()
        show()
    }
}
