@testable import AlkuCore
import XCTest

final class QRCodeReaderTests: XCTestCase {
    private let link = "tg://login?token=AQJzcm9tIGEgdGVzdCwgbm90IGEgcmVhbCB0b2tlbiBhdCBhbGw"

    /// Draws a code into a picture: `place` maps a picture's point to the code's modules.
    private func picture(_ code: QRCode, _ width: Int, _ height: Int, logo: Int = 0, dark: Int = 20, light: Int = 235,
                         place: (Double, Double) -> (Double, Double)) -> [UInt8] {
        var gray = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var ink = 0
                for (dx, dy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                    let (mx, my) = place(Double(x) + dx, Double(y) + dy)
                    let i = Int(mx.rounded(.down)), j = Int(my.rounded(.down))
                    let start = (code.size - logo) / 2
                    if i >= start, j >= start, i < start + logo, j < start + logo { continue }
                    if code[i, j] { ink += 1 }
                }
                // A shadow over the right side.
                let base = light + (dark - light) * ink / 4
                gray[y * width + x] = UInt8(max(0, base - (x > width / 2 ? 30 : 0)))
            }
        }
        return gray
    }

    func testReadsWhatTheEncoderWrites() {
        for (text, correction) in [("A", QRCode.Correction.low), (link, .medium), (String(repeating: "длинный текст ", count: 30), .quartile), (link, .high)] {
            let code = QRCode.encode(text, correction: correction)!
            XCTAssertEqual(QRCodeReader.decode(modules: code.modules, version: code.version), text)
        }
    }

    func testScreenshotWithALogo() {
        let code = QRCode.encode(link, correction: .medium)!
        let gray = picture(code, 900, 600, logo: 7) { (($0 - 400) / 5.3, ($1 - 120) / 5.3) }
        XCTAssertEqual(QRCodeReader.read(gray: gray, width: 900, height: 600), link)
        XCTAssertEqual(QRCodeReader.read(gray: gray.map { 255 - $0 }, width: 900, height: 600), link, "light on dark")
    }

    func testPhotos() {
        let code = QRCode.encode(link, correction: .quartile)!
        for degrees in [4.0, 35, 90, 170, 250] {
            let a = degrees * .pi / 180
            let gray = picture(code, 700, 700, dark: 60, light: 200) { x, y in
                let px = x - 350, py = y - 350
                // Seen a little from the side.
                let w = 1 + px * 0.0003
                return ((px * cos(a) + py * sin(a)) / w / 9 + Double(code.size) / 2, (py * cos(a) - px * sin(a)) / w / 9 + Double(code.size) / 2)
            }
            XCTAssertEqual(QRCodeReader.read(gray: gray, width: 700, height: 700), link, "turned by \(degrees)°")
        }
    }

    func testNoCode() {
        XCTAssertNil(QRCodeReader.read(gray: [UInt8](repeating: 200, count: 10_000), width: 100, height: 100))
        var seed: UInt64 = 7
        let noise = (0..<40_000).map { _ -> UInt8 in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: seed >> 40) }
        XCTAssertNil(QRCodeReader.read(gray: noise, width: 200, height: 200))
    }
}
