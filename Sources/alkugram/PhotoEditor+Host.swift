import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// The photo editor (the Mac's avatar.editimage.loom) and its canvas (media.image_canvas.loom), one for the preview, the
/// profile photo and stories. Command line, for shots and checks (views `editor` and `modal` for --pointer):
///   --edit-photo <path> [--edit-round]   the editor alone; --edit-draw: the canvas alone
///   --edit-video <path>   the video editor (media.video_editor.loom); Done writes the file and prints its name
///   --preview <path> --preview-edit crop|draw   from the preview's first file
func installPhotoEditor(_ app: AppContext, preview: PreviewHost) -> PhotoEditors {
    PhotoEditorImages.icons = appTheme.icons
    appTheme.generated["editImage"] = { PhotoEditorImages.image($0) }
    appTheme.generated["canvas"] = { PhotoEditorImages.image($0) }
    let editors = PhotoEditors(modals: app.modals, strings: app.strings, scale: appTheme.scale)
    appTheme.generated["videoTrim"] = { [weak editors] in editors?.image($0) }
    appTheme.generated["videoCrop"] = { [weak editors] in editors?.image($0) }
    editors.darkTheme = {
        guard !appTheme.palette.isDark || appTheme.palette.accent.lightness > 0.8, let dark = Palette.builtIn("nightAccent") else { return appTheme.loomTheme }
        let theme = AppTheme(palette: dark, scale: appTheme.scale)
        theme.generated = appTheme.generated
        return theme.loomTheme
    }
    app.settings.photoEditors = editors
    preview.editors = editors
    let key = app.window.onKey
    app.window.onKey = { event in
        if editors.key(event) { LoomTransaction.flush(); return true }
        return key?(event) ?? false
    }
    if let path = app.option("--edit-photo") {
        app.after(1) { editors.open(path, round: app.flag("--edit-round"), drawing: app.flag("--edit-draw")) { result in
            print("alkugram: --edit-photo: \(result.map { "\($0.edit.kept($0.picture.size).size)" } ?? "cancelled")")
        } }
    }
    if let path = app.option("--edit-video") {
        app.after(1) { editors.openVideo(path) { file in
            print("alkugram: --edit-video: \(file.kind) \(file.width)x\(file.height), \(file.duration) s, \(file.path)")
            DispatchQueue.global().async { print("alkugram: --edit-video: written: \(file.isWritten)") }
        } }
    }
    if let what = app.option("--preview-edit") { app.after(3) { preview.sender?.edit(first: what == "draw") } }
    return editors
}
