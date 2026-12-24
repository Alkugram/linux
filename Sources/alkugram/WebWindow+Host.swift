import AlkuDesktop
import AlkuLoom
import CAlkuWeb
import Foundation

/// `alkugram --web-window` (one page's window: a mini app, a video, a payment) and `--web-check` (is the engine there): started
/// by alkuweb.c, before anything of the app is made. Never returns then.
func runWebWindowIfAsked() {
    guard CommandLine.arguments.count == 2, ["--web-window", "--web-check"].contains(CommandLine.arguments[1]) else { return }
    AppIdentity.prepare()
    alkuweb_serve(CommandLine.arguments[1] == "--web-check" ? 1 : 0) { AppIdentity.apply(iconSearchPath: AppIcons.searchPath) }
}
