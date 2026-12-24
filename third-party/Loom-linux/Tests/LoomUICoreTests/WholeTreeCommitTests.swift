import XCTest
@testable import LoomUICore

final class WholeTreeCommitTests: XCTestCase {
    /// New contents with actions off, and nothing else, still tell the window to draw.
    func testContentsAloneAskForAFrame() {
        let before = (LoomTransaction.didCommit, LoomCoreLayer.drawsWholeTree)
        defer { (LoomTransaction.didCommit, LoomCoreLayer.drawsWholeTree) = before }
        LoomTransaction.flush()
        var commits = 0
        LoomTransaction.didCommit = { commits += 1 }
        LoomCoreLayer.drawsWholeTree = true
        let layer = LoomCoreLayer()
        func change(_ body: () -> Void) {
            LoomTransaction.begin()
            LoomTransaction.setDisableActions(true)
            body()
            LoomTransaction.commit()
        }
        change { layer.contents = NSObject() }
        XCTAssertEqual(commits, 1)
        change { layer.opacity = 0.5 }
        XCTAssertEqual(commits, 2)
        change { layer.opacity = 0.5 }
        XCTAssertEqual(commits, 2, "nothing changed")
    }
}
