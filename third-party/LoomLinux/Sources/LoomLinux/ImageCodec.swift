import CPango
import CPixbuf
import Foundation

public struct DecodedImage {
    public let width: Int
    public let height: Int
    public let bgra: [UInt8]
}

public enum ImageCodec {
    public static func decode(_ data: [UInt8]) -> DecodedImage? {
        guard !data.isEmpty, let loader = gdk_pixbuf_loader_new() else { return nil }
        defer { g_object_unref(loader) }
        let wrote = data.withUnsafeBufferPointer { gdk_pixbuf_loader_write(loader, $0.baseAddress, gsize($0.count), nil) }
        let closed = gdk_pixbuf_loader_close(loader, nil)
        guard wrote != 0, closed != 0, let pixbuf = gdk_pixbuf_loader_get_pixbuf(loader) else { return nil }
        let width = Int(gdk_pixbuf_get_width(pixbuf)), height = Int(gdk_pixbuf_get_height(pixbuf))
        let channels = Int(gdk_pixbuf_get_n_channels(pixbuf)), stride = Int(gdk_pixbuf_get_rowstride(pixbuf))
        let alpha = gdk_pixbuf_get_has_alpha(pixbuf) != 0
        guard width > 0, height > 0, gdk_pixbuf_get_bits_per_sample(pixbuf) == 8, channels >= 3, let pixels = gdk_pixbuf_read_pixels(pixbuf) else { return nil }
        var out = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let s = y * stride + x * channels, d = (y * width + x) * 4
                let a = alpha ? Int(pixels[s + 3]) : 255
                out[d] = UInt8((Int(pixels[s + 2]) * a + 127) / 255)
                out[d + 1] = UInt8((Int(pixels[s + 1]) * a + 127) / 255)
                out[d + 2] = UInt8((Int(pixels[s]) * a + 127) / 255)
                out[d + 3] = UInt8(a)
            }
        }
        return DecodedImage(width: width, height: height, bgra: out)
    }

    public static func png(bgra: [UInt8], width: Int, height: Int) -> [UInt8]? {
        guard let bitmap = Bitmap(bgra: bgra, width: width, height: height, stride: width * 4) else { return nil }
        return PNGWriter.encode(bitmap.surface)
    }
}
