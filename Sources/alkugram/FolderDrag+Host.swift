import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// The list's and the column's plugins, registered before their views are made.
let folderDrag = ChatFolderDrag()
let folderMagnifier = FolderMagnifier()
func registerFolderDrag() {
    LoomPlugins.register { _, document in document.meta["chatListFolderDrag"]?.isTruthy == true ? folderDrag : nil }
    LoomPlugins.register { _, document in document.functions.contains("foldersSidebar.select") ? folderMagnifier : nil }
}

/// A chat dragged by its avatar onto a folder of the column or of the strip.
func installFolderDrag(_ app: AppContext, list: LoomView, sidebar: LoomView, strip: LoomView, actions: ChatListActions) {
    let folders = actions.folders
    let layer = PassingView(frame: .zero), ghost = PassingView(frame: .zero), plate = PassingView(frame: .zero)
    for view in [layer, ghost, plate] { view.wantsLayer = true }
    layer.addSubview(plate)
    layer.addSubview(ghost)
    layer.isHidden = true
    app.addOverlay(layer)
    var chatId: Int64 = 0, home = CGRect.zero, pointer = CGPoint.zero, scrolling = false, revision = 0

    func column() -> LoomView? {
        for view in [sidebar, strip] where view.window != nil && !view.isHidden && view.superview?.isHidden != true && view.convert(view.bounds, to: app.shell).insetBy(dx: -1, dy: -1).contains(pointer) { return view }
        return nil
    }
    let kinds: () -> [(String, ChatListKind)] = {
        [("all", .main)] + app.account.store.folders.map { ("\($0.id)", .folder($0.id)) }
    }
    func target() -> (view: LoomView, id: String, kind: ChatListKind, rect: CGRect)? {
        guard let view = column() else { return nil }
        let point = view.convert(pointer, from: app.shell)
        for (id, kind) in kinds() {
            guard let element = view.element(id: "folder." + id) ?? view.element(id: "folder.f" + id) else { continue }
            let rect = view.renderedFrame(element)
            if rect.contains(point) { return folders.takes(chatId, kind) ? (view, id, kind, view.convert(rect, to: app.shell)) : nil }
        }
        return nil
    }
    func show() {
        let view = column(), found = target()
        let eligible = Set(kinds().filter { folders.takes(chatId, $0.1) }.map(\.0))
        folderMagnifier.update(sidebar, ids: kinds().map(\.0), eligible: eligible, pointer: view === sidebar ? sidebar.convert(pointer, from: app.shell).y : nil)
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        plate.isHidden = found == nil
        if let found {
            plate.frame = found.view === sidebar ? found.rect.insetBy(dx: 5, dy: 1) : found.rect.insetBy(dx: 0, dy: 5)
            plate.layer?.cornerRadius = found.view === sidebar ? 12 : plate.frame.height / 2
            plate.layer?.backgroundColor = app.palette["accent"].withAlpha(0.22).loom
        }
        ghost.frame.origin = CGPoint(x: pointer.x - ghost.frame.width / 2, y: pointer.y - ghost.frame.height / 2)
        LoomCATransaction.commit()
    }
    // The folders move while the avatar waits at the column's edge.
    func scroll() {
        guard folderDrag.isActive else { scrolling = false; return }
        if let view = column(), let element = view.element(id: view === sidebar ? "folders.list" : "folderStrip") {
            var scroll: Element? = element
            if !element.kind.isScroll { scroll = element.children.first { $0.kind.isScroll } }
            if let scroll {
                let area = view.renderedFrame(scroll), point = view.convert(pointer, from: app.shell)
                if view === sidebar {
                    let next = folderDropScroll(position: point.y - area.minY, length: area.height, offset: scroll.scrollOffset.y, content: scroll.contentSize.height)
                    if next != scroll.scrollOffset.y { view.scroll(scroll, by: next - scroll.scrollOffset.y); show() }
                } else {
                    let next = folderDropScroll(position: point.x - area.minX, length: area.width, offset: scroll.scrollOffset.x, content: scroll.contentSize.width)
                    if next != scroll.scrollOffset.x { view.scroll(scroll, byX: next - scroll.scrollOffset.x); show() }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { scroll() }
    }
    func finish(to rect: CGRect, landing: Bool) {
        folderMagnifier.update(sidebar, ids: kinds().map(\.0), eligible: [], pointer: nil)
        plate.isHidden = true
        revision += 1
        let mine = revision, seconds = landing ? 0.3 : 0.25
        LoomCATransaction.begin()
        LoomCATransaction.setAnimationDuration(seconds)
        ghost.layer?.position = CGPoint(x: rect.midX, y: rect.midY)
        ghost.layer?.transform = CATransform3DMakeScale(rect.width / ghost.bounds.width, rect.height / ghost.bounds.height, 1)
        ghost.layer?.opacity = landing ? 0 : 1
        LoomCATransaction.commit()
        if landing { folderDrag.hideOrigin(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            guard mine == revision else { return }
            folderDrag.hideOrigin(false)
            layer.isHidden = true
        }
    }

    folderDrag.chat = { key in
        guard key.hasPrefix("c"), let id = Int64(key.dropFirst()), let chat = app.account.store.chats[id], chat.raw.object("type")?.type != "chatTypeSecret",
              !app.account.store.folders.isEmpty || app.account.store.list(.archive).contains(id) else { return nil }
        return id
    }
    folderDrag.onBegin = { id, frame, point in
        guard let chat = app.account.store.chats[id] else { return }
        revision += 1
        chatId = id
        home = list.convert(frame, to: app.shell)
        pointer = list.convert(point, to: app.shell)
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.frame = app.shell.bounds
        layer.isHidden = false
        ghost.layer?.transform = CATransform3DIdentity
        ghost.layer?.opacity = 1
        ghost.frame = CGRect(x: 0, y: 0, width: 56, height: 56)
        let name = app.avatars.name(for: chat)
        ghost.layer?.contents = id == app.account.store.myId ? list.theme.images?(name) ?? app.avatars.image(name) : app.avatars.image(name)
        ghost.layer?.shadowColor = LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        ghost.layer?.shadowOpacity = 0.35
        ghost.layer?.shadowRadius = 5
        ghost.layer?.shadowOffset = CGSize(width: 0, height: 2)
        LoomCATransaction.commit()
        show()
        app.after(0) { await folders.readRules(); if folderDrag.isActive { show() } }
        if !scrolling { scrolling = true; scroll() }
    }
    folderDrag.onMove = { point in pointer = list.convert(point, to: app.shell); show() }
    folderDrag.onCancel = { finish(to: home, landing: false) }
    folderDrag.onDrop = { point in
        pointer = list.convert(point, to: app.shell)
        guard let found = target() else { finish(to: home, landing: false); return }
        let icon = found.view.element(id: "folder.icon." + found.id).map { found.view.convert(found.view.rect(of: $0), to: app.shell) } ?? found.rect
        let side = min(icon.width, icon.height)
        finish(to: CGRect(x: icon.midX - side / 2, y: icon.midY - side / 2, width: side, height: side), landing: true)
        if case let .folder(id) = found.kind {
            folders.toggle(chatId, in: id) { actions.report($0) }
        } else {
            actions.setArchived(chatId, false)
        }
    }
    app.onKey { event in
        guard folderDrag.isActive, event.keyCode == 53 else { return false }
        folderDrag.cancel()
        return true
    }
}

/// A layer over the window that takes no clicks.
final class PassingView: LoomCoreView {
    override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }
}
