import Foundation
import LoomPlatform
import LoomUI
import XCTest
@testable import AlkuLoom

/// One column, two, or two with the narrow list: the Mac's LoomSplitView rules (branch mac9-window).
final class WindowLayoutTests: XCTestCase {
    private func view() -> LoomCoreView { LoomCoreView(frame: .zero) }
    private func shell(folders: Bool = true, width: CGFloat = 1200) -> ShellView {
        let shell = ShellView(list: view(), header: view(), history: view(), input: view(), backdrop: { _ in self.view() }, border: "#000000", listColor: "#ffffff", chatColor: "#ffffff")
        shell.sidebar = (view(), view(), view())
        shell.showsSidebar = folders
        shell.listTop = view()
        shell.info = view()
        shell.trailing = (view(), view())
        shell.forum = (view(), view())
        shell.frame = CGRect(x: 0, y: 0, width: width, height: 800)
        return shell
    }
    private func resize(_ shell: ShellView, _ width: CGFloat) { shell.frame = CGRect(x: 0, y: 0, width: width, height: 800) }

    func testTheStateFollowsTheRoomBesideTheFolders() {
        XCTAssertEqual(SplitLayout(width: 740, folders: 90).state, .dual)
        XCTAssertEqual(SplitLayout(width: 739, folders: 90).state, .single)
        XCTAssertEqual(SplitLayout(width: 650).state, .dual)
        XCTAssertEqual(SplitLayout(width: 380).state, .single)
        XCTAssertEqual(SplitLayout(width: 1400, isCompact: true).state, .compact)
        XCTAssertEqual(SplitLayout(width: 460, folders: 90, isCompact: true).state, .compact)
    }

    func testTheLeastWindowIsTheMacs() {
        XCTAssertEqual(SplitLayout().minimumSize, CGSize(width: 380, height: 550))
        XCTAssertEqual(SplitLayout(folders: 90).minimumSize.width, 470)
        XCTAssertEqual(SplitLayout(folders: 90, isCompact: true).minimumSize.width, 540)
    }

    /// The topics and the emoji panel have one column: whichever was shown last.
    func testTheRightColumnHasOnePage() {
        let shell = shell(width: 1400)
        shell.trailingWidth = 358
        XCTAssertEqual(shell.chatFrame.maxX, 1042)
        shell.showsForum = true
        XCTAssertEqual(shell.chatFrame.maxX, 1042)
        XCTAssertEqual(shell.trailing?.panel.isHidden, true)
        XCTAssertEqual(shell.forum?.panel.isHidden, false)
        XCTAssertFalse(shell.showsPanel)
        // The emoji button brings the panel back over the topics.
        shell.raisePanel()
        XCTAssertTrue(shell.showsPanel)
        XCTAssertEqual(shell.trailing?.panel.isHidden, false)
        XCTAssertEqual(shell.forum?.panel.isHidden, true)
        shell.showsForum = false
        XCTAssertEqual(shell.trailing?.panel.isHidden, false)
        // A page over the chat covers what floats on it.
        XCTAssertFalse(shell.chatIsCovered)
        shell.detail = view()
        XCTAssertTrue(shell.chatIsCovered)
    }

    func testTheListGivesWayAndComesBack() {
        let shell = shell()
        shell.preferredListWidth = 500
        resize(shell, 900)
        XCTAssertEqual(shell.listWidth, 460)
        resize(shell, 600)
        XCTAssertEqual(shell.state, .single)
        // One column: the list 8 from the folders and from every edge.
        XCTAssertEqual(shell.listWidth, 494)
        XCTAssertEqual(shell.listX, 98)
        resize(shell, 1200)
        XCTAssertEqual(shell.listWidth, 500)
        XCTAssertEqual(shell.chatFrame, CGRect(x: 591, y: 0, width: 609, height: 800))
    }

    func testTheDividerSnaps() {
        var split = SplitLayout(width: 1200, folders: 90)
        split.drag(to: 502.4)
        XCTAssertEqual(split.listWidth, 412)
        split.drag(to: 1100)
        XCTAssertEqual(split.listWidth, 730)
        split.drag(to: 200)
        XCTAssertEqual(split.listWidth, 300)
        XCTAssertFalse(split.isCompact)
        split.drag(to: 100)
        XCTAssertEqual(split.listWidth, 90)
        split.drag(to: 99)
        XCTAssertTrue(split.isCompact)
        split.drag(to: 100)
        XCTAssertFalse(split.isCompact)
        XCTAssertEqual(split.listWidth, 300)
    }

    func testOneColumnShowsTheListOrTheChat() {
        let shell = shell(width: 500)
        XCTAssertTrue(shell.showsList)
        XCTAssertFalse(shell.list.isHidden)
        XCTAssertTrue(shell.history.isHidden)
        XCTAssertFalse(shell.input.frame.intersects(shell.bounds))
        shell.chatIsOpen = true
        XCTAssertTrue(shell.list.isHidden)
        XCTAssertTrue(shell.listTop!.isHidden)
        XCTAssertFalse(shell.history.isHidden)
        XCTAssertEqual(shell.history.frame, CGRect(x: 90, y: 0, width: 410, height: 800))
        XCTAssertFalse(shell.dividerContains(CGPoint(x: 500, y: 10)))
        resize(shell, 1200)
        XCTAssertFalse(shell.list.isHidden)
        XCTAssertFalse(shell.history.isHidden)
        shell.chatIsOpen = false
        resize(shell, 500)
        // A page takes the list's place too.
        shell.detail = view()
        XCTAssertTrue(shell.list.isHidden)
        XCTAssertEqual(shell.detail?.frame, CGRect(x: 90, y: 0, width: 410, height: 800))
    }

    func testThePageSlidesOverTheList() {
        XCTAssertEqual(PaneSlide.retreat(410), -137)
        XCTAssertEqual(PaneSlide.seconds(width: 800, leading: 240), 0.52, accuracy: 0.001)
        let slide = PaneSlide(), page = view(), list = view()
        var done = 0
        slide.after { done += 1 }
        XCTAssertEqual(done, 1, "nothing slides: at once")
        list.isHidden = true // as the layout with the page open has it
        slide.start(page: [page], list: [list], opening: true, room: 410, leading: 90)
        slide.after { done += 1 }
        XCTAssertFalse(list.isHidden, "it is still to be seen")
        list.isHidden = true
        slide.hold()
        XCTAssertFalse(list.isHidden)
        XCTAssertEqual(done, 1)
        slide.finish()
        XCTAssertTrue(list.isHidden)
        XCTAssertFalse(page.isHidden)
        XCTAssertEqual(done, 2)
    }

    func testTheProfileLiesOverTheChatWithoutRoom() {
        let shell = shell(width: 1400)
        shell.chatIsOpen = true
        shell.infoWidth = 380
        XCTAssertFalse(shell.infoCoversChat)
        XCTAssertEqual(shell.chatFrame.width, 1400 - 391 - 380)
        resize(shell, 1000)
        XCTAssertTrue(shell.infoCoversChat)
        XCTAssertEqual(shell.chatFrame.width, 609)
        XCTAssertEqual(shell.info?.frame, CGRect(x: 620, y: 0, width: 380, height: 800))
        XCTAssertFalse(shell.history.isHidden)
        XCTAssertTrue(shell.chatIsCovered)
        // Too little would be left of the chat: the profile is a page over it.
        resize(shell, 500)
        XCTAssertEqual(shell.info?.frame, CGRect(x: 90, y: 0, width: 410, height: 800))
        XCTAssertTrue(shell.history.isHidden)
        shell.infoWidth = 0
        XCTAssertFalse(shell.history.isHidden)
        XCTAssertFalse(shell.chatIsCovered)
    }

    func testTheEmojiPanelsColumnNeedsRoom() {
        let shell = shell(width: 1400)
        shell.chatIsOpen = true
        XCTAssertTrue(shell.fitsPanel)
        XCTAssertFalse(shell.showsPanel)
        shell.trailingWidth = 358
        XCTAssertTrue(shell.showsPanel)
        XCTAssertEqual(shell.chatFrame.maxX, 1042)
        XCTAssertEqual(shell.trailing?.panel.frame, CGRect(x: 1042, y: 8, width: 350, height: 784))
        // Folders 90, list 300, 1 between them, the chat's 380 and the column's 358.
        resize(shell, 1129)
        XCTAssertTrue(shell.showsPanel)
        resize(shell, 1128)
        XCTAssertFalse(shell.showsPanel)
        XCTAssertFalse(shell.fitsPanel)
        XCTAssertFalse(shell.chatIsCovered)
        XCTAssertEqual(shell.chatFrame.maxX, 1128)
        XCTAssertEqual(shell.trailing?.panel.isHidden, true)
        XCTAssertEqual(shell.trailing?.panel.frame.width, 350)
        resize(shell, 1400)
        XCTAssertTrue(shell.showsPanel)
        // Never beside the chat with the narrow list.
        shell.isCompact = true
        XCTAssertFalse(shell.showsPanel)
    }

    func testTheTopicsLieOverANarrowChat() {
        let shell = shell(folders: false, width: 380)
        shell.chatIsOpen = true
        shell.showsForum = true
        XCTAssertTrue(shell.forumCoversChat)
        XCTAssertEqual(shell.forum?.panel.frame, CGRect(x: 56, y: 8, width: 316, height: 784))
    }

    func testSplitChangesAreTold() {
        let shell = shell()
        var told: [SplitLayout.State] = []
        shell.onSplit = { told.append(shell.state) }
        resize(shell, 1100)
        resize(shell, 600)
        shell.isCompact = true
        shell.isCompact = false
        resize(shell, 1200)
        XCTAssertEqual(told, [.single, .compact, .single, .dual])
    }

    /// The rows become avatars in the pass that makes the list narrow, not some frames after it.
    func testTheNarrowListIsToldWithinThePass() {
        let shell = shell(), window = LoomWindow()
        window.isVisible = true
        window.contentView = shell
        resize(shell, 1400)
        var within: [Bool] = []
        shell.onSplit = { within.append(ResizePass.isRunning) }
        shell.dragDivider(to: 60)
        XCTAssertTrue(shell.isCompact)
        shell.dragDivider(to: 500)
        XCTAssertFalse(shell.isCompact)
        XCTAssertEqual(within, [true, true])
    }

    /// The chat's edge goes to the narrow list in steps, and a new window size in between puts it where it ends.
    func testTheChatsEdgeFollowsTheListInSteps() async throws {
        // Another test of this process may have left motion off, or held for a moment after a resize.
        let before = PlatformAccessibilitySettings.reduceMotion
        PlatformAccessibilitySettings.reduceMotion = false
        defer { PlatformAccessibilitySettings.reduceMotion = before }
        let shell = shell(), window = LoomWindow()
        window.isVisible = true
        window.contentView = shell
        resize(shell, 1400)
        shell.slides = { true }
        for _ in 0..<100 where Motion.isHeld { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(Motion.isHeld)
        let wide = shell.chatFrame.minX
        shell.dragDivider(to: 60)
        XCTAssertEqual(shell.listWidth, 90)
        XCTAssertEqual(shell.list.frame.width, 90)
        XCTAssertEqual(shell.chatFrame.minX, wide)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertLessThan(shell.chatFrame.minX, wide)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(shell.chatFrame.minX, shell.listX + 91)
        shell.dragDivider(to: 500)
        XCTAssertEqual(shell.list.layer?.zPosition, -1)
        resize(shell, 1300)
        XCTAssertEqual(shell.chatFrame.minX, shell.listX + shell.listWidth + 1)
        XCTAssertEqual(shell.list.layer?.zPosition, 0)
    }

    /// What belongs to the open chat leaves the screen with it: a page over it, a profile, the list alone.
    func testACoveredChatIsTold() {
        let shell = shell()
        resize(shell, 1400)
        shell.chatIsOpen = true
        var told: [Bool] = []
        shell.onCovered = { told.append(shell.chatIsCovered) }
        shell.detail = LoomCoreView(frame: .zero)
        shell.detail = nil
        XCTAssertEqual(told, [true, false])
        resize(shell, 600)
        shell.chatIsOpen = false
        XCTAssertEqual(told, [true, false, true])
    }

    /// A profile that slid over the chat left the composer hidden for good: a chat opened from it had neither field nor Join.
    func testTheComposerOutlivesTheSlide() {
        let slide = PaneSlide(), history = view(), input = view(), page = view()
        slide.keeps = input
        slide.start(page: [page], list: [history, input], opening: true, room: 600, leading: 300)
        slide.finish()
        XCTAssertTrue(history.isHidden)
        XCTAssertFalse(input.isHidden)
        XCTAssertFalse(page.isHidden)
    }
}
