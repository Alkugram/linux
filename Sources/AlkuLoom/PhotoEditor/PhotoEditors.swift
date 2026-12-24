import AlkuCore
import CAlkuMedia
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// Opens the photo editor and the drawing canvas as windows, for whoever has a picture: the preview, stories, the profile
/// photo.
public final class PhotoEditors {
    let modals: ModalHost
    let strings: Strings
    let scale: CGFloat
    let settings: LocalSettings
    /// The editors are dark in every theme (the Mac's TelegramThemeHooks.darkAppearance).
    public var darkTheme: (() -> LoomTheme)?
    func darken(_ modal: Modal?) { if let modal, let darkTheme { modal.view.theme = darkTheme() } }
    /// The open editor and canvas, for keys and checks.
    public private(set) weak var editor: PhotoEditor?
    public private(set) weak var session: PaintSession?
    public private(set) weak var editorModal: Modal?
    public private(set) weak var paintModal: Modal?
    public internal(set) weak var videoEditor: VideoEditor?
    public internal(set) weak var videoModal: Modal?
    weak var videoCropModal: Modal?
    /// The strip whose pictures are asked for.
    weak var trims: VideoTrimTimeline?
    /// The strip of the window over it that chooses a cover.
    weak var coverTrims: VideoTrimTimeline?
    /// The picture the video's crop shows.
    var cropStill: PhotoPicture?

    public init(modals: ModalHost, strings: Strings, scale: CGFloat, settings: LocalSettings = .shared) {
        self.modals = modals
        self.strings = strings
        self.scale = scale
        self.settings = settings
    }

    public typealias Done = ((picture: PhotoPicture, edit: PhotoEdit)?) -> Void

    /// Reads a file and opens it; `done` gets the picture with its edit, or nil when it was given up or cannot be read.
    public func open(_ path: String, edit: PhotoEdit = PhotoEdit(), fixed: PhotoEdit.Aspect? = nil, round: Bool = false, drawing: Bool = false, done: @escaping Done) {
        DispatchQueue.global(qos: .userInitiated).async {
            let picture = OutgoingFile.editable(path)
            DispatchQueue.main.async { [self] in
                if let picture {
                    if drawing { draw(picture, edit: edit, done: done) } else { open(picture, edit: edit, fixed: round ? .square : fixed, round: round, done: done) }
                } else {
                    modals.toast(strings("UnknownError", fallback: "An error occurred. Please try again later."))
                    done(nil)
                }
                LoomTransaction.flush()
            }
        }
    }

    /// Turning, mirroring, cropping; `fixed` keeps the crop's proportions, `round` shows a circle.
    public func open(_ picture: PhotoPicture, edit: PhotoEdit = PhotoEdit(), fixed: PhotoEdit.Aspect? = nil, round: Bool = false, done: @escaping Done) {
        let editor = PhotoEditor(picture: picture, edit: edit, fixed: fixed, round: round, scale: scale)
        editor.onDraw = { [weak self] edit, back in
            guard let self else { back(nil); return }
            self.paint(picture, edit: edit, veil: false, done: back)
        }
        let modal = modals.open("avatar.editimage", libraries: ["editImage"], implement: { editor.install(into: $0) }) { value in
            done(value?.asString == "saved" ? (editor.picture, editor.edit) : nil)
        }
        darken(modal)
        modal?.view.media = { [weak editor] element, _ in editor?.media(element.style.image) }
        modal?.view.updateNow()
        self.editor = editor
        editorModal = modal
        LoomTransaction.flush()
    }

    /// Turns, crops and draws with a round window, as for a profile photo; `done` gets the square as a JPEG in the temporary
    /// directory, or nil when it was closed.
    public func square(_ path: String, done: @escaping (String?) -> Void) {
        open(path, round: true) { result in
            guard let result, let square = result.edit.render(result.picture, limit: 1280) else { done(nil); return }
            done(SettingsLibrary.square((square.pixels, square.width, square.height), x: 0, y: 0, size: Double(min(square.width, square.height))))
        }
    }

    /// Only drawing.
    public func draw(_ picture: PhotoPicture, edit: PhotoEdit, typing: Bool = false, done: @escaping Done) {
        defer { if typing { session?.addText(); LoomTransaction.flush() } }
        paint(picture, edit: edit, veil: true) { paint in
            guard let paint else { done(nil); return }
            var new = edit
            new.paint = paint
            done((picture, new))
        }
    }

    private func paint(_ picture: PhotoPicture, edit: PhotoEdit, veil: Bool, done: @escaping (Paint?) -> Void) {
        let session = PaintSession(picture: picture, edit: edit, strings: strings, scale: scale, settings: settings)
        session.onMenu = { [weak modals] in modals?.onMenu?($0, $1) }
        var meta: [String: Value] = ["fills": .bool(true)]
        if veil { meta["backdrop"] = .string("blur") }
        let modal = modals.open("media.image_canvas", meta: meta, libraries: ["imageCanvas"], implement: { session.install(into: $0) }) { value in
            done(value?.isTruthy == true ? session.paint : nil)
        }
        guard let modal else { return }
        darken(modal)
        modal.onKey = { [weak session] code in
            guard let session, session.editing != nil, code == 36 || code == 76 else { return false }
            session.type("\n")
            LoomTransaction.flush()
            return true
        }
        modal.onFrame = { [weak session] size in session?.viewport = size; session?.publish() }
        session.viewport = modal.view.frame.size
        modal.view.media = { [weak session] element, changed in session?.media(element.style.image, changed) }
        session.publish()
        modal.view.updateNow()
        session.area.takeKeys()
        self.session = session
        paintModal = modal
        LoomTransaction.flush()
    }

    /// Ctrl shortcuts and Delete in the open editor or canvas, as the Mac's documents name them; true takes the key.
    public func key(_ event: LoomInputEvent) -> Bool {
        guard event.type == .keyDown, let top = modals.top else { return false }
        let letter = event.charactersIgnoringModifiers?.lowercased() ?? "", shift = event.modifierFlags.contains(.shift)
        let control = !event.modifierFlags.isDisjoint(with: [.control, .command])
        let undo = control && (letter == "z" || event.keyCode == 6), redo = control && letter == "y" || undo && shift
        if top === paintModal, let session, session.editing == nil {
            if redo { top.view.handle("redo"); return true }
            if undo { top.view.handle("undo"); return true }
            if [51, 117].contains(event.keyCode), session.selected != nil { top.view.handle("deleteSelected"); return true }
        } else if top === editorModal {
            if redo { top.view.handle("redo"); return true }
            if undo { top.view.handle("undo"); return true }
            if control, letter == "r" { top.view.handle("rotate"); return true }
            if control, letter == "d" { top.view.handle("draw"); return true }
        } else if top === videoModal, let videoEditor {
            // Space plays and pauses.
            if !control, event.keyCode == 49 || event.characters == " " { if videoEditor.surface.isPlaying { videoEditor.surface.pause() } else { videoEditor.surface.play() }; return true }
        } else if top === videoCropModal {
            if control, letter == "r" { top.view.handle("rotate"); return true }
        }
        return false
    }
}
