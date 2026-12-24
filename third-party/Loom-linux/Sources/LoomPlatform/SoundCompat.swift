#if os(macOS)
import AppKit

package enum LoomSound {
    package static func beep() {
        NSSound.beep()
    }
}
#elseif canImport(UIKit)
import UIKit

package enum LoomSound {
    package static func beep() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}
#elseif os(Windows)
import WinSDK

package enum LoomSound {
    package static func beep() {
        MessageBeep(UINT(MB_OK))
    }
}
#elseif LOOM_OWN_LAYERS
package enum LoomSound {
    package static var beeper: () -> Void = {}

    package static func beep() {
        beeper()
    }
}
#endif
