import Foundation
import LoomLinux
import LoomUI
import LoomUICore

/// Pictures made from other pictures: cut to a circle, or blurred for what is covered.
extension ChatHistoryLibrary {
    /// A picture's premultiplied BGRA pixels shrunk (box filter) and cropped to fill `w` × `h`.
    static func sampled(_ image: LoomCGImage, _ w: Int, _ h: Int) -> [UInt8]? {
        guard let data = image.dataProvider?.data, image.bitsPerPixel == 32, image.width > 0, image.height > 0,
              data.count >= image.bytesPerRow * image.height, w > 0, h > 0 else { return nil }
        let scale = min(Double(image.width) / Double(w), Double(image.height) / Double(h))
        let left = (Double(image.width) - Double(w) * scale) / 2, top = (Double(image.height) - Double(h) * scale) / 2
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let row = image.bytesPerRow, iw = image.width, ih = image.height
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for y in 0..<h {
                let y0 = max(0, min(ih - 1, Int(top + Double(y) * scale))), y1 = max(y0 + 1, min(ih, Int(top + Double(y + 1) * scale)))
                for x in 0..<w {
                    let x0 = max(0, min(iw - 1, Int(left + Double(x) * scale))), x1 = max(x0 + 1, min(iw, Int(left + Double(x + 1) * scale)))
                    // Eight samples a side are enough.
                    let dy = max(1, (y1 - y0) / 8), dx = max(1, (x1 - x0) / 8)
                    var sum = (0, 0, 0, 0), n = 0
                    for sy in stride(from: y0, to: y1, by: dy) {
                        for sx in stride(from: x0, to: x1, by: dx) {
                            let i = sy * row + sx * 4
                            sum.0 += Int(raw[i]); sum.1 += Int(raw[i + 1]); sum.2 += Int(raw[i + 2]); sum.3 += Int(raw[i + 3])
                            n += 1
                        }
                    }
                    let o = (y * w + x) * 4
                    out[o] = UInt8(sum.0 / n); out[o + 1] = UInt8(sum.1 / n); out[o + 2] = UInt8(sum.2 / n); out[o + 3] = UInt8(sum.3 / n)
                }
            }
        }
        return out
    }

    /// The middle of a picture in a circle, 148 pixels wide.
    static func roundImage(_ image: LoomCGImage) -> LoomCGImage? {
        let side = 148
        guard var pixels = sampled(image, side, side) else { return nil }
        let c = Double(side) / 2
        for y in 0..<side {
            for x in 0..<side {
                let a = max(0, min(1, c - hypot(Double(x) + 0.5 - c, Double(y) + 0.5 - c) + 0.5))
                if a >= 1 { continue }
                let i = (y * side + x) * 4
                for k in 0..<4 { pixels[i + k] = UInt8(Double(pixels[i + k]) * a) }
            }
        }
        return LoomCGImage.bgra(pixels, width: side, height: side)
    }

    /// What lies under the dust of a covered picture (SpoilerDust.swift): the picture blurred; nil stands for one not known at all.
    static func dustedImage(_ image: LoomCGImage?) -> LoomCGImage? {
        let long = 320
        var w = long, h = long * 3 / 4
        var base = [UInt8](repeating: 0, count: 0)
        if let image, let blurred = blurredImage(image) {
            w = blurred.width >= blurred.height ? long : max(1, long * blurred.width / blurred.height)
            h = blurred.width >= blurred.height ? max(1, long * blurred.height / blurred.width) : long
            guard let data = blurred.dataProvider?.data else { return nil }
            base = [UInt8](repeating: 0, count: w * h * 4)
            // Smoothly scaled up.
            for y in 0..<h {
                let fy = max(0, (Double(y) + 0.5) * Double(blurred.height) / Double(h) - 0.5), y0 = min(Int(fy), blurred.height - 1), y1 = min(y0 + 1, blurred.height - 1), ty = fy - Double(y0)
                for x in 0..<w {
                    let fx = max(0, (Double(x) + 0.5) * Double(blurred.width) / Double(w) - 0.5), x0 = min(Int(fx), blurred.width - 1), x1 = min(x0 + 1, blurred.width - 1), tx = fx - Double(x0)
                    for k in 0..<4 {
                        func at(_ px: Int, _ py: Int) -> Double { Double(data[(py * blurred.width + px) * 4 + k]) }
                        base[(y * w + x) * 4 + k] = UInt8((at(x0, y0) * (1 - tx) + at(x1, y0) * tx) * (1 - ty) + (at(x0, y1) * (1 - tx) + at(x1, y1) * tx) * ty)
                    }
                }
            }
        } else {
            base = [UInt8](repeating: 0, count: w * h * 4)
            for i in 0..<(w * h) { base[i * 4] = 0x4a; base[i * 4 + 1] = 0x46; base[i * 4 + 2] = 0x44; base[i * 4 + 3] = 255 }
        }
        return LoomCGImage.bgra(base, width: w, height: h)
    }

    /// A picture nobody can make out: 40 pixels on its long side, box-blurred three times (chatSecretPhoto's look).
    static func blurredImage(_ image: LoomCGImage) -> LoomCGImage? {
        let long = 40.0, k = long / Double(max(image.width, image.height, 1))
        let w = max(4, Int(Double(image.width) * k)), h = max(4, Int(Double(image.height) * k))
        guard var pixels = sampled(image, w, h) else { return nil }
        for _ in 0..<3 {
            var next = pixels
            for y in 0..<h {
                for x in 0..<w {
                    for channel in 0..<4 {
                        var sum = 0
                        for dy in -2...2 {
                            for dx in -2...2 { sum += Int(pixels[(max(0, min(h - 1, y + dy)) * w + max(0, min(w - 1, x + dx))) * 4 + channel]) }
                        }
                        next[(y * w + x) * 4 + channel] = UInt8(sum / 25)
                    }
                }
            }
            pixels = next
        }
        return LoomCGImage.bgra(pixels, width: w, height: h)
    }
}
