@testable import AlkuLoom
import Foundation
import XCTest

/// PIPVideoWindow's sizes and places.
final class MediaPipTests: XCTestCase {
    private let screen = CGSize(width: 1920, height: 1080), wide = CGSize(width: 1280, height: 720), tall = CGSize(width: 720, height: 1280)

    func testSizes() {
        XCTAssertEqual(MediaPip.size(wide, screen: screen), CGSize(width: 444, height: 250))
        XCTAssertEqual(MediaPip.size(tall, screen: screen), CGSize(width: 250, height: 444))
        XCTAssertEqual(MediaPip.size(wide, screen: CGSize(width: 500, height: 900)).height, 150)
        XCTAssertEqual(MediaPip.leastSize(wide), CGSize(width: 213, height: 120))
    }

    func testAWindowKeepsTheVideosShape() {
        XCTAssertEqual(MediaPip.shaped(CGSize(width: 640, height: 500), wide, screen: screen), CGSize(width: 640, height: 360))
        XCTAssertEqual(MediaPip.shaped(CGSize(width: 20, height: 20), wide, screen: screen), CGSize(width: 213, height: 120))
        XCTAssertEqual(MediaPip.shaped(CGSize(width: 9000, height: 20), wide, screen: screen), CGSize(width: 1920, height: 1080))
    }

    func testAWindowLetGoOutsideComesBack() {
        let all = CGRect(origin: .zero, size: screen)
        XCTAssertEqual(MediaPip.corner(CGRect(x: 1800, y: 100, width: 444, height: 250), screen: all), CGPoint(x: 1446, y: 100))
        XCTAssertEqual(MediaPip.corner(CGRect(x: -50, y: 1000, width: 444, height: 250), screen: all), CGPoint(x: 30, y: 800))
        XCTAssertEqual(MediaPip.corner(CGRect(x: 500, y: 300, width: 444, height: 250), screen: all), CGPoint(x: 500, y: 300))
    }
}
