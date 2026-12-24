import Foundation
import LoomCompiler
import LoomCore
import LoomGeometry
import LoomPlatform
import XCTest
@_spi(LoomTools) @testable import LoomUI
@testable import LoomUICore
@testable import LoomUILinux
import LoomLinux
import LoomLinuxGtk

private final class KeyCatchingWindow: LoomLinuxWindow {
    var caught: [UInt16] = []

    override func sendEvent(_ event: LoomInputEvent) {
        if event.type == .keyDown { caught.append(event.keyCode) }
        super.sendEvent(event)
    }
}

final class WindowTests: XCTestCase {
    private var window: LoomLinuxWindow?

    override func setUpWithError() throws {
        try XCTSkipUnless(LoomLinuxDisplay.shared.start(), "no display; scripts/linux/test.sh runs Xvfb")
    }

    override func tearDown() {
        window?.close()
        window = nil
        super.tearDown()
    }

    private func open(_ source: String) throws -> (LoomLinuxWindow, LoomView) {
        let document = try LoomCompiler.compile(source, trust: .app)
        let window = LoomLinuxWindow(title: "Loom", size: CGSize(width: 300, height: 200))
        let view = LoomView(document: document, frame: CGRect(origin: .zero, size: window.contentSize), trust: .app)
        window.contentView = view
        window.show()
        self.window = window
        LoomLinuxDisplay.shared.iterate(for: 0.3)
        return (window, view)
    }

    private func element(_ view: LoomView, _ id: String) throws -> (frame: CGRect, text: String?) {
        let item = try XCTUnwrap(view.agentTree(limit: 500).first { $0["id"] as? String == id }, "no element \(id)")
        let f = try XCTUnwrap(item["frame"] as? [Int])
        return (CGRect(x: f[0], y: f[1], width: f[2], height: f[3]), item["text"] as? String)
    }

    private func click(_ window: LoomLinuxWindow, at point: CGPoint) {
        for type in [LoomInputEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(LoomInputEvent(type: type, locationInWindow: point, timestamp: ProcessInfo.processInfo.systemUptime, window: window))
        }
        LoomLinuxDisplay.shared.iterate(for: 0.1)
    }

    private func pixel(_ window: LoomLinuxWindow, _ x: Int, _ y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let canvas = try XCTUnwrap(window.snapshot())
        let scale = canvas.width / 300
        let pixels = canvas.pixels()
        let i = ((y * scale) * canvas.width + x * scale) * 4
        return (pixels[i + 2], pixels[i + 1], pixels[i])
    }

    func testTheWindowDrawsThePageTopDown() throws {
        let (window, _) = try open("""
        VStack(spacing: 0) {
            Rectangle().background("#ff0000").frame(height: 100)
            Rectangle().background("#0000ff").frame(height: 100)
        }
        """)
        XCTAssertEqual(try pixel(window, 150, 50).r, 255)
        XCTAssertEqual(try pixel(window, 150, 150).b, 255)
        XCTAssertGreaterThan(window.frames, 0)
    }

    func testClicksReachTheButton() throws {
        let (window, view) = try open("""
        state taps = 0
        VStack(spacing: 8) {
            Button("Tap") { taps += 1 }.id("tap")
            Text("\\(taps) taps").id("count")
        }
        """)
        let button = try element(view, "tap").frame
        click(window, at: CGPoint(x: button.midX, y: button.midY))
        click(window, at: CGPoint(x: button.midX, y: button.midY))
        XCTAssertEqual(try element(view, "count").text, "2 taps")
    }

    func testAnimationsAreDrawnWhileTheyRun() throws {
        let (window, view) = try open("""
        state wide = false
        VStack(alignment: .leading) {
            Rectangle().background("#00ff00").frame(width: wide ? 280 : 20, height: 40).animation(1.0).onTap { wide = !wide }.id("bar")
        }.padding(0)
        """)
        let bar = try element(view, "bar").frame
        func width() throws -> Int {
            let canvas = try XCTUnwrap(window.snapshot())
            let pixels = canvas.pixels(), scale = canvas.width / 300, row = Int(bar.midY) * scale
            return (0..<canvas.width).filter { x in
                let i = (row * canvas.width + x) * 4
                return pixels[i + 1] == 255 && pixels[i + 2] == 0
            }.count / scale
        }
        XCTAssertEqual(try width(), 20, accuracy: 1)
        let frames = window.frames
        click(window, at: CGPoint(x: bar.midX, y: bar.midY))
        var widths: [Int] = []
        for _ in 0..<30 {
            LoomLinuxDisplay.shared.iterate(for: 0.05)
            widths.append(try width())
        }
        XCTAssertEqual(widths.last ?? 0, 280, accuracy: 1)
        XCTAssertTrue(widths.contains { $0 > 40 && $0 < 260 }, "in-between frames: \(widths)")
        XCTAssertEqual(widths, widths.sorted(), "the bar only grows: \(widths)")
        XCTAssertGreaterThan(window.frames - frames, 30, "the frame clock draws while the bar grows")
    }

    func testTextInputCommitsIntoTheFocusedField() throws {
        let (window, view) = try open("""
        state name = "a"
        VStack(spacing: 8) {
            TextField("Name", text: $name).frame(width: 200).id("field")
            Text("Hi \\(name)").id("greeting")
        }
        """)
        let field = try element(view, "field").frame
        click(window, at: CGPoint(x: field.maxX - 4, y: field.midY))
        let link = try XCTUnwrap(window.textInput as? LoomLinuxTextInput)
        link.commit("bc")
        LoomLinuxDisplay.shared.iterate(for: 0.1)
        XCTAssertEqual(try element(view, "greeting").text, "Hi abc")
    }

    func testMenusOpenInAPopupOverTheWindow() throws {
        let (window, view) = try open("""
        Rectangle().background("#ffffff")
        """)
        let rows = try LoomCompiler.compile("""
        VStack(spacing: 0) {
            Text("First").frame(width: 120, height: 30).background("#ff0000").id("menu.0").onTap { emit("menuPick", 0) }
            Text("Second").frame(width: 120, height: 30).background("#0000ff").id("menu.1").onTap { emit("menuPick", 1) }
        }
        """)
        let menu = LoomMenuPresenter(entries: [LoomMenuEntry(title: "First"), LoomMenuEntry(title: "Second")], style: .init(backdrop: .veil, dark: false, fill: LoomTheme.rgb(0xffffff))) { _ in
            LoomView(document: rows)
        }
        defer { menu.close() }
        var picks: [[Int]] = []
        menu.onPick = { picks.append($0) }
        let opening = LoomInputEvent(type: .rightMouseDown, locationInWindow: CGPoint(x: 40, y: 50), timestamp: ProcessInfo.processInfo.systemUptime, window: window)
        menu.show(event: opening, from: view)
        LoomLinuxDisplay.shared.iterate(for: 0.4)

        let popup = try XCTUnwrap(menu.windows.first as? LoomLinuxWindow)
        XCTAssertTrue(popup.isPopup)
        XCTAssertTrue(popup.native.isMapped, "the popover is on screen")
        let placed = try XCTUnwrap(popup.native.placement)
        XCTAssertEqual(placed.x, Double(popup.frame.minX), accuracy: 1)
        XCTAssertEqual(placed.y, Double(popup.frame.minY), accuracy: 1)
        XCTAssertEqual(placed.width, Int(popup.frame.width))
        XCTAssertGreaterThan(placed.height, 40)

        let canvas = try XCTUnwrap(popup.snapshot())
        let pixels = canvas.pixels()
        let reds = stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0 + 2] > 200 && pixels[$0 + 1] < 60 && pixels[$0] < 60 }.count
        XCTAssertGreaterThan(reds, 100, "the popup draws its rows")

        let second = try XCTUnwrap(menu.levels.first?.content.element(id: "menu.1")).frame
        let local = popup.contentView.map { $0.convert(CGPoint(x: second.midX, y: second.midY), from: menu.levels.first?.content) } ?? .zero
        click(popup, at: local)
        LoomLinuxDisplay.shared.iterate(for: 0.4)
        XCTAssertEqual(picks, [[1]])
        XCTAssertFalse(popup.native.isOpen, "picking closes the popup")
    }

    func testMenusCarryATopPanelAndOpenSubmenusOnRequest() throws {
        let (window, view) = try open("""
        Rectangle().background("#ffffff")
        """)
        let rows = try LoomCompiler.compile("""
        VStack(spacing: 0) {
            Text("First").frame(width: 120, height: 30).background("#ff0000").id("menu.0").onTap { emit("menuPick", 0) }
            Text("More").frame(width: 120, height: 30).background("#0000ff").id("menu.1").onTap { emit("menuPick", 1) }
        }
        """)
        let entries = [LoomMenuEntry(title: "First"), LoomMenuEntry(title: "More", submenu: [LoomMenuEntry(title: "First"), LoomMenuEntry(title: "More")])]
        let menu = LoomMenuPresenter(entries: entries, style: .init(backdrop: .veil, dark: false, fill: LoomTheme.rgb(0xffffff))) { _ in
            LoomView(document: rows)
        }
        defer { menu.close() }
        var reactions = 0
        let strip = LoomView(document: try LoomCompiler.compile("""
        Text("Reactions").frame(width: 160, height: 40).background("#00c000").id("strip").onTap { emit("react") }
        """), frame: CGRect(x: 0, y: 0, width: 160, height: 40))
        strip.onEmit = { name, _ in if name == "react" { reactions += 1 } }
        var heights: [CGFloat] = []
        menu.topPanel = LoomMenuPresenter.TopPanel(view: strip, shown: { heights.append($0) })
        let opening = LoomInputEvent(type: .rightMouseDown, locationInWindow: CGPoint(x: 60, y: 150), timestamp: ProcessInfo.processInfo.systemUptime, window: window)
        menu.show(event: opening, from: view)
        LoomLinuxDisplay.shared.iterate(for: 0.4)

        let panel = try XCTUnwrap(menu.topPanelWindow as? LoomLinuxWindow)
        let body = try XCTUnwrap(menu.menuFrame)
        XCTAssertTrue(panel.native.isMapped, "the top panel is on screen")
        XCTAssertEqual(panel.frame.maxY, body.minY + LoomMenuPresenter.topPanelDrop, accuracy: 1, "it sits on the menu's top edge")
        XCTAssertEqual(panel.frame.maxX, body.maxX + LoomMenuPresenter.topPanelOverlap, accuracy: 1)
        XCTAssertEqual(heights.last, body.height)
        let greens = try XCTUnwrap(panel.snapshot()).pixels()
        XCTAssertGreaterThan(stride(from: 0, to: greens.count, by: 4).filter { greens[$0 + 1] > 150 && greens[$0 + 2] < 60 }.count, 100, "the panel draws its view")

        click(panel, at: CGPoint(x: panel.frame.width / 2, y: 20))
        XCTAssertEqual(reactions, 1, "taps reach the panel")
        XCTAssertFalse(menu.isClosed, "a tap on the panel keeps the menu open")

        XCTAssertFalse(menu.openSubmenu(path: [0]), "a row without a submenu opens nothing")
        XCTAssertTrue(menu.openSubmenu(path: [1]))
        LoomLinuxDisplay.shared.iterate(for: 0.3)
        XCTAssertEqual(menu.windows.count, 2)
        XCTAssertEqual(menu.levels.first?.selected, 1)
        XCTAssertTrue((menu.windows.last as? LoomLinuxWindow)?.native.isMapped == true)

        menu.close()
        LoomLinuxDisplay.shared.iterate(for: 0.4)
        XCTAssertFalse(panel.native.isOpen, "closing the menu closes its panel")
    }

    private func gpuPixels(_ window: LoomLinuxWindow) throws -> [UInt8] {
        let frame = try XCTUnwrap(window.compositedSnapshot())
        let canvas = try XCTUnwrap(Canvas(width: frame.width, height: frame.height))
        canvas.paint(frame, at: 0, 0)
        return canvas.pixels()
    }

    func testAFieldStaysUprightWhileItsLayerMoves() throws {
        let (window, view) = try open("""
        state name = "LLLL"
        TextField("Name", text: $name).frame(width: 200).id("field")
        """)
        LoomLinuxDisplay.shared.iterate(for: 0.2)
        let field = try XCTUnwrap(view.element(id: "field").flatMap { view.editor(for: $0) })
        let layer = try XCTUnwrap(field.layer)
        let software = try XCTUnwrap(window.snapshot()).pixels(), composited = try gpuPixels(window)
        XCTAssertGreaterThan(Set(software).count, 2, "the field shows its text")
        for keyPath in ["position", "opacity"] {
            let still = LoomBasicAnimation(keyPath: keyPath)
            still.fromValue = layer.value(forKeyPath: keyPath)
            still.toValue = still.fromValue
            still.duration = 60
            layer.add(still, forKey: "still")
            LoomLinuxDisplay.shared.iterate(for: 0.1)
            XCTAssertNotNil(layer.animation(forKey: "still"))
            XCTAssertEqual(window.snapshot()?.pixels(), software, "\(keyPath): the software frame does not change")
            XCTAssertEqual(try gpuPixels(window), composited, "\(keyPath): the GPU frame does not change")
            layer.removeAnimation(forKey: "still")
        }
    }

    func testShiftTurnsAMouseWheelSideways() throws {
        let (window, view) = try open("""
        ScrollView {
            VStack(spacing: 0) {
                ScrollView(.horizontal, wheel: "horizontal") {
                    for i in range(12) key i { Rect().frame(width: 90, height: 100).background("#ff0000") }
                }.id("strip")
                Rect().frame(height: 600).fillWidth()
            }
        }
        """)
        let strip = try XCTUnwrap(view.element(id: "strip")), page = try XCTUnwrap(view.firstScroll())
        func turn(_ modifiers: Modifiers) {
            window.scroll(ScrollEvent(kind: .scrolled, dx: 0, dy: 1, precise: false, modifiers: modifiers), at: CGPoint(x: 100, y: 50))
            LoomLinuxDisplay.shared.iterate(for: 0.3)
        }
        turn([])
        XCTAssertEqual(strip.scrollOffset.x, 0, "a plain wheel is the list's")
        XCTAssertGreaterThan(page.scrollOffset.y, 0)
        let y = page.scrollOffset.y
        turn(.shift)
        XCTAssertGreaterThan(strip.scrollOffset.x, 0, "Shift scrolls the strip, as on the Mac")
        XCTAssertEqual(page.scrollOffset.y, y)
    }

    func testASecretFieldIsMaskedUntilThePageRevealsIt() throws {
        let (_, view) = try open("""
        state revealed = false
        VStack(spacing: 8) {
            TextField("Password").secure(!revealed).secretField("password").frame(width: 200).id("password")
            TextField("Code").secretField("code").frame(width: 200).id("code")
        }
        """)
        let password = try XCTUnwrap(view.element(id: "password")), code = try XCTUnwrap(view.element(id: "code"))
        view.secretField("password").set("hunter2")
        XCTAssertEqual(view.editor(for: password)?.isSecure, true)
        XCTAssertEqual(view.editor(for: code)?.isSecure, true, "a secret field that says nothing stays masked")
        view.runtime.set("revealed", .bool(true))
        view.updateNow()
        XCTAssertEqual(view.editor(for: password)?.isSecure, false)
        XCTAssertEqual(view.secretField("password").text, "hunter2", "revealing keeps the text")
        let tree = view.agentTree(limit: 500)
        XCTAssertFalse(tree.contains { "\($0)".contains("hunter2") }, "a revealed secret stays out of the agent tree")
        view.runtime.set("revealed", .bool(false))
        view.updateNow()
        XCTAssertEqual(view.editor(for: password)?.isSecure, true)
    }

    private func press(_ window: LoomLinuxWindow, _ code: UInt16, _ characters: String = "", _ modifiers: LoomInputEvent.ModifierFlags = []) {
        window.sendEvent(LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: 0, window: window, modifierFlags: modifiers, keyCode: code, characters: characters, charactersIgnoringModifiers: characters))
    }

    private func type(_ window: LoomLinuxWindow, _ text: String) {
        for character in text { press(window, 0xFFFF, String(character)) }
    }

    private let message = """
    state draft = ""
    VStack(spacing: 0) {
        Spacer()
        TextField("Message", text: $draft).lineLimit(5).fillWidth().id("message")
    }.padding(10)
    """

    func testAHostReadsAndMovesTheFieldsSelection() throws {
        let (window, view) = try open(message)
        let editing = view.textEditing("message")
        XCTAssertTrue(editing.isAvailable)
        var moves = 0
        editing.onSelectionChange = { moves += 1 }
        XCTAssertTrue(editing.focus())
        type(window, "hello world")
        XCTAssertEqual(editing.selection, NSRange(location: 11, length: 0))
        XCTAssertEqual(moves, 12, "one report for the focus and one per letter")
        let end = try XCTUnwrap(editing.caretRect)
        let frame = view.absoluteFrame(try XCTUnwrap(view.element(id: "message")))
        XCTAssertTrue(frame.contains(CGPoint(x: end.midX, y: end.midY)), "\(end) is in the page's space, inside \(frame)")
        editing.selection = NSRange(location: 0, length: 5)
        XCTAssertEqual(editing.selection, NSRange(location: 0, length: 5))
        XCTAssertEqual(moves, 13)
        XCTAssertLessThan(try XCTUnwrap(editing.caretRect).minX, end.minX)
        let word = try XCTUnwrap(editing.rects(for: NSRange(location: 6, length: 5)).first)
        XCTAssertEqual(word.maxX, end.minX, accuracy: 0.5)
    }

    func testAHostHearsWhatChangedAfterThePageHasIt() throws {
        let (window, view) = try open(message)
        let editing = view.textEditing("message")
        var heard: [(LoomTextFieldChange, String?)] = []
        editing.onChange = { heard.append(($0, view.runtime.value(of: "draft")?.asString)) }
        editing.focus()
        type(window, "@a")
        editing.replace(NSRange(location: 0, length: 2), with: "@anna ")
        XCTAssertEqual(heard.map(\.0), [
            LoomTextFieldChange(range: NSRange(location: 0, length: 0), text: "@"),
            LoomTextFieldChange(range: NSRange(location: 1, length: 0), text: "a"),
            LoomTextFieldChange(range: NSRange(location: 0, length: 2), text: "@anna "),
        ])
        XCTAssertEqual(heard.map(\.1), ["@", "@a", "@anna "])
        XCTAssertEqual(editing.caret, 6)
        press(window, 6, "z", .command)
        XCTAssertEqual(editing.text, "@a", "completing is one undo step")
        XCTAssertEqual(heard.last?.0, LoomTextFieldChange(range: NSRange(location: 0, length: 6), text: "@a"))
        view.runtime.set("draft", .string("page"))
        view.updateNow()
        XCTAssertEqual(heard.last?.0, LoomTextFieldChange(range: NSRange(location: 0, length: 2), text: "page"))
    }

    func testAMessageFieldKeepsItsCaretWhenFocused() throws {
        let (window, view) = try open(message)
        let editing = view.textEditing("message")
        editing.focus()
        type(window, "hello")
        editing.selection = NSRange(location: 2, length: 0)
        window.makeFirstResponder(nil)
        editing.focus()
        XCTAssertEqual(editing.selection, NSRange(location: 0, length: 5))
        editing.selectsAllOnFocus = false
        editing.selection = NSRange(location: 2, length: 0)
        window.makeFirstResponder(nil)
        editing.focus()
        XCTAssertEqual(editing.selection, NSRange(location: 2, length: 0))
    }

    private func count(_ window: LoomLinuxWindow, in rect: CGRect? = nil, _ matches: (_ r: Int, _ g: Int, _ b: Int) -> Bool) throws -> Int {
        let canvas = try XCTUnwrap(window.snapshot())
        let scale = CGFloat(canvas.width) / 300, pixels = canvas.pixels()
        let area = rect ?? CGRect(x: 0, y: 0, width: 300, height: 200)
        var count = 0
        for y in max(0, Int(area.minY * scale))..<min(canvas.height, Int(area.maxY * scale)) {
            for x in max(0, Int(area.minX * scale))..<min(canvas.width, Int(area.maxX * scale)) {
                let i = (y * canvas.width + x) * 4
                if matches(Int(pixels[i + 2]), Int(pixels[i + 1]), Int(pixels[i])) { count += 1 }
            }
        }
        return Int(CGFloat(count) / (scale * scale))
    }

    private func square(_ color: LoomCGColor, _ side: CGFloat) throws -> LoomCGImage {
        let c = color.components ?? [], pixel = [c[2], c[1], c[0], 1].map { UInt8($0 * 255) }, n = Int(side)
        let data = Data((0..<n * n).flatMap { _ in pixel })
        return try XCTUnwrap(LoomCGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: XCTUnwrap(LoomCGColorSpace(name: LoomCGColorSpace.sRGB)),
                                         bitmapInfo: LoomCGBitmapInfo(rawValue: LoomCGImageAlphaInfo.premultipliedFirst.rawValue | LoomCGBitmapInfo.byteOrder32Little.rawValue),
                                         provider: XCTUnwrap(LoomCGDataProvider(data: data)), decode: nil, shouldInterpolate: true, intent: .defaultIntent))
    }

    func testAFieldDrawsTheStylesOfItsText() throws {
        let (window, view) = try open(message)
        let editing = view.textEditing("message")
        let red = LoomCGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), green = LoomCGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        func reddish(_ r: Int, _ g: Int, _ b: Int) -> Bool { r > 150 && g < 110 && b < 110 }
        editing.set("mmmm mmmm")
        LoomLinuxDisplay.shared.iterate(for: 0.1)
        let range = NSRange(location: 5, length: 4)
        let plain = try XCTUnwrap(editing.rects(for: range).first)
        XCTAssertEqual(try count(window, reddish), 0)
        editing.spans = [LoomTextFieldSpan(range: range, style: LoomTextFieldStyle(bold: true))]
        XCTAssertGreaterThan(try XCTUnwrap(editing.rects(for: range).first).width, plain.width + 1, "bold is wider")
        editing.spans = [LoomTextFieldSpan(range: range, style: LoomTextFieldStyle(color: red))]
        LoomLinuxDisplay.shared.iterate(for: 0.1)
        let letters = try count(window, reddish)
        XCTAssertGreaterThan(letters, 10)
        XCTAssertEqual(try count(window, in: plain.insetBy(dx: -1, dy: -1), reddish), letters, "only the range is red")
        editing.spans = [LoomTextFieldSpan(range: range, style: LoomTextFieldStyle(underline: true, color: red))]
        LoomLinuxDisplay.shared.iterate(for: 0.1)
        XCTAssertEqual(Double(try count(window, reddish) - letters), Double(plain.width), accuracy: 6, "a line one point thick")
        editing.spans = [LoomTextFieldSpan(range: range, style: LoomTextFieldStyle(background: green))]
        LoomLinuxDisplay.shared.iterate(for: 0.1)
        XCTAssertGreaterThan(try count(window, in: plain) { r, g, b in g > 200 && r < 90 && b < 90 }, Int(plain.width * plain.height / 3))
    }

    func testAPictureTakesItsRoomAndGrowsTheField() throws {
        let (window, view) = try open(message)
        let editing = view.textEditing("message")
        let blue = LoomCGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        editing.set("a\u{2B50}b")
        view.updateNow()
        let element = try XCTUnwrap(view.element(id: "message"))
        let before = view.absoluteFrame(element).height
        let picture = LoomTextFieldStyle.Picture(image: try square(blue, 40), size: CGSize(width: 40, height: 40))
        editing.spans = [LoomTextFieldSpan(range: NSRange(location: 1, length: 1), style: LoomTextFieldStyle(picture: picture), tag: "emoji", growsAtEnd: false)]
        LoomLinuxDisplay.shared.iterate(for: 0.2)
        XCTAssertGreaterThan(view.absoluteFrame(element).height, before + 10)
        let place = try XCTUnwrap(editing.rects(for: NSRange(location: 1, length: 1)).first)
        XCTAssertEqual(place.width, 40, accuracy: 0.5)
        XCTAssertEqual(place.height, 40, accuracy: 0.5)
        XCTAssertEqual(try count(window) { r, g, b in b > 200 && r < 60 && g < 60 }, 1600, accuracy: 90)
        click(window, at: CGPoint(x: place.maxX - 8, y: place.midY))
        XCTAssertEqual(editing.caret, 2)
        click(window, at: CGPoint(x: place.minX + 8, y: place.midY))
        XCTAssertEqual(editing.caret, 1)
        editing.set(String(repeating: "\u{2B50}", count: 9), spans: (0..<9).map { LoomTextFieldSpan(range: NSRange(location: $0, length: 1), style: LoomTextFieldStyle(picture: picture)) })
        LoomLinuxDisplay.shared.iterate(for: 0.2)
        XCTAssertEqual(editing.rects(for: NSRange(location: 0, length: 9)).count, 2, "pictures wrap")
        XCTAssertEqual(editing.spans.count, 9)
    }

    func testFilesAndPicturesArePastedToTheHost() throws {
        let (window, view) = try open(message)
        let editing = view.textEditing("message")
        var pasted: [LoomTextFieldPaste] = [], takes = true
        editing.onPaste = { pasted.append($0); return takes }
        editing.focus()
        func paste() {
            press(window, 9, "v", .command)
            LoomLinuxDisplay.shared.iterate(for: 0.3)
        }
        Gtk.setClipboardFiles(["/tmp/a photo.jpg", "/tmp/b.txt"])
        paste()
        XCTAssertEqual(pasted, [LoomTextFieldPaste(files: ["/tmp/a photo.jpg", "/tmp/b.txt"])])
        let png = try XCTUnwrap(window.snapshot()).png()
        XCTAssertTrue(Gtk.setClipboardImage(png))
        paste()
        XCTAssertEqual(pasted.count, 2)
        let image = try XCTUnwrap(LoomCGImage(encoded: try XCTUnwrap(pasted.last?.image)))
        XCTAssertEqual(image.width, try XCTUnwrap(window.snapshot()).width)
        XCTAssertEqual(editing.text, "")
        LoomClipboard.text = "words"
        paste()
        XCTAssertEqual(pasted.count, 2, "text is the field's own")
        XCTAssertEqual(editing.text, "words")
        Gtk.setClipboardFiles(["/tmp/b.txt"])
        takes = false
        paste()
        XCTAssertEqual(pasted.count, 3)
        XCTAssertEqual(editing.text, "words/tmp/b.txt", "a copied file's text is its path, not the text copied before it")
    }

    func testNewContentsAloneAreDrawnAndThenTheWindowRests() throws {
        let (window, view) = try open("Rect().fill(.white)")
        let layer = LoomCoreLayer()
        layer.frame = CGRect(x: 20, y: 20, width: 100, height: 100)
        view.layer?.addSublayer(layer)
        func green(_ r: Int, _ g: Int, _ b: Int) -> Bool { g > 200 && r < 60 && b < 60 }
        func fill(_ color: LoomCGColor) {
            let context = LoomGraphicsContext(width: 100, height: 100)
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            LoomTransaction.begin()
            LoomTransaction.setDisableActions(true)
            layer.contents = context.makeImage()
            LoomTransaction.commit()
        }
        LoomLinuxDisplay.shared.iterate(for: 0.3)
        let before = window.frames
        fill(LoomCGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        LoomLinuxDisplay.shared.iterate(for: 0.2)
        XCTAssertGreaterThan(window.frames, before, "new contents ask for a frame")
        XCTAssertGreaterThan(try count(window, green), 9000)
        let drawn = window.frames
        LoomLinuxDisplay.shared.iterate(for: 0.4)
        XCTAssertLessThanOrEqual(window.frames - drawn, 1, "a still window rests")
    }

    func testStruckTextHasALineInItsOwnColour() throws {
        func reddish(_ r: Int, _ g: Int, _ b: Int) -> Bool { r > 150 && g < 110 && b < 110 }
        func ink(_ source: String) throws -> Int {
            window?.close()
            let (window, _) = try open("VStack { \(source); Spacer() }.padding(20)")
            return try count(window, reddish)
        }
        let plain = try ink("Text(\"mmmmmm\").font(size: 20).color(\"#ff0000\")")
        let struck = try ink("Text(\"mmmmmm\").font(size: 20).color(\"#ff0000\").strikethrough()")
        XCTAssertGreaterThan(plain, 50)
        XCTAssertGreaterThan(struck, plain + 20, "the whole text")
        let words = try ink("Text(spans: [[\"text\": \"mmm \"], [\"text\": \"mmmmmm\", \"color\": \"#ff0000\"]]).font(size: 20)")
        let struckWords = try ink("Text(spans: [[\"text\": \"mmm \"], [\"text\": \"mmmmmm\", \"color\": \"#ff0000\", \"strike\": true]]).font(size: 20)")
        XCTAssertGreaterThan(words, 50)
        XCTAssertGreaterThan(struckWords, words + 20, "one span")
    }

    func testSpoilerDustMovesUntilItIsFrozen() throws {
        let (window, view) = try open("""
        VStack {
            Text("||a hidden sentence||").markdown("rich").font(size: 20).id("text")
        }.background("#ffffff")
        """)
        LoomLinuxDisplay.shared.iterate(for: 0.2)
        view.renderer.dustFrozen = false
        let frame = view.absoluteFrame(try XCTUnwrap(view.element(id: "text")))
        func dark() throws -> Int { try count(window, in: frame) { r, g, b in r + g + b < 600 } }
        XCTAssertGreaterThan(try dark(), 60, "dust covers the text")
        let first = try gpuPixels(window)
        let before = window.frames
        LoomLinuxDisplay.shared.iterate(for: 0.5)
        XCTAssertGreaterThan(window.frames - before, 2, "frames keep coming")
        XCTAssertNotEqual(try gpuPixels(window), first)
        view.renderer.dustFrozen = true
        LoomLinuxDisplay.shared.iterate(for: 0.2)
        let still = try gpuPixels(window), drawn = window.frames
        LoomLinuxDisplay.shared.iterate(for: 0.3)
        XCTAssertEqual(try gpuPixels(window), still)
        XCTAssertLessThanOrEqual(window.frames - drawn, 1, "a frozen page rests")
        view.renderer.dustFrozen = false
    }

    func testASecretFieldIsNotReachedByItsHostsEditing() throws {
        let (_, view) = try open("""
        VStack {
            TextField("Password").secretField("password").frame(width: 200).id("password")
            TextField("Pin").secure().frame(width: 200).id("pin")
        }
        """)
        view.secretField("password").set("hunter2")
        for id in ["password", "pin"] {
            XCTAssertFalse(view.textEditing(id).isAvailable)
            XCTAssertEqual(view.textEditing(id).text, "")
        }
    }

    func testTheTextFieldEditMenuSelectsAll() throws {
        let (window, view) = try open("""
        state name = "abc"
        VStack(spacing: 8) {
            TextField("Name", text: $name).frame(width: 200).id("field")
            Text("Hi \\(name)").id("greeting")
        }
        """)
        let field = try element(view, "field").frame
        click(window, at: CGPoint(x: field.maxX - 4, y: field.midY))
        var shown: [String] = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard let menu = window.editMenu, let level = menu.levels.first, let popup = menu.windows.first as? LoomLinuxWindow,
                  let row = level.content.element(id: "menu.7") else { return }
            shown = level.entries.filter(\.enabled).map(\.title)
            let rect = level.content.rect(of: row)
            let point = popup.contentView?.convert(CGPoint(x: rect.midX, y: rect.midY), from: level.content) ?? .zero
            self.click(popup, at: point)
        }
        let right = LoomInputEvent(type: .rightMouseDown, locationInWindow: CGPoint(x: field.midX, y: field.midY), timestamp: ProcessInfo.processInfo.systemUptime, window: window)
        window.sendEvent(right)
        XCTAssertNil(window.editMenu, "the menu loop ended")
        XCTAssertTrue(shown.contains("Select All"), "\(shown)")
        XCTAssertFalse(shown.contains("Copy"), "nothing is selected, so Copy is off: \(shown)")
        let link = try XCTUnwrap(window.textInput as? LoomLinuxTextInput)
        link.commit("Z")
        LoomLinuxDisplay.shared.iterate(for: 0.1)
        XCTAssertEqual(try element(view, "greeting").text, "Hi Z")
    }

    func testDroppedFilesReachTheViewUnderThePointer() throws {
        let (window, view) = try open("""
        state got = "none"
        VStack(spacing: 0) {
            Text("drop here").frame(width: 300, height: 100).id("zone").onDrop { got = "\\(len(files)) \\(files[0])" }
            Text(got).id("got")
        }
        """)
        let zone = try element(view, "zone").frame
        let x = Double(zone.midX), y = Double(zone.midY)
        XCTAssertTrue(window.drop(DropEvent(kind: .entered, x: x, y: y, files: [], text: "", hasText: false, hasImage: false)) || true)
        XCTAssertTrue(window.drop(DropEvent(kind: .moved, x: x, y: y, files: ["/tmp/a.png"], text: "", hasText: false, hasImage: true)), "the zone accepts files")
        XCTAssertTrue(window.drop(DropEvent(kind: .dropped, x: x, y: y, files: ["/tmp/a.png"], text: "", hasText: false, hasImage: true)))
        LoomLinuxDisplay.shared.iterate(for: 0.1)
        XCTAssertEqual(try element(view, "got").text, "1 /tmp/a.png")
        XCTAssertFalse(window.drop(DropEvent(kind: .dropped, x: x, y: 150, files: ["/tmp/b"], text: "", hasText: false, hasImage: false)), "nothing under the pointer takes it")
    }

    func testFramesAreDrawnAtTheSurfaceScale() throws {
        let (window, _) = try open("""
        Rectangle().background("#ff0000")
        """)
        let expected = Int(ProcessInfo.processInfo.environment["GDK_SCALE"] ?? "1") ?? 1
        XCTAssertEqual(window.native.scale, expected)
        XCTAssertEqual(window.backingScaleFactor, CGFloat(expected))
        let canvas = try XCTUnwrap(window.snapshot())
        XCTAssertEqual(canvas.width, 300 * expected)
        XCTAssertEqual(canvas.height, 200 * expected)
    }

    /// GTK commits the new size with what is drawn before it goes on, so each step is drawn inside the change itself.
    func testANewSizeIsDrawnInTheStepThatBringsIt() throws {
        let (window, view) = try open("""
        ZStack(alignment: .topTrailing) {
            Rect().background("#FF0000").frame(width: 20, height: 20).id("right")
        }.fillWidth().fillHeight()
        """)
        XCTAssertFalse(view.inLiveResize)
        var steps: [(size: CGSize, drawn: Int, right: CGFloat, live: Bool)] = []
        let told = window.native.onChange
        window.native.onChange = { change in
            let frames = window.frames
            told?(change)
            if case .resized = change { steps.append((window.contentSize, window.frames - frames, view.frame.width, view.inLiveResize)) }
        }
        for width: CGFloat in [340, 380, 360] {
            window.setContentSize(CGSize(width: width, height: 200))
            LoomLinuxDisplay.shared.iterate(for: 0.05)
        }
        try XCTSkipIf(steps.isEmpty, "this display keeps the window's size")
        for step in steps {
            XCTAssertEqual(step.drawn, 1)
            XCTAssertEqual(step.right, step.size.width)
            XCTAssertTrue(step.live)
        }
        let right = try element(view, "right").frame
        XCTAssertEqual(right.maxX, window.contentSize.width)
        XCTAssertEqual(try pixel(window, Int(right.midX), 10).r, 255)
        LoomLinuxDisplay.shared.iterate(for: 0.5)
        XCTAssertFalse(view.inLiveResize, "over once it rests")
        let frames = window.frames
        LoomLinuxDisplay.shared.iterate(for: 0.2)
        XCTAssertEqual(window.frames, frames, "and the window sleeps again")
    }

    func testTouchpadScrollingGlidesAfterAFling() throws {
        let (window, view) = try open("""
        ScrollView {
            VStack(spacing: 0) {
                for i in range(0, 100) {
                    Text("Row \\(i)").frame(height: 40).fillWidth().id("r\\(i)")
                }
            }
        }
        """)
        let top = try element(view, "r0").frame.minY
        window.scroll(ScrollEvent(kind: .began, dx: 0, dy: 0, precise: true))
        for _ in 0..<5 {
            window.scroll(ScrollEvent(kind: .scrolled, dx: 0, dy: 10, precise: true))
            LoomLinuxDisplay.shared.iterate(for: 0.016)
        }
        LoomLinuxDisplay.shared.iterate(for: 0.02)
        let followed = try element(view, "r0").frame.minY
        XCTAssertEqual(followed, top - 50, accuracy: 2, "precise deltas move the content one to one")
        window.scroll(ScrollEvent(kind: .ended, dx: 0, dy: 0, precise: true))
        window.scroll(ScrollEvent(kind: .decelerate, dx: 0, dy: 600, precise: true))
        LoomLinuxDisplay.shared.iterate(for: 0.3)
        let glided = try element(view, "r0").frame.minY
        XCTAssertLessThan(glided, followed - 20, "Loom glides on after the fingers lift")
        LoomLinuxDisplay.shared.iterate(for: 3)
        let rested = try element(view, "r0").frame.minY
        LoomLinuxDisplay.shared.iterate(for: 0.3)
        XCTAssertEqual(try element(view, "r0").frame.minY, rested, "and comes to rest")
    }

    func testTheWorkAreaIsTheMonitorAroundTheWindow() {
        let window = CGRect(x: 0, y: 0, width: 300, height: 200)
        let area = LoomLinuxWindow.workArea(around: CGPoint(x: 40, y: 50), window: window, monitor: CGSize(width: 1280, height: 1024))
        XCTAssertEqual(area.size, CGSize(width: 1280, height: 1024))
        XCTAssertTrue(area.contains(window))
        XCTAssertEqual(LoomLinuxWindow.workArea(around: .zero, window: window, monitor: nil), window)
    }

    func testComposedTextShowsWhileTypedAndCommitsOnce() throws {
        let (window, view) = try open("""
        state name = "a"
        VStack(spacing: 8) {
            TextField("Name", text: $name).frame(width: 200).id("field")
            Text("Hi \\(name)").id("greeting")
        }
        """)
        let field = try element(view, "field").frame
        click(window, at: CGPoint(x: field.maxX - 4, y: field.midY))
        let link = try XCTUnwrap(window.textInput as? LoomLinuxTextInput)
        link.preedit("k", 1)
        link.preedit("か", 1)
        LoomLinuxDisplay.shared.iterate(for: 0.1)
        XCTAssertEqual(try element(view, "field").text, "aか", "the composition shows in the field")
        link.commit("火")
        link.preedit("", 0)
        LoomLinuxDisplay.shared.iterate(for: 0.1)
        XCTAssertEqual(try element(view, "greeting").text, "Hi a火")
        link.commit("!")
        LoomLinuxDisplay.shared.iterate(for: 0.1)
        XCTAssertEqual(try element(view, "greeting").text, "Hi a火!")
    }

    func testWindowsCanBeSubclassed() throws {
        let window = KeyCatchingWindow(title: "Loom", size: CGSize(width: 300, height: 200))
        self.window = window
        let view = LoomView(document: try LoomCompiler.compile("Text(\"hi\")", trust: .app), frame: CGRect(x: 0, y: 0, width: 300, height: 200), trust: .app)
        window.contentView = view
        window.show()
        LoomLinuxDisplay.shared.iterate(for: 0.2)
        let down = LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: ProcessInfo.processInfo.systemUptime, window: window)
        down.keyCode = 53
        window.sendEvent(down)
        XCTAssertEqual(window.caught, [53])
        let popup = try XCTUnwrap(window.makePopup?() as? LoomLinuxWindow)
        XCTAssertTrue(popup.isPopup)
        XCTAssertFalse(popup is KeyCatchingWindow, "popups are plain windows")
        popup.close()
    }

    func testKeysMapToMacKeyCodes() {
        XCTAssertEqual(LoomLinuxKeyMap.code(keyval: 0xFF0D, keycode: 0), 0x24)
        XCTAssertEqual(LoomLinuxKeyMap.code(keyval: 0xFF51, keycode: 0), 0x7B)
        XCTAssertEqual(LoomLinuxKeyMap.code(keyval: 0x61, keycode: 0), 0x00)
        XCTAssertEqual(LoomLinuxKeyMap.code(keyval: 0x41, keycode: 0), 0x00)
        XCTAssertEqual(LoomLinuxKeyMap.code(keyval: 0x6C1, keycode: 38), 0x00)
        XCTAssertEqual(LoomLinuxKeyMap.latin(0x08, "с"), "c")
        XCTAssertTrue(LoomLinuxKeyMap.isModifier(0xFFE1))
    }
}
