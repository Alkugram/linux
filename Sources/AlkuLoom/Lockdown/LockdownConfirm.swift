import Foundation
import LoomCore
import LoomUI

/// The sheet that asks under Lockdown Mode (alerts.lockdown_confirm.loom): what will happen, and a slider that has to be drawn to
/// its end. The Mac's sheet falls to dust afterwards; this one just closes.
extension ModalHost {
    public func confirmLockdown(title: String, text: String, action: String, warning: Bool = true, done: @escaping (Bool) -> Void) {
        var slider: LoomView?
        // The text's height at 330 points: the document gives it at most 150 and scrolls.
        let font = LoomShapedFont.systemFont(ofSize: 13)
        let lines = text.components(separatedBy: "\n").reduce(0) { $0 + max(1, Int((ChatPaneLibrary.width($1, font) / 315).rounded(.up))) }
        let modal = open("alerts.lockdown_confirm", title: "", state: ["title": .string(title), "information": .string(text), "informationHeight": .int(lines * 17), "hasWarning": .bool(warning)],
                         libraries: ["lockdownConfirm"], implement: { libraries in
            libraries.implementAction("lockdownConfirm.dissolve") { [weak self] args, call in
                call.reply()
                guard let event = args.first?.asString, let view = self?.top?.view else { return }
                DispatchQueue.main.async { view.handle(event) }
            }
            libraries.implementAction("lockdownConfirm.press") { _, call in
                call.reply()
                slider?.handle("press")
            }
        }) { done($0?.isTruthy == true) }
        guard let modal, let view = part("alkugram.lockdown.slider", libraries: [], implement: { _ in }) else { return }
        view.backgroundToken = "clear"
        slider = view
        view.runtime.set("label", .string(action))
        view.onEmit = { [weak modal] name, _ in if name == "confirmed" { modal?.view.handle("confirmed") } }
        let control = EmbeddedView(view)
        modal.view.media = { element, _ in element.style.image == "lockdownConfirm:slider" ? control : nil }
        // The arrow keys move it, Return confirms at its end (`meta returnKey`).
        modal.onKey = { [weak view] key in
            guard key == 123 || key == 124 else { return false }
            view?.handle("step", [.int(key == 124 ? 1 : -1)])
            return true
        }
    }
}
