@testable import AlkuLoom
import XCTest

final class VideoSpeedTests: XCTestCase {
    /// Two seconds of a 440 Hz tone.
    private let tone: [Int16] = (0..<96000).flatMap { i -> [Int16] in
        let v = Int16(12000 * sin(2 * Double.pi * 440 * Double(i) / 48000)); return [v, v]
    }

    private func frequency(_ samples: [Int16]) -> Double {
        let left = stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
        let rises = zip(left, left.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        return Double(rises) / (Double(left.count) / 48000)
    }

    func testSpeedChangesTheLengthAndKeepsThePitch() {
        // Off by the end, laid out at normal speed: at most 1824 input frames, less how far a piece (720, moved by up
        // to 384) runs past the wanted place.
        for rate in [0.2, 0.5, 1.5, 2, 2.5] {
            let out = SoundStretch.process(tone, rate: rate)
            XCTAssertEqual(Double(out.count / 2), 96000 / rate, accuracy: 1824 * abs(1 - 1 / rate) + 720 * abs(1 - rate) + 384, "length at \(rate)")
            XCTAssertEqual(frequency(out), 440, accuracy: 9, "pitch at \(rate)")
            // No clicks: neighbouring samples of this tone are never further apart than 700.
            let left = stride(from: 0, to: out.count, by: 2).map { Int(out[$0]) }
            XCTAssertLessThan(zip(left, left.dropFirst()).map { abs($0 - $1) }.max() ?? 0, 1400, "clicks at \(rate)")
        }
    }

    func testNormalSpeedLeavesTheSoundAlone() {
        XCTAssertEqual(SoundStretch.process(tone, rate: 1), tone)
    }

    func testTheSliderSticksToOneAndTheEnds() {
        XCTAssertEqual(MediaViewer.snappedRate(1.05), 1)
        XCTAssertEqual(MediaViewer.snappedRate(0.25), 0.2)
        XCTAssertEqual(MediaViewer.snappedRate(2.45), 2.5)
        XCTAssertEqual(MediaViewer.snappedRate(1.5), 1.5)
        XCTAssertEqual(MediaViewer.rateText(1.5), "1.5x")
    }
}
