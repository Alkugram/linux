import Foundation
import LoomCompiler
import LoomCore
import LoomPlatform
@_spi(LoomTools) import LoomUI
import LoomUILinux

var arguments = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
    return value
}
let dark = arguments.contains("--dark")
arguments.removeAll { $0 == "--dark" }
let shot = option("--shot")
let wait = option("--after").flatMap(Double.init) ?? 1
let width = option("--width").flatMap(Double.init) ?? 400
let height = option("--height").flatMap(Double.init) ?? 700
let tap = option("--tap")
let run = option("--run").flatMap(Double.init)
guard let path = arguments.first else {
    FileHandle.standardError.write(Data("usage: loomlinux page.loom [--dark] [--width 400] [--height 700] [--shot out.png [--after seconds]]\n".utf8))
    exit(2)
}

guard LoomLinuxDisplay.shared.start() else {
    FileHandle.standardError.write(Data("loomlinux: no display; set GDK_BACKEND=broadway or run under a desktop\n".utf8))
    exit(1)
}

let document: Document
do {
    let source = try String(contentsOfFile: path, encoding: .utf8)
    document = try LoomCompiler.compile(source, trust: .app)
} catch {
    FileHandle.standardError.write(Data("\(path): \(error)\n".utf8))
    exit(1)
}

let window = LoomLinuxWindow(title: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, size: CGSize(width: width, height: height))
let view = LoomView(document: document, theme: dark ? .dark : .light, frame: CGRect(origin: .zero, size: window.contentSize), trust: .app)
window.contentView = view
window.show()

if let tap {
    LoomLinuxDisplay.shared.iterate(for: 0.5)
    if let item = view.agentTree(limit: 5000).first(where: { $0["id"] as? String == tap }), let f = item["frame"] as? [Int], f.count == 4 {
        let point = CGPoint(x: Double(f[0]) + Double(f[2]) / 2, y: Double(f[1]) + Double(f[3]) / 2)
        for type in [LoomInputEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(LoomInputEvent(type: type, locationInWindow: point, timestamp: ProcessInfo.processInfo.systemUptime, window: window))
        }
    } else {
        FileHandle.standardError.write(Data("loomlinux: no element \(tap)\n".utf8))
    }
}

if let run {
    LoomLinuxDisplay.shared.iterate(for: run)
    print("\(window.frames) frames")
    exit(0)
}

if let count = option("--bench").flatMap(Int.init) {
    LoomLinuxDisplay.shared.iterate(for: 0.5)
    let start = Date()
    for _ in 0..<count { _ = window.snapshot() }
    print(String(format: "%.1f ms per frame", Date().timeIntervalSince(start) * 1000 / Double(count)))
    exit(0)
}

if let shot {
    LoomLinuxDisplay.shared.iterate(for: wait)
    guard let canvas = window.snapshot() else { exit(1) }
    try Data(canvas.png()).write(to: URL(fileURLWithPath: shot))
    print("\(shot): \(canvas.width)x\(canvas.height), \(window.frames) frames")
    window.close()
    exit(0)
}
LoomLinuxDisplay.shared.run()
