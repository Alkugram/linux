import AlkuCalls
import AlkuLoom
import Foundation
import LoomUI

/// The devices of calls and recordings, from Settings ▸ General ▸ Calls.
var callDevices: CallDevices!

/// Settings ▸ General ▸ Calls: what it lists, and who uses the choice. The page opens the microphone and the camera for its
/// level and its preview while it is on screen, in real runs only: a shot of a real account opens nothing, and the demo's
/// devices are invented (`--settings calls` in the demo opens the page).
func installCallDevices(_ app: AppContext) {
    let demo = app.demo != nil
    callDevices = CallDevices(settings: app.settings.settings, list: demo ? CallDevices.demo : CallDevices.system)
    callDevices.capture = demo ? ScriptedCapture() : shot == nil ? SystemCaptureDevices() : nil
    callDevices.install(into: settingsLibraries)
    appTheme.icons.drawn["icon.callLevelOn"] = { CallDevices.levelBar($0["accent"], scale) }
    appTheme.icons.drawn["icon.callLevelOff"] = { CallDevices.levelBar($0["grayText"], scale) }
    app.onSilence { callDevices.silence() }
    let prepare = prepareSettingsPage
    prepareSettingsPage = { view in
        prepare?(view)
        let media = view.media
        view.media = { element, changed in callDevices.control(element) ?? media?(element, changed) }
    }
    // Which of the engine's devices are meant is asked when a call begins.
    app.after(0) {
        guard !demo, shot == nil else { return }
        callDevices.refresh()
        guard let engine = callEngine else { return }
        let chosen = { () -> (input: String, output: String, camera: String?) in
            let camera = callDevices.engineId(.camera, in: engine)
            return (callDevices.engineId(.input, in: engine), callDevices.engineId(.output, in: engine), camera.isEmpty ? nil : camera)
        }
        calls.chosenDevices = chosen
        groupCallUI?.controller.chosenDevices = chosen
        callDevices.onChoose = { kind in
            let now = chosen()
            switch kind {
            case .input: calls.setDevices(input: now.input); groupCallUI?.controller.setDevices(input: now.input)
            case .output: calls.setDevices(output: now.output); groupCallUI?.controller.setDevices(output: now.output)
            case .camera: calls.setDevices(camera: now.camera ?? ""); groupCallUI?.controller.setDevices(camera: now.camera ?? "")
            }
        }
    }
}

/// A device picked in a call's own menu or settings, by the engine's id: the next calls use it as well.
func chooseCallDevice(_ kind: CallDevices.Kind, _ id: String) {
    guard let engine = callEngine else { return }
    callDevices.choose(kind, engineId: id, in: engine)
}
