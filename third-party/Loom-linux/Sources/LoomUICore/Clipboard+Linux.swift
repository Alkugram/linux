#if canImport(LoomLinux)
import Foundation

package enum LoomClipboard {
    private static var stored = ""
    package static var read: () -> String = { stored }
    package static var write: (String) -> Void = { stored = $0 }

    package static var text: String {
        get { read() }
        set { write(newValue) }
    }
}

package enum LoomCaretBlink {
    package static var period: TimeInterval? = 0.6
}
#endif
