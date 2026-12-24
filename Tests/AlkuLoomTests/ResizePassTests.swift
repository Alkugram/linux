@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient
import XCTest

/// A new window size reaches the header, the history, the composer and the round buttons before the change of the frame
/// returns, and nothing is on its way there (ResizePass.swift): the chat's right side stays with the window's.
@MainActor
final class ResizePassTests: XCTestCase {
    private var window: LoomWindow!
    private var account: Account!
    private var history: ChatHistoryLibrary!
    private var pane: ChatPaneLibrary!
    private var header: LoomView!, list: LoomView!, input: LoomView!, down: LoomView!
    private var shell: ShellView!
    private var published = 0

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("resize-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        for update in Demo.updates() { account.store.apply(update) }
        for message in Demo.messages() { account.history.insert([message]) }
        let palette = try XCTUnwrap(Palette.builtIn("day")), strings = Strings.shared
        let theme = AppTheme(palette: palette, scale: 1).loomTheme, avatars = Avatars(account: account, palette: palette, scale: 1)
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: strings)
        history.loadsFromServer = false
        pane = ChatPaneLibrary(account: account, avatars: avatars, strings: strings)
        let libraries = Screens.declarations(["motion", "ui", "chatHistoryDrawn", "chatPane", "chatKeyboard"])
        history.install(into: libraries)
        pane.install(into: libraries)
        var context = LoomUIContext(theme: theme, localize: { strings($0) })
        context.libraries = libraries
        func make(_ name: String, _ texts: LoomHostText? = nil) throws -> LoomView {
            let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: theme, environment: AppEnvironment(strings: strings), frame: .zero,
                                native: context, trust: .app, hostTextRegistry: texts)
            view.install(libraries: libraries)
            return view
        }
        (header, list) = (try make("alkugram.chat.header"), try make("chat.history.list.drawn", history.texts.registry))
        (input, down) = (try make("alkugram.chat.input"), try make("alkugram.chat.down"))
        shell = ShellView(list: LoomCoreView(frame: .zero), header: header, history: list, input: input, backdrop: { _ in LoomCoreView(frame: .zero) },
                          border: "#000000", listColor: "#ffffff", chatColor: "#ffffff")
        shell.overlays = [down]
        // As main.swift ties them.
        shell.onHistoryWidth = { [unowned self] width in
            history.width = width
            for view in [input, header] { view?.runtime.set("w", .double(Double(width))) }
            pane.setHeaderWidth(Double(width))
        }
        shell.onChatSize = { [unowned self] _ in
            let chat = shell.chatFrame
            down.runtime.set("w", .double(Double(shell.bounds.width)))
            down.runtime.set("h", .double(Double(shell.bounds.height)))
            down.runtime.set("b", .record(["show": .bool(true), "x": .double(Double(chat.maxX - 64)), "y": .double(Double(chat.maxY - 134)), "count": .string("3")]))
        }
        history.onRows = { [unowned self] rows in published += 1; list.runtime.set("rows", rows) }
        shell.frame = CGRect(x: 0, y: 0, width: 1112, height: 823)
        history.show(3001)
        pane.show(3001)
        shell.chatIsOpen = true
        window = LoomWindow()
        window.isVisible = true
        window.contentView = shell
        shell.frame = CGRect(x: 0, y: 0, width: 1112, height: 823)
        await turn()
    }

    /// Lets the main queue do what waits on it.
    private func turn() async { try? await Task.sleep(nanoseconds: 80_000_000) }

    private func right(_ view: LoomView, _ id: String) throws -> CGFloat {
        let element = try XCTUnwrap(view.element(id: id), id)
        return shell.bounds.width - view.convert(view.absoluteFrame(element), to: shell).maxX
    }

    /// The right-hand insets, those that tell how each element is drawn: by its layer if it has one of its own.
    private func insets() throws -> [String: CGFloat] {
        let mine = try XCTUnwrap(account.history.messages(3001).last { !$0.isIncoming && !$0.isService && $0.contentType == "messageText" })
        guard case let .record(row)? = history.presentations[try XCTUnwrap(history.rows(forMessage: mine.id).first)] else { throw XCTSkip("no row") }
        let end = try XCTUnwrap(row["x"]?.asDouble) + (try XCTUnwrap(row["w"]?.asDouble))
        return ["voice": try right(input, "voice"), "glass.voice": try right(input, "glass.voice"), "more": try right(header, "cluster.more"),
                "down": try right(down, "chat.down"), "bubble": shell.chatFrame.width - CGFloat(end)]
    }

    private func moves(_ layer: LoomCALayer?) -> [String] {
        guard let layer else { return [] }
        return (layer.animationKeys() ?? []).filter(ResizePass.moves) + (layer.sublayers ?? []).flatMap(moves)
    }

    func testTheRightSideIsWithTheNewWidthBeforeTheChangeReturns() async throws {
        let before = try insets()
        XCTAssertEqual(before["voice"], 12)
        XCTAssertEqual(before["down"], 0)
        for width: CGFloat in [1111, 1040, 962, 1500, 700, 520, 1112] {
            shell.frame = CGRect(x: 0, y: 0, width: width, height: 823)
            XCTAssertEqual(try insets(), before, "\(width)")
            XCTAssertEqual(moves(shell.layer), [], "\(width)")
            for view in [header, list, input, down] { XCTAssertFalse(try XCTUnwrap(view).runtime.hasPendingChanges, "\(width)") }
            XCTAssertEqual(history.width, shell.chatFrame.width)
        }
        await turn()
        XCTAssertEqual(try insets(), before, "nothing follows later")
    }

    func testAColumnBesideTheChatTakesItsRoomInOnePass() throws {
        let before = try insets()
        ResizePass.run(in: shell) { shell.infoWidth = 320 }
        XCTAssertEqual(try insets()["voice"], 332)
        XCTAssertEqual(try insets()["bubble"], before["bubble"])
        XCTAssertEqual(moves(shell.layer), [])
    }

    func testAPageInTheChatsPlaceStandsBelowThePlayer() {
        let page = LoomCoreView()
        shell.info = page
        shell.infoIsPage = true
        shell.infoWidth = 320
        shell.playerHeight = 52
        XCTAssertEqual(page.frame.minY, 52)
        XCTAssertEqual(page.frame.maxY, shell.bounds.height)
        shell.playerHeight = 0
        XCTAssertEqual(page.frame.minY, 0)
    }

    func testEachStepMakesTheRowsOnce() {
        let before = published
        for width: CGFloat in [1100, 1090, 1080] { shell.frame.size.width = width }
        XCTAssertEqual(published - before, 3)
        shell.frame.size.height = 700
        XCTAssertEqual(published - before, 3, "a height alone changes no row")
    }

    /// A pass ends the moves it starts, whoever started them, and nothing else.
    func testOnlyWhatAResizeStartsIsEnded() {
        let running = LoomCALayer(), carried = LoomCALayer()
        for layer in [running, carried] { shell.layer?.addSublayer(layer) }
        func add(_ keys: [String], to layer: LoomCALayer) {
            for key in keys {
                let animation = LoomCABasicAnimation(keyPath: key.hasPrefix("appear") ? "opacity" : key)
                animation.duration = 5
                layer.add(animation, forKey: key)
            }
        }
        add(["position", "appear"], to: running)
        let size = shell.onChatSize
        shell.onChatSize = { size?($0); add(["position", "bounds", "appear", "opacity"], to: carried) }
        shell.frame.size.width = 1000
        XCTAssertEqual(Set(running.animationKeys() ?? []), ["position", "appear"], "ran before: goes on")
        XCTAssertEqual(carried.animationKeys() ?? [], ["opacity"], "a colour or a fade of its own goes on, a move does not")

        // A column that opens is no new window size: what comes with it may fade in.
        carried.removeAllAnimations()
        ResizePass.run(in: shell) { add(["position", "appear"], to: carried) }
        XCTAssertEqual(carried.animationKeys() ?? [], ["appear"])

        // Outside of a pass every move is wanted.
        carried.removeAllAnimations()
        add(["position"], to: carried)
        XCTAssertEqual(carried.animationKeys() ?? [], ["position"])
        for layer in [running, carried] { layer.removeFromSuperlayer() }
    }

    private func resting(_ width: CGFloat) async {
        shell.frame = CGRect(x: 0, y: 0, width: width, height: 823)
        let at = shell.chatFrame
        // Longer than a slide (0.52 s) and a column's 0.2 s: nothing that was on its way moves the panes afterwards.
        try? await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(shell.chatFrame, at, "\(width)")
    }

    /// The emoji panel's column comes in 0.2 seconds; a new window size in between puts it where it ends.
    func testAResizeWhileTheColumnComesOrGoesEndsRight() async throws {
        try XCTSkipUnless(Motion.allowed)
        let fill = LoomCoreView(frame: .zero), panel = LoomCoreView(frame: .zero)
        shell.trailing = (fill, panel)
        shell.frame.size.width = 1500
        shell.slides = { true }
        try await Task.sleep(nanoseconds: 300_000_000) // the hold after a resize
        shell.trailingWidth = ShellView.panelWidth
        XCTAssertGreaterThan(shell.chatFrame.maxX, 1500 - ShellView.panelWidth, "it is on its way")
        await resting(1480)
        XCTAssertEqual(shell.chatFrame.maxX, 1480 - ShellView.panelWidth)
        XCTAssertEqual(fill.frame.maxX, 1480)
        XCTAssertEqual(try insets()["voice"], 12 + ShellView.panelWidth)
        shell.trailingWidth = 0
        XCTAssertLessThan(shell.chatFrame.maxX, 1480, "it is on its way")
        await resting(1460)
        XCTAssertEqual(shell.chatFrame.maxX, 1460)
        XCTAssertTrue(fill.isHidden)
        XCTAssertEqual(try insets()["voice"], 12)
        XCTAssertEqual(moves(shell.layer), [])
    }

    /// The same for the profile's page, which slides over the chat.
    func testAResizeWhileTheProfilesPageSlidesEndsRight() async throws {
        try XCTSkipUnless(Motion.allowed)
        let info = LoomCoreView(frame: .zero)
        shell.info = info
        shell.infoIsPage = true
        shell.slides = { true }
        try await Task.sleep(nanoseconds: 300_000_000)
        func slides() -> Bool { info.layer?.animation(forKey: "pane-slide") != nil }
        shell.infoWidth = 380
        XCTAssertTrue(slides())
        await resting(1000)
        XCTAssertFalse(slides())
        XCTAssertEqual(info.frame, shell.chatFrame)
        XCTAssertEqual(info.frame.maxX, 1000)
        XCTAssertTrue(list.isHidden)
        shell.infoWidth = 0
        XCTAssertTrue(slides())
        await resting(1040)
        XCTAssertFalse(slides())
        XCTAssertTrue(info.isHidden)
        XCTAssertFalse(list.isHidden)
        XCTAssertEqual(try insets()["voice"], 12)
        XCTAssertEqual(moves(shell.layer), [])
    }

    func testAModelWaitsForTheMainQueueOutsideOfAPass() async {
        let before = published
        history.setNeedsUpdate()
        history.setNeedsUpdate()
        XCTAssertEqual(published, before)
        await turn()
        XCTAssertEqual(published, before + 1)
    }
}
