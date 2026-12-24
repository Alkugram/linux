#if canImport(LoomLinux)
import Foundation
import LoomLinux

extension LoomCoreImage {
    public convenience init?(encoded data: Data) {
        guard let decoded = ImageCodec.decode([UInt8](data)), let provider = LoomDataProvider(data: Data(decoded.bgra)), let space = LoomColorSpace(name: LoomColorSpace.sRGB) else { return nil }
        let info = LoomBitmapInfo(rawValue: LoomImageAlphaInfo.premultipliedFirst.rawValue | LoomBitmapInfo.byteOrder32Little.rawValue)
        self.init(width: decoded.width, height: decoded.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: decoded.width * 4, space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
#endif
