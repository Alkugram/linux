import Foundation
import XCTest
@testable import AlkuCore

final class ViewsTrackerTests: XCTestCase {
    let midnight = 1_798_243_200 // a local midnight stand-in, passed explicitly
    let hour = 3600

    func testPostedTodayCountsEveryView() {
        let tracker = ViewsTracker(url: nil)
        XCTAssertEqual(tracker.gain(chat: 1, message: 1, posted: midnight + hour, views: 23, now: midnight + 2 * hour, startOfDay: midnight), 23)
    }

    func testGainSinceTheSampleBeforeMidnight() {
        let tracker = ViewsTracker(url: nil)
        let posted = midnight - 30 * hour
        // First seen an hour before midnight: nothing known yet.
        XCTAssertNil(tracker.gain(chat: 1, message: 2, posted: posted, views: 16, now: midnight - hour, startOfDay: midnight - 24 * hour))
        // Five hours after midnight, 23: the count at midnight is taken a sixth of the way from 16 to 23 (17), as on the Mac.
        XCTAssertEqual(tracker.gain(chat: 1, message: 2, posted: posted, views: 23, now: midnight + 5 * hour, startOfDay: midnight), 6)
    }

    func testInterpolatesAcrossMidnight() {
        let tracker = ViewsTracker(url: nil)
        let posted = midnight - 50 * hour
        _ = tracker.gain(chat: 1, message: 3, posted: posted, views: 100, now: midnight - hour, startOfDay: midnight - 24 * hour)
        _ = tracker.gain(chat: 1, message: 3, posted: posted, views: 120, now: midnight + hour, startOfDay: midnight)
        // 110 at midnight (halfway), 130 now.
        XCTAssertEqual(tracker.gain(chat: 1, message: 3, posted: posted, views: 130, now: midnight + 2 * hour, startOfDay: midnight), 20)
    }

    func testUnknownUntilTenMinutesOfSamples() {
        let tracker = ViewsTracker(url: nil)
        let posted = midnight - 30 * hour
        XCTAssertNil(tracker.gain(chat: 1, message: 4, posted: posted, views: 50, now: midnight + hour, startOfDay: midnight))
        XCTAssertNil(tracker.gain(chat: 1, message: 4, posted: posted, views: 50, now: midnight + hour + 300, startOfDay: midnight))
        XCTAssertEqual(tracker.gain(chat: 1, message: 4, posted: posted, views: 55, now: midnight + hour + 700, startOfDay: midnight), 5)
        XCTAssertEqual(tracker.samples["1:4"]?.count, 2)
    }

    func testOldSamplesAreDropped() {
        let tracker = ViewsTracker(url: nil)
        let posted = midnight - 100 * hour
        for h in stride(from: 96, through: 0, by: -12) {
            _ = tracker.gain(chat: 1, message: 5, posted: posted, views: 100 - h, now: midnight - h * hour, startOfDay: midnight - 24 * hour)
        }
        let kept = tracker.samples["1:5"] ?? []
        XCTAssertEqual(kept.first?.t, midnight - 48 * hour)
    }

    func testSavesAndLoads() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("views-\(UUID().uuidString)/alkugram/views.json")
        let tracker = ViewsTracker(url: url)
        _ = tracker.gain(chat: 7, message: 8, posted: 0, views: 3)
        let data = try JSONEncoder().encode(tracker.samples)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        let again = ViewsTracker(url: url)
        _ = again.gain(chat: 9, message: 9, posted: 0, views: 1)
        XCTAssertEqual(again.samples["7:8"]?.first?.v, 3)
    }
}
