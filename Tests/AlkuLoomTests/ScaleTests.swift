import CAlkuMedia
import Foundation
import XCTest
@testable import AlkuLoom

/// The pictures FFmpeg scales stay inside the buffers they are given. On x86 swscale's fast paths write whole vectors, past
/// the end of a row without padding; once that corrupted the heap whenever a photo was sent.
final class ScaleTests: XCTestCase {
    func testFramesStayInsideTheirBuffer() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("scale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let guardBytes = 256
        for (width, height) in [(40, 30), (200, 120), (333, 217)] {
            var picture = [UInt8](repeating: 255, count: width * height * 4)
            for i in 0..<width * height { picture[i * 4] = 40; picture[i * 4 + 1] = 90; picture[i * 4 + 2] = 200 }
            // 4:2:0 and 4:4:4, which take different paths.
            let half = folder.appendingPathComponent("420.jpg").path, full = folder.appendingPathComponent("444.jpg").path
            XCTAssertEqual(am_write_jpeg(half, picture, Int32(width), Int32(height), 90), 0)
            XCTAssertEqual(am_jpeg_write(full, picture, Int32(width), Int32(height)), 0)
            for path in [half, full] {
                for (w, h) in [(width, height), (101, 67), (33, 21), (17, 11), (7, 5), (501, 333)] {
                    let decoder = try XCTUnwrap(am_decoder_open(path))
                    defer { am_decoder_close(decoder) }
                    var out = [UInt8](repeating: 0xA5, count: w * h * 4 + guardBytes)
                    XCTAssertGreaterThanOrEqual(am_decoder_next(decoder, Int32(w), Int32(h), &out), 0)
                    XCTAssertTrue(out.suffix(guardBytes).allSatisfy { $0 == 0xA5 }, "\(path) at \(w)×\(h) wrote past its end")
                    // Every pixel is there and has the colour, the last one too.
                    for pixel in [0, w * h / 2, w * h - 1] {
                        XCTAssertEqual(Double(out[pixel * 4]), 40, accuracy: 6, "\((path as NSString).lastPathComponent) \(width) as \(w)")
                        XCTAssertEqual(Double(out[pixel * 4 + 1]), 90, accuracy: 6)
                        XCTAssertEqual(Double(out[pixel * 4 + 2]), 200, accuracy: 6)
                        XCTAssertEqual(out[pixel * 4 + 3], 255)
                    }
                }
            }
        }
    }
}
