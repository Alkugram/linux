import AlkuCore
import AlkuLoom
import CAlkuDesktop
import CAlkuWeb
import Foundation
import TDClient

/// A click on the picture of a YouTube or Vimeo preview plays the video in the site's own player, in a window of its own with
/// WebKitGTK (docs/bots.md); the title and the link still open the browser, and so does the picture without the web view.
/// Nothing is asked of the sites before the click, and only the user's own run may ask at all (`OutsideGate`): demo mode shows a
/// stand-in, shots of a real account and the tests nothing.
///
/// For checks in demo mode: `--video-page <file>` (the stand-in's HTML), `--video-shot <file>` with `--video-shot-at <s>`, `--video-pause-at <s>`.
@MainActor
func installExternalVideos(_ app: AppContext) {
    let host = ExternalVideoHost(app)
    externalVideos = host
    app.onSilence { MainActor.assumeIsolated { host.pause() } }
    app.after(0) {
        // Nothing of a chat stays on the screen behind the passcode.
        let change = windowLock?.onChange
        windowLock?.onChange = { locked in change?(locked); if locked { MainActor.assumeIsolated { host.close() } } }
    }
}
var externalVideos: ExternalVideoHost?

@MainActor
final class ExternalVideoHost {
    private let app: AppContext
    private var web: OpaquePointer?
    private var video: ExternalVideo?

    init(_ app: AppContext) { self.app = app }

    nonisolated func open(_ preview: TDObject) { MainActor.assumeIsolated { show(preview) } }

    private func show(_ preview: TDObject) {
        guard let video = ExternalVideo(preview) else { return }
        guard OutsideGate.isOpen || app.demo != nil else { print("alkugram: video of \(video.site.rawValue): not opened here"); return }
        // Lockdown Mode: no embedded pages, and the web view runs no video.
        guard Lockdown.rule(.webEmbeds) == .allow, Lockdown.rule(.advancedWebFeatures) == .allow else { openExternal(video.page); return }
        if let problem = alkuweb_check().map({ String(cString: $0) }) {
            print("alkugram: video of \(video.site.rawValue): no web view (\(problem)), the browser takes it")
            openExternal(video.page)
            return
        }
        close()
        // One sound at a time.
        app.silence()
        self.video = video
        var (x, y, w, h): (Int32, Int32, Int32, Int32) = (0, 0, 1920, 1080)
        _ = alkudesktop_screen(FullScreen.pointer(titled: nil), &x, &y, &w, &h)
        let screen = CGSize(width: Double(w), height: Double(h)), size = ExternalVideo.windowSize(video.size, screen: screen)
        var callbacks = alkuweb_callbacks()
        // The host lives as long as the program.
        callbacks.context = Unmanaged.passUnretained(self).toOpaque()
        callbacks.message = { _, _, _ in }
        callbacks.event = { context, name in
            guard let context, let name else { return }
            let host = Unmanaged<ExternalVideoHost>.fromOpaque(context).takeUnretainedValue(), event = String(cString: name)
            MainActor.assumeIsolated { host.event(event) }
        }
        callbacks.outside = { _, address in
            // "Watch on YouTube" and the like, after a click in the player.
            guard let address else { return }
            let url = String(cString: address)
            MainActor.assumeIsolated { openExternal(url) }
        }
        web = alkuweb_new_player("\(video.title) — \(video.site.rawValue)", app.strings("WebApp.Reload", fallback: "Reload Page"), Int32(size.width), Int32(size.height) + 46, callbacks)
        load()
        print("alkugram: video of \(video.site.rawValue): the site's player, \(Int(size.width))×\(Int(size.height))\(app.demo != nil ? ", stand-in" : "")")
        guard app.demo != nil else { return }
        if let at = app.option("--video-pause-at").flatMap(Double.init) { app.after(at) { [weak self] in self?.pause() } }
        if let path = app.option("--video-shot") {
            let at = app.option("--video-shot-at").flatMap(Double.init) ?? 3
            app.after(at) { [weak self] in if let web = self?.web { _ = alkuweb_shot(web, path) } }
            app.after(at + 0.5) { [weak self] in if let web = self?.web { print("alkugram: video shot \(alkuweb_shot(web, path) != 0)"); fflush(stdout) } }
        }
    }

    private func load() {
        guard let web, let video else { return }
        let inside = app.demo == nil ? nil : app.option("--video-page").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ExternalVideo.stand
        alkuweb_open_html(web, video.html(inside: inside), ExternalVideo.origin + "/")
    }

    private func event(_ name: String) {
        switch name {
        case "close", "closed": close()
        // The page is from memory: loading its address again would ask that site for one.
        case "reload": DispatchQueue.main.async { [weak self] in self?.load() }
        case "crashed": close(); app.modals.toast(app.strings("UnknownError", fallback: "An error occurred, please try again later."))
        default: break
        }
    }

    func pause() { if let web { alkuweb_run(web, "pausePlayer()") } }

    func close() {
        guard let web else { return }
        (self.web, video) = (nil, nil)
        alkuweb_close(web)
        print("alkugram: video window closed")
    }
}
