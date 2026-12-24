import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The preview before sending: files from the attach menu, a drop or a paste open it (PreviewSender, the Mac's
/// media.preview_sender.loom). Command line, for shots and checks:
///   --preview <path,path…> [--as-file] [--preview-mode file|media|archive] [--preview-ungroup] [--preview-caption <text>]
///     [--preview-options] [--preview-spoiler] [--preview-up]
///     [--preview-send [silent|online]]   presses its send button (demo mode only)
///   --paste-picture <path>   puts a picture on the clipboard and presses Ctrl+V
final class PreviewHost {
    let app: AppContext
    private(set) var sender: PreviewSender?
    private(set) var modal: Modal?
    /// The photo editor (PhotoEditor+Host.swift).
    var editors: PhotoEditors?
    /// Set by the scheduled messages' page and slow mode (ChatState+Host.swift).
    var chat: (Int64) -> PreviewSender.Chat = { _ in .init() }
    var refusal: ([[String: Any]]) -> String? = { _ in nil }
    var pickSchedule: (@escaping (SendOptions.Schedule?) -> Void) -> Void = { $0(nil) }

    /// The caption's emoji button, in the modal's view, and the preview went away (EmojiPopover+Host.swift).
    var showEmoji: ((PreviewSender, LoomView) -> Void)?
    var onClose: () -> Void = {}

    init(_ app: AppContext) {
        self.app = app
        appTheme.generated["outgoing"] = { [weak self] in self?.sender?.image($0) }
    }

    /// Another place than the open chat for the files (a story's author): who sends them, and what the closing is told.
    struct Target {
        var chat: Int64
        var send: ([ChatPaneLibrary.Batch], ((inout SendOptions) -> Void)?) -> Bool
        var closed: () -> Void
    }

    /// Shows files to send to the open chat (or the `target`); an open preview gets them added.
    func open(_ paths: [String], asMedia: Bool, to target: Target? = nil) {
        guard let chatId = target?.chat ?? app.pane.writeChatId, target != nil || app.pane.canWrite else { return }
        let files = paths.compactMap(OutgoingFile.init(path:))
        guard !files.isEmpty else {
            target?.closed()
            if !paths.isEmpty { app.modals.toast(app.strings("Error.AnError", fallback: "An error occurred. Please try again later.")) }
            return
        }
        // While a message is edited, the file takes the place of its media.
        if target == nil, app.pane.editing != nil {
            app.pane.setEditMedia(files[0], asFile: !asMedia)
            app.pane.field.focus()
            return
        }
        if let sender, app.modals.stack.contains(where: { $0 === modal }) { sender.add(files); return }
        let strings = app.strings, pane = app.pane, modals = app.modals, place = app.pane.destination
        let sender = PreviewSender(files: files, asMedia: asMedia, chat: chat(chatId), strings: strings, scale: appTheme.scale,
                                   windowHeight: app.shell.bounds.height, largePhotos: LocalSettings.shared.bool("sendLargePhotos"))
        self.sender = sender
        let libraries = Screens.declarations([])
        sender.makeRow = { [app] in
            do { return try app.makeView("alkugram.preview.row", libraries: libraries) } catch { print("alkugram: preview row: \(error)"); return nil }
        }
        if let view = try? app.makeView("alkugram.preview.caption", libraries: libraries) {
            sender.captionView = view
            let field = sender.caption
            let text = LoomComposerText(view, id: "preview.caption", look: composerLook(app.palette))
            field.source = text
            takePaste(text)
            let emoji = ComposerEmoji(text, view: view, id: "preview.caption")
            field.onChange { [weak sender] _ in sender?.captionChanged(); emoji.update() }
            field.onSelection { emoji.update() }
            view.onUpdate = { [unowned view, weak sender] _ in
                if case let .record(size)? = view.runtime.value(of: "geo"), let height = size["height"]?.asDouble { sender?.setCaptionHeight(CGFloat(height) + 12) }
                text.viewUpdated()
                emoji.update()
            }
            view.onEmit = { [weak self] name, _ in if name == "submit" { self?.modal?.view.handle("returnPressed") } }
            MainActor.assumeIsolated { emojiSwap?.attach(field, text, view: view, id: "preview.caption") }
        }
        if showEmoji != nil { sender.onEmoji = { [weak self, weak sender] in if let sender, let view = self?.modal?.view { self?.showEmoji?(sender, view) } } }
        sender.onLargePhotos = { LocalSettings.shared.set("sendLargePhotos", $0) }
        if target == nil { sender.refusal = refusal }
        sender.onCover = { [weak self] file, done in self?.pickCover(file, done) }
        sender.onEdit = { [weak self] file, paint, done in self?.edit(file, paint: paint, done) }
        sender.pickSchedule = pickSchedule
        sender.pickPrice = { payments?.askPrice($0) }
        sender.onSlowMode = { modals.toast($0) }
        sender.confirmDiscard = { done in
            Task { @MainActor in
                if await modals.confirm(title: strings("MediaSender.DiscardChanges.Header", fallback: "Discard Changes"),
                                        text: strings("MediaSender.DiscardChanges.Text", fallback: "Are you sure you want to discard all changes?"),
                                        ok: strings("MediaSender.DiscardChanges.OK", fallback: "Discard")) { done() }
            }
        }
        // The composer's text is the caption, unless it belongs to an edited message.
        let takesText = pane.editing == nil && target == nil
        sender.onSend = { [weak pane] batches, change in
            if let target { return target.send(batches, change) }
            // The chat or topic may have changed under the preview: never send to another one.
            guard let pane, pane.destination == place, pane.send(batches, change) else { return false }
            if takesText { pane.field.clear() }
            return true
        }
        modal = modals.open("media.preview_sender", libraries: ["previewSender"], implement: { sender.install(into: $0) }) { [weak self] _ in
            MainActor.assumeIsolated { emojiSwap?.close() }
            if self?.sender === sender { self?.sender = nil; self?.modal = nil; self?.onClose() }
            target?.closed()
        }
        modal?.view.media = { [weak sender] element, _ in sender?.media(element.style.image) }
        sender.onSent = { [weak self] in self?.modal?.finish(.null) }
        if takesText { sender.start(caption: pane.field.content) }
        modal?.view.updateNow()
        sender.caption.focus()
        LoomTransaction.flush()
    }

    /// A picture for a video's cover, cut to the proportions nearest to the video's (PreviewSender's editVideoCover).
    private func pickCover(_ file: OutgoingFile, _ done: @escaping (String) -> Void) {
        app.settings.pickPicture? { [weak self] path in
            guard let self, let path else { return }
            self.editors?.open(path, fixed: .best(CGSize(width: file.width, height: file.height))) { result in
                guard let result, let cover = OutgoingFile.cover(result.picture, result.edit) else { return }
                done(cover)
                LoomTransaction.flush()
            }
        }
    }

    /// The editor for one of the preview's files; a file it made opens as the original with its edit.
    private func edit(_ file: OutgoingFile, paint: Bool, _ done: @escaping (OutgoingFile) -> Void) {
        guard file.kind == .photo else {
            editors?.openVideo(file.film?.path ?? file.path, edit: file.film?.edit, done: done)
            return
        }
        let path = file.source?.path ?? file.path
        editors?.open(path, edit: file.source?.edit ?? PhotoEdit(), drawing: paint) { [app] result in
            guard let result else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let new = OutgoingFile.edited(result.picture, from: path, result.edit)
                DispatchQueue.main.async {
                    if let new { done(new) } else { app.modals.toast(app.strings("EditImage.ModalController.SaveFailed", fallback: "Couldn’t save the edited image.")) }
                    LoomTransaction.flush()
                }
            }
        }
    }

    /// Files or a picture pasted into a field go to the preview (Loom reads the clipboard); a text beside them stays a text.
    func takePaste(_ text: LoomComposerText) {
        text.editing.onPaste = { [weak self] paste in
            guard let self, self.app.pane.chatId != nil, self.app.pane.canWrite else { return false }
            var paths = paste.files
            if paths.isEmpty, let image = paste.image {
                let name = "Screenshot \(ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: ".")).png"
                let file = OutgoingFile.folder.appendingPathComponent(name)
                do { try image.write(to: file) } catch { return false }
                paths = [file.path]
            }
            guard !paths.isEmpty else { return false }
            // The field is still in the middle of its key.
            self.app.after(0) { [weak self] in
                self?.open(paths, asMedia: true)
                LoomTransaction.flush()
            }
            return true
        }
    }
}

/// A text field of any document has the keyboard.
private func fieldHasKeyboard(_ window: LoomWindow) -> Bool {
    var view = window.firstResponder as? LoomPlatformView
    while let now = view {
        if let page = now as? LoomView { return page.focusedFieldId != nil }
        view = now.superview
    }
    return false
}

func installPreview(_ app: AppContext) -> PreviewHost {
    let host = PreviewHost(app)
    if let text = app.pane.field.source as? LoomComposerText { host.takePaste(text) }
    // Ctrl+V while no field has the keyboard is meant for the composer.
    app.onKey { [unowned app] event in
        if event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "v" || event.keyCode == 9,
           !event.modifierFlags.isDisjoint(with: [.control, .command]), event.modifierFlags.isDisjoint(with: [.option, .shift]),
           !app.modals.isOpen, !app.menu.isOpen, !fieldHasKeyboard(app.window), app.pane.chatId != nil, app.pane.canWrite {
            app.pane.field.focus()
            (app.pane.field.source as? LoomComposerText)?.press(event)
            return true
        }
        return false
    }

    if let list = app.option("--preview") {
        app.after(1.5) {
            if let text = app.option("--preview-caption") { app.pane.field.set(text) }
            host.open(list.split(separator: ",").map(String.init), asMedia: !app.flag("--as-file"))
            guard let view = host.modal?.view else { return }
            app.after(0.8) {
                if let mode = app.option("--preview-mode") { view.handle("optionPicked", [.string(mode)]) }
                if app.flag("--preview-ungroup") { view.handle("optionPicked", [.string("ungrouped")]) }
                if app.flag("--preview-spoiler") { view.handle("optionPicked", [.string("spoiler")]) }
                if app.flag("--preview-paid") { view.handle("optionPicked", [.string("paid")]) }
                if let price = app.option("--preview-price").flatMap(Int64.init) { host.sender?.setPrice(price) }
                if app.flag("--preview-up") { view.handle("optionPicked", [.string("sort")]) }
                if app.flag("--preview-options") { clickElement(view, "actionsButton") }
                if let how = app.option("--preview-send"), app.demo != nil {
                    if how == "click" || how.hasPrefix("--") { clickElement(view, "sendButton") } else { view.handle("sendMenuPicked", [.string(how)]) }
                }
            }
        }
    }
    if let path = app.option("--paste-picture") {
        app.after(1.5) {
            PasteFiles.copyPicture(path)
            app.pane.field.focus()
            (app.pane.field.source as? LoomComposerText)?.press(LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: 0, window: app.window, modifierFlags: .command, keyCode: 9, characters: "v", charactersIgnoringModifiers: "v"))
        }
    }
    return host
}
