import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import LoomUICore

/// Clicks on the reactions under messages (the history document emits "drawnReaction").
/// For shots and checks: `--reaction-tap <message id>:<index>` clicks a chip with the pointer.
func installReactions(_ app: AppContext, view: LoomView) {
    let emit = view.onEmit
    view.onEmit = { name, args in
        if name == "drawnReaction" {
            if args.count == 3, args[2].asString == "tap", let row = args[0].asDouble, let id = args[1].asString { app.actions.tapReaction(row: Int(row), id: id) }
            return
        }
        emit?(name, args)
    }
    if let spec = app.option("--reaction-tap") {
        let parts = spec.split(separator: ":").compactMap { Int64($0) }
        app.after(2) {
            guard parts.count == 2 else { return }
            for key in app.history.rows(forMessage: parts[0]) {
                guard let chip = app.history.reactionFrame(row: key, index: Int(parts[1])), let element = view.element(id: "m\(key)") else { continue }
                let row = view.rect(of: element)
                let point = CGPoint(x: row.minX + chip.midX, y: row.minY + chip.midY)
                print("alkugram: click reaction \(parts[1]) of \(parts[0]) at \(Int(point.x)),\(Int(point.y))")
                pointerClick(view, at: point)
                return
            }
            print("alkugram: no reaction \(spec)")
        }
    }
    app.demo?.installReactions()
}
