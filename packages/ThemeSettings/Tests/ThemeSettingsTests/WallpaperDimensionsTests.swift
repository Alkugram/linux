import Foundation
import XCTest
@testable import ThemeSettings

final class WallpaperDimensionsTests: XCTestCase {
    func testTheSizeFollowsTheScreensShape() {
        XCTAssertEqual(wallpaperDimensions(screen: CGSize(width: 2560, height: 1440)), CGSize(width: 1920, height: 1080))
        XCTAssertEqual(wallpaperDimensions(screen: CGSize(width: 1080, height: 1920)), CGSize(width: 1080, height: 1920))
        XCTAssertEqual(wallpaperDimensions(screen: CGSize(width: 5120, height: 1440)), CGSize(width: 1920, height: 800))
        XCTAssertEqual(wallpaperDimensions(screen: CGSize(width: 500, height: 2000)), CGSize(width: 960, height: 1920))
        XCTAssertEqual(wallpaperDimensions(screen: nil), CGSize(width: 1920, height: 1200))
        XCTAssertEqual(wallpaperDimensions(screen: .zero), CGSize(width: 1920, height: 1200))
    }
}
