import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// A chat's avatar carried from the chat list onto a folder (ChatListFolderDrop, ChatListFolderLoomPointer): pressed and
/// moved five points it leaves its row; the folders that can take the chat grow under it like the Mac's.
public final class ChatFolderDrag: LoomViewPlugin {
    /// The chat of a list row's key when it can be carried.
    public var chat: ((String) -> Int64?)?
    /// Began, moved (in the list's coordinates), let go.
    public var onBegin: ((Int64, CGRect, CGPoint) -> Void)?
    public var onMove: ((CGPoint) -> Void)?
    public var onDrop: ((CGPoint) -> Void)?
    public var onCancel: (() -> Void)?

    private var press: (point: CGPoint, key: String, chat: Int64, avatar: Element, target: Element)?
    private var consumed = false
    public private(set) var isActive = false
    private weak var view: LoomView?
    private var key = ""

    public init() {}

    public func mouseDown(_ view: LoomView, at point: CGPoint, event: PlatformPointerEvent) -> Bool {
        cancel()
        consumed = false
        self.view = view
        guard event.clickCount == 1, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty, !view.isRevealActive, !view.isReordering,
              let avatar = view.deepestElement(at: point, where: { $0.style.id.hasPrefix("avatar-") }), let target = view.interactiveElement(at: point) else { return false }
        let key = String(avatar.style.id.dropFirst(7))
        // The narrow list keeps the pinned rows' own dragging.
        guard let chat = chat?(key), view.bounds.width > 100 || !Self.reorders(avatar) else { return false }
        press = (point, key, chat, avatar, target)
        return true
    }

    static func reorders(_ element: Element) -> Bool {
        var current: Element? = element
        while let node = current {
            if node.kind == .group, let list = node.parent, list.kind == .forEach, list.style.onMove != nil { return !node.style.moveDisabled }
            current = node.parent
        }
        return false
    }

    public func mouseDragged(_ view: LoomView, at point: CGPoint) -> Bool {
        if isActive { onMove?(point); return true }
        guard !consumed else { return true }
        guard let press else { return false }
        guard hypot(point.x - press.point.x, point.y - press.point.y) >= 5 else { return true }
        self.press = nil
        consumed = true
        guard !view.isRevealActive, !view.isReordering else { return true }
        isActive = true
        key = press.key
        let frame = view.renderedFrame(press.avatar)
        onBegin?(press.chat, frame, point)
        hideOrigin(true)
        return true
    }

    public func mouseUp(_ view: LoomView, at point: CGPoint) -> Bool {
        if isActive { isActive = false; onDrop?(point); return true }
        if consumed { return true }
        guard let press else { return false }
        self.press = nil
        // A click: what the row (or the story's ring) does by itself.
        guard !view.isRevealActive, let action = press.target.style.onTap, view.interactiveElement(at: point) === press.target else { return true }
        view.runtime.perform(action: action, on: press.target, directInput: true)
        return true
    }

    public func scrollWheel(_ view: LoomView, at point: CGPoint, event: PlatformScrollEvent) -> Bool {
        if press != nil { press = nil; consumed = true }
        return false
    }

    public func cancel() {
        press = nil
        guard isActive else { return }
        isActive = false
        consumed = true
        onCancel?()
    }

    /// The avatar and its marks are away from the row while they are carried.
    public func hideOrigin(_ hidden: Bool) {
        guard let view else { return }
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        view.runtime.root.forEachDescendant { [key] element in
            let id = element.style.id
            guard id == "avatar-" + key || id.hasPrefix("folder-drag-mark-") && id.hasSuffix("-" + key) else { return }
            (element.renderObject as? LoomCALayer)?.opacity = hidden ? 0 : Float(element.style.opacity)
        }
        LoomCATransaction.commit()
    }

    public func didRender(_ view: LoomView) { if isActive { hideOrigin(true) } }
    public func didScroll(_ view: LoomView, _ scroll: Element) {}
    public var blocksScrollFastPath: Bool { press != nil || isActive }
    public func transform(for element: Element) -> CATransform3D? { nil }
    public func detach(_ view: LoomView) { cancel() }
    public func windowChanged(_ view: LoomView) {}
}

/// The folders' column while a chat is carried over it: icons grow near the pointer, the others move aside
/// (chatListFolderDropMagnification, chatListFolderDropOffsets).
public final class FolderMagnifier: LoomViewPlugin {
    /// The pointer over the column (in its coordinates), and the folders that can take the chat.
    public private(set) var pointer: CGFloat?
    private var moved: [String: CATransform3D] = [:]

    public init() {}

    public static func magnification(distance: CGFloat, length: CGFloat) -> CGFloat {
        guard length > 0 else { return 1 }
        let proximity = max(0, 1 - abs(distance) / (length * 2.4))
        return 1 + 0.7 * proximity * proximity * (3 - 2 * proximity)
    }

    /// How far each row moves so that the one under the pointer stays there.
    public static func offsets(rows: [CGRect], growth: [CGFloat], position: CGFloat) -> [CGFloat] {
        rows.indices.map { growth[$0] * (0.5 - min(1.5, max(-0.5, (position - rows[$0].minY) / max(1, rows[$0].height)))) }
    }

    public func update(_ view: LoomView, ids: [String], eligible: Set<String>, pointer: CGFloat?) {
        self.pointer = pointer
        var next: [String: CATransform3D] = [:]
        var elements: [String: Element] = [:]
        view.runtime.root.forEachDescendant { if !$0.style.id.isEmpty { elements[$0.style.id] = $0 } }
        if let pointer {
            let known = ids.compactMap { id in elements["folder." + id].map { (id, $0) } }
            let rows = known.map { view.rect(of: $0.1) }
            let scales = zip(known, rows).map { eligible.contains($0.0.0) ? Self.magnification(distance: pointer - $0.1.midY, length: $0.1.height) : 1 }
            let icons = known.map { elements["folder.icon." + $0.0].map { view.rect(of: $0) } ?? .zero }
            let growth = zip(icons, scales).map { $0.height * ($1 - 1) }
            let offsets = Self.offsets(rows: rows, growth: growth, position: pointer)
            for (index, (id, _)) in known.enumerated() {
                let icon = icons[index], scale = scales[index]
                for part in ["folder.icon.", "folder.badge."] {
                    guard let element = elements[part + id] else { continue }
                    let rect = view.rect(of: element)
                    // Grown from the icon's right edge, about its top moved up by half of the growth.
                    let x = icon.midX + (rect.midX - icon.midX) * scale, y = icon.midY + (rect.midY - icon.midY) * scale + offsets[index]
                    next[part + id] = CATransform3DConcat(CATransform3DMakeScale(scale, scale, 1), CATransform3DMakeTranslation(x - rect.midX, y - rect.midY, 0))
                }
                next["folder.title." + id] = CATransform3DMakeTranslation(0, offsets[index] + growth[index] / 2, 0)
            }
        }
        let gone = moved.keys.filter { next[$0] == nil }
        moved = next
        LoomCATransaction.begin()
        LoomCATransaction.setAnimationDuration(0.12)
        for id in Array(next.keys) + gone {
            guard let element = elements[id], let layer = element.renderObject as? LoomCALayer else { continue }
            layer.transform = view.composedTransform(element, from: self, next[id] ?? CATransform3DIdentity)
        }
        LoomCATransaction.commit()
    }

    public func transform(for element: Element) -> CATransform3D? { moved.isEmpty ? nil : moved[element.style.id] }
    public var needs: LoomPluginNeeds { .transforms }
    public func didRender(_ view: LoomView) {}
    public func mouseDown(_ view: LoomView, at point: CGPoint, event: PlatformPointerEvent) -> Bool { false }
    public func mouseDragged(_ view: LoomView, at point: CGPoint) -> Bool { false }
    public func mouseUp(_ view: LoomView, at point: CGPoint) -> Bool { false }
    public func didScroll(_ view: LoomView, _ scroll: Element) {}
    public func detach(_ view: LoomView) { moved = [:] }
    public func windowChanged(_ view: LoomView) {}
}

extension ChatFolderService {
    /// Whether a chat can be dropped on a list (chatListFolderDropIsEligible): a folder that does not show it, or All Chats
    /// for an archived chat.
    public func takes(_ chatId: Int64, _ kind: ChatListKind) -> Bool {
        guard account.store.chats[chatId]?.raw.object("type")?.type != "chatTypeSecret" else { return false }
        switch kind {
        case .main: return account.store.list(.archive).contains(chatId)
        case .archive: return false
        case let .folder(id):
            if let rules = rules[id] { return !rules.contains(chatId, facts(chatId)) }
            return false // until its definition is read
        }
    }

    /// Reads the folders' definitions that are not known yet (getChatFolder).
    @MainActor public func readRules() async {
        for id in account.store.folders.map(\.id) where rules[id] == nil { _ = await folder(id) }
    }
}

/// How far a scroll moves in a frame while the pointer waits at its edge (chatListFolderDropScrollOffset).
public func folderDropScroll(position: CGFloat, length: CGFloat, offset: CGFloat, content: CGFloat) -> CGFloat {
    guard length > 0, position >= 0, position <= length, content > length else { return offset }
    let edge = min(36, length / 3)
    let speed: CGFloat = position < edge ? -8 * (1 - position / edge) : position > length - edge ? 8 * (1 - (length - position) / edge) : 0
    return min(max(0, offset + speed), content - length)
}
