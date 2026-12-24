@testable import AlkuCore
@testable import AlkuLoom
import CAlkuMedia
import Foundation
import LoomCore
import TDClient
import XCTest

/// The avatar constructor: what it draws, the files it writes and where they go.
@MainActor
final class AvatarConstructorTests: SecurityTestCase {
    private let plain = AvatarScene.Back.gradient(top: 0x2060c0, bottom: 0x104080)

    func testFrame() {
        // 120 of the preview's 150 points at the most, half of that at the least.
        XCTAssertEqual(AvatarScene.frame(CGSize(width: 512, height: 512), side: 150, zoom: 1, x: 0, y: 0), CGRect(x: 15, y: 15, width: 120, height: 120))
        XCTAssertEqual(AvatarScene.frame(CGSize(width: 512, height: 512), side: 150, zoom: 0, x: 1, y: -1), CGRect(x: 90, y: 0, width: 60, height: 60))
        XCTAssertEqual(AvatarScene.frame(CGSize(width: 200, height: 100), side: 150, zoom: 1, x: 0, y: 0), CGRect(x: 15, y: 45, width: 120, height: 60))
    }

    func testMonogramAndEmojiAreJpegs() throws {
        for front in [AvatarScene.Front.text("AL"), .glyph("🐧")] {
            let photo = try XCTUnwrap(AvatarScene(front: front, back: plain).write())
            XCTAssertFalse(photo.isVideo)
            let (pixels, width, height) = try XCTUnwrap(StickerPixels.decode([UInt8](try Data(contentsOf: URL(fileURLWithPath: photo.path)))))
            XCTAssertEqual([width, height], [640, 640])
            func color(_ x: Int, _ y: Int) -> [Int] { (0..<3).map { Int(pixels[(y * width + x) * 4 + $0]) } }
            XCTAssertEqual(Double(color(5, 5)[0]), 0xc0, accuracy: 8)
            XCTAssertEqual(Double(color(5, 634)[0]), 0x80, accuracy: 8)
            // Something else than the background is in the middle.
            let drawn = stride(from: 160, to: 480, by: 4).contains { y in stride(from: 160, to: 480, by: 4).contains { x in color(x, y)[2] > 200 } }
            XCTAssertTrue(drawn, "\(front)")
        }
    }

    func testMovingStickerIsASilentVideo() throws {
        let path = try XCTUnwrap(AuthAnimationLayer.path("menu_smile"))
        let photo = try XCTUnwrap(AvatarScene(front: .sticker(path: path, size: CGSize(width: 512, height: 512), white: true), back: plain, zoom: 0.5, x: 0.2, y: 0).write())
        XCTAssertTrue(photo.isVideo)
        var info = am_file_info()
        XCTAssertEqual(am_probe(photo.path, &info), 0)
        XCTAssertEqual([info.width, info.height, info.has_video, info.has_audio], [640, 640, 1, 0])
        XCTAssertGreaterThan(info.duration, 0)
        XCTAssertLessThanOrEqual(info.duration, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: photo.still))
        XCTAssertEqual(photo.input()["@type"] as? String, "inputChatPhotoAnimation")
    }

    func testTheDemosStickers() throws {
        for name in ["login_airplane", "PlaneLogoPlain", "menu_smile"] {
            guard let path = AuthAnimationLayer.path(name) else { continue }
            XCTAssertNotNil(AvatarScene(front: .sticker(path: path, size: CGSize(width: 512, height: 512), white: false), back: plain).write(), name)
        }
    }

    func testRequestsAreTDLibs() throws {
        for photo in [PhotoFile(path: "/a.jpg"), PhotoFile(video: "/a.mp4", still: "/a.jpg")] {
            for request in [TDObject("setProfilePhoto", ["photo": photo.input(), "is_public": false]), TDObject("setChatPhoto", ["chat_id": 3001, "photo": photo.input(uploaded: 5)])] {
                XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [])
            }
        }
    }

    func testTheAccountsConstructorUploads() async throws {
        let answers = DemoSettings(server, account: account)
        answers.uploadStep = 0.01
        answers.begin()
        account.onRawUpdate = { [unowned self] update in settings.take(update) }
        settings.uploadPhoto(try XCTUnwrap(AvatarScene(front: .text("A"), back: plain).write()))
        await settle("the photo") { !server.requests("setProfilePhoto").isEmpty && settings.photoUpload == nil }
        XCTAssertEqual(server.requests("setProfilePhoto").first?.object("photo")?.type, "inputChatPhotoStatic")
    }
}
