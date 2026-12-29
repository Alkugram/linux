import AlkuGramBase
import Foundation
import LoomCore

extension AlkuGramIcon {
    static let image: LoomPixelImage? = {
        #if os(macOS)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info,
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        #else
        return LoomPixelImage(width: side, height: side, bytesPerRow: side * 4, pixels: pixels)
        #endif
    }()
}
