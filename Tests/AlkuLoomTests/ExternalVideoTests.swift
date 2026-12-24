@testable import AlkuLoom
import Foundation
import TDClient
import XCTest

final class ExternalVideoTests: XCTestCase {
    private func preview(_ url: String, _ site: String, picture: Bool = true) -> TDObject {
        var type: [String: Any] = ["@type": "linkPreviewTypeEmbeddedVideoPlayer", "url": "https://elsewhere.example/embed", "width": 1280, "height": 720, "duration": 5]
        if picture { type["thumbnail"] = ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": 320, "height": 180, "photo": ["@type": "file", "id": 5]]]] as [String: Any] }
        return TDObject(["@type": "linkPreview", "url": url, "site_name": site, "title": "A \"title\" <b>", "type": type])
    }

    func testOnlyTheVideosNumberIsTakenFromAnAddress() {
        for url in ["https://www.youtube.com/watch?v=abcDEF_-123&list=x", "https://youtu.be/abcDEF_-123?si=tracking", "youtube.com/shorts/abcDEF_-123", "https://m.youtube.com/live/abcDEF_-123"] {
            XCTAssertEqual(ExternalVideo(preview(url, "YouTube"))?.id, "abcDEF_-123", url)
        }
        for url in ["https://youtube.com.example.org/watch?v=abcDEF_-123", "https://www.youtube.com/watch?v=\"><script>", "https://www.youtube.com/@channel", "javascript://youtube.com/watch?v=abcDEF_-123", "https://www.youtube.com/watch?v=short"] {
            XCTAssertNil(ExternalVideo(preview(url, "YouTube")), url)
        }
        let vimeo = ExternalVideo(preview("https://vimeo.com/123456789/abcdef1234#t=90s", "Vimeo"))
        XCTAssertEqual(vimeo?.player, "https://player.vimeo.com/video/123456789?autoplay=1&dnt=1&h=abcdef1234#t=90s")
        XCTAssertEqual(ExternalVideo(preview("https://vimeo.com/channels/staffpicks/123456789", "Vimeo"))?.id, "123456789")
    }

    /// ExternalVideoLoader.isPlayable: the two sites, with a picture.
    func testWhichPreviewsPlay() {
        XCTAssertNil(ExternalVideo(preview("https://youtu.be/abcDEF_-123", "YouTube", picture: false)))
        XCTAssertNil(ExternalVideo(preview("https://youtu.be/abcDEF_-123", "Dailymotion")))
    }

    func testTime() {
        XCTAssertEqual(["90", "90s", "1m30s", "1h2m3s", "", "x1"].map(ExternalVideo.seconds), [90, 90, 90, 3723, 0, 0])
        XCTAssertTrue(ExternalVideo(preview("https://youtu.be/abcDEF_-123?t=1m5s", "YouTube"))!.player.hasSuffix("&start=65"))
    }

    func testThePage() {
        let video = ExternalVideo(preview("https://youtu.be/abcDEF_-123", "YouTube"))!
        let page = video.html()
        XCTAssertTrue(page.contains("src=\"https://www.youtube-nocookie.com/embed/abcDEF_-123?autoplay=1&amp;"))
        XCTAssertFalse(page.contains("<b>"))
        XCTAssertFalse(page.contains("elsewhere"))
        XCTAssertFalse(page.contains("allow-top-navigation"))
        // Demo mode's names no site at all.
        let stand = video.html(inside: ExternalVideo.stand)
        XCTAssertFalse(stand.contains("https://"))
        XCTAssertTrue(stand.contains("srcdoc="))
    }

    func testWindow() {
        XCTAssertEqual(ExternalVideo.windowSize(CGSize(width: 1280, height: 720), screen: CGSize(width: 1920, height: 1080)), CGSize(width: 960, height: 540))
        XCTAssertEqual(ExternalVideo.windowSize(CGSize(width: 720, height: 1280), screen: CGSize(width: 1000, height: 1000)).height, 800)
    }
}
