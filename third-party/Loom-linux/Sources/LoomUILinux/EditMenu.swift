import Foundation
import LoomCompiler
import LoomCore
import LoomLinuxGtk
import LoomPlatform
import LoomUI

enum LoomLinuxEditMenu {
    static let commands: [(LoomEditCommands, String, String)] = [
        (.undo, "Undo", "Ctrl+Z"),
        ([], "", ""),
        (.cut, "Cut", "Ctrl+X"),
        (.copy, "Copy", "Ctrl+C"),
        (.paste, "Paste", "Ctrl+V"),
        (.delete, "Delete", ""),
        ([], "", ""),
        (.selectAll, "Select All", "Ctrl+A"),
    ]

    static let document: Document? = try? LoomCompiler.compile("""
    state items = []
    state selected = -1
    state hovered = -1
    VStack(spacing: 0, alignment: .leading) {
        for item, index in items {
            if item.separator {
                Rectangle().background(.separator).frame(height: 1).fillWidth().padding(h: 10, v: 4)
            } else {
                HStack(spacing: 24) {
                    Text(item.title).color(item.enabled ? (index == selected ? "#ffffff" : .primary) : .secondary)
                    Spacer()
                    Text(item.key).color(index == selected ? "#ffffffcc" : .secondary)
                }
                .padding(h: 10, v: 4)
                .background(index == selected && item.enabled ? .accent : "#00000000")
                .cornerRadius(5)
                .padding(h: 5)
                .fillWidth()
                .id("menu.\\(index)")
                .onTap { if item.enabled { emit("menuPick", index) } }
            }
        }
    }.padding(v: 5).frame(minWidth: 180)
    """, trust: .app)

    static func entries(_ enabled: LoomEditCommands) -> [LoomMenuEntry] {
        let shape = LoomShapeBuilder(["title", "key", "enabled", "separator"])
        return commands.map { command, title, key in
            let separator = command.isEmpty
            let on = !separator && enabled.contains(command)
            return LoomMenuEntry(title: title, enabled: on, separator: separator, key: key, data: shape.make(.string(title), .string(key), .bool(on), .bool(separator)))
        }
    }

    static func command(at index: Int) -> LoomEditCommands {
        index >= 0 && index < commands.count ? commands[index].0 : []
    }
}

extension LoomLinuxWindow {
    func showEditMenu(_ enabled: LoomEditCommands, at point: CGPoint) -> LoomEditCommands {
        guard let document = LoomLinuxEditMenu.document, let view = contentView, !enabled.isEmpty else { return [] }
        let dark = (view as? LoomView)?.theme.isDark ?? false
        let style = LoomMenuPresenter.Style(backdrop: .blur, dark: dark, fill: dark ? LoomTheme.rgb(0x2C2C2C, 0.92) : LoomTheme.rgb(0xF9F9F9, 0.92))
        let menu = LoomMenuPresenter(entries: LoomLinuxEditMenu.entries(enabled), style: style) { items in
            let content = LoomView(document: document, theme: dark ? .dark : .light, frame: .zero, trust: .app)
            content.runtime.set("items", items)
            return content
        }
        var picked: LoomEditCommands = []
        menu.onPick = { path in picked = LoomLinuxEditMenu.command(at: path.last ?? -1) }
        editMenu = menu
        defer { editMenu = nil }
        let event = LoomInputEvent(type: .rightMouseDown, locationInWindow: point, timestamp: ProcessInfo.processInfo.systemUptime, window: self)
        menu.show(event: event, from: view)
        while !menu.isClosed, native.isOpen, !menu.windows.isEmpty {
            Gtk.iterate(wait: true)
        }
        if !menu.isClosed { menu.close() }
        return picked
    }
}
