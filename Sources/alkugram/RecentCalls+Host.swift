import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// The Calls tab's list beyond the first page, and its missed calls (a button of ours over the Mac's header).
func installRecentCalls(_ app: AppContext, list: LoomView, pages: TabPagesLibrary) {
    let scrolled = list.onScroll
    list.onScroll = { [weak list, weak pages] element in
        scrolled?(element)
        guard let list else { return }
        pages?.callsScrolled(bottom: Double(element.scrollOffset.y + list.bounds.height))
    }
    guard let button = try? app.makeView("alkugram.calls.filter", libraries: LoomLibraries()) else { return }
    button.backgroundToken = "clear"
    button.passesThroughUnpainted = true
    button.onEmit = { [weak button, weak pages] name, _ in
        guard name == "toggle", let pages else { return }
        pages.missedCallsOnly.toggle()
        button?.runtime.set("on", .bool(pages.missedCallsOnly))
    }
    list.addSubview(button)
    func layout() {
        let width = app.shell.listWidth
        button.frame = CGRect(x: width - 50, y: 0, width: 50, height: 50)
        button.runtime.set("w", .double(50))
    }
    let sized = app.shell.onListSize
    app.shell.onListSize = { size in sized?(size); layout() }
    layout()
}
