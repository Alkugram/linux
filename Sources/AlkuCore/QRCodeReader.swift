import Foundation

/// Reads a QR code out of a picture (a screenshot or a photo of another device's sign-in code), on the device: the link
/// in it signs someone in, so it goes to nobody but TDLib. Finds the three corner squares, straightens the code with
/// the fourth (alignment) square, and repairs what a logo covers with the code's own Reed–Solomon codewords.
public enum QRCodeReader {
    /// The text of the code in a grey picture (0 black … 255 white, row by row); nil without a readable one.
    public static func read(gray: [UInt8], width: Int, height: Int) -> String? {
        guard width >= 21, height >= 21, gray.count >= width * height else { return nil }
        let bitmap = Bitmap(gray, width, height)
        return read(bitmap) ?? read(bitmap.inverted())
    }

    /// The same for a BGRA picture; clear pixels count as white. Large photos are read smaller too.
    public static func read(bgra: [UInt8], width: Int, height: Int) -> String? {
        guard bgra.count >= width * height * 4 else { return nil }
        var gray = [UInt8](repeating: 0, count: width * height)
        for i in 0..<width * height {
            let light = (Int(bgra[i * 4]) * 29 + Int(bgra[i * 4 + 1]) * 150 + Int(bgra[i * 4 + 2]) * 77) >> 8
            gray[i] = UInt8(min(255, light + 255 - Int(bgra[i * 4 + 3])))
        }
        var (w, h) = (width, height)
        while true {
            if max(w, h) <= 2400, let text = read(gray: gray, width: w, height: h) { return text }
            guard max(w, h) > 700 else { return nil }
            var half = [UInt8](repeating: 0, count: (w / 2) * (h / 2))
            for y in 0..<h / 2 {
                for x in 0..<w / 2 {
                    let i = y * 2 * w + x * 2
                    half[y * (w / 2) + x] = UInt8((Int(gray[i]) + Int(gray[i + 1]) + Int(gray[i + w]) + Int(gray[i + w + 1])) / 4)
                }
            }
            (gray, w, h) = (half, w / 2, h / 2)
        }
    }

    // MARK: Picture

    private struct Point { var x: Double, y: Double }

    private struct Bitmap {
        let width: Int, height: Int
        var dark: [Bool]

        /// Dark is darker than the mean of the surroundings, so that a shadow over a photo does not matter; where the
        /// surroundings are even, than the middle of the picture's range.
        init(_ gray: [UInt8], _ width: Int, _ height: Int) {
            self.width = width
            self.height = height
            var sums = [Int](repeating: 0, count: (width + 1) * (height + 1))
            var low = 255, high = 0
            for y in 0..<height {
                var row = 0
                for x in 0..<width {
                    let value = Int(gray[y * width + x])
                    row += value
                    low = min(low, value)
                    high = max(high, value)
                    sums[(y + 1) * (width + 1) + x + 1] = sums[y * (width + 1) + x + 1] + row
                }
            }
            let radius = max(8, min(width, height) / 12), middle = (low + high) / 2, even = max(10, (high - low) / 8)
            dark = [Bool](repeating: false, count: width * height)
            for y in 0..<height {
                let y0 = max(0, y - radius), y1 = min(height, y + radius + 1)
                for x in 0..<width {
                    let x0 = max(0, x - radius), x1 = min(width, x + radius + 1)
                    let sum = sums[y1 * (width + 1) + x1] - sums[y0 * (width + 1) + x1] - sums[y1 * (width + 1) + x0] + sums[y0 * (width + 1) + x0]
                    let mean = sum / ((y1 - y0) * (x1 - x0)), value = Int(gray[y * width + x])
                    dark[y * width + x] = abs(mean - value) < even ? value < middle && mean < middle : value < mean
                }
            }
        }

        func inverted() -> Bitmap {
            var other = self
            for i in other.dark.indices { other.dark[i].toggle() }
            return other
        }

        func at(_ x: Int, _ y: Int) -> Bool? { x >= 0 && y >= 0 && x < width && y < height ? dark[y * width + x] : nil }
    }

    // MARK: Corner squares

    private struct Finder { var center: Point, module: Double, hits: Int }

    /// The widths of the five runs through a dark point along a line, when they are 1:1:3:1:1; and the middle's offset.
    private static func cross(_ map: Bitmap, _ x: Int, _ y: Int, _ dx: Int, _ dy: Int, limit: Int) -> (module: Double, offset: Double)? {
        func run(_ start: Int, _ step: Int, _ dark: Bool) -> Int {
            var i = start
            while abs(i - start) <= limit, map.at(x + dx * i, y + dy * i) == dark { i += step }
            return abs(i - start)
        }
        guard map.at(x, y) == true else { return nil }
        let up = run(0, -1, true), down = run(1, 1, true)
        let lightUp = run(-up, -1, false), lightDown = run(1 + down, 1, false)
        let darkUp = run(-up - lightUp, -1, true), darkDown = run(1 + down + lightDown, 1, true)
        let runs = [darkUp, lightUp, up + down, lightDown, darkDown]
        guard fits(runs) else { return nil }
        return (Double(runs.reduce(0, +)) / 7, Double(down + 1 - up) / 2)
    }

    private static func fits(_ runs: [Int]) -> Bool {
        let total = runs.reduce(0, +)
        guard total >= 7, !runs.contains(0) else { return false }
        let module = Double(total) / 7, slack = max(module * 0.6, 1)
        return zip(runs, [1.0, 1, 3, 1, 1]).allSatisfy { abs(Double($0) - $1 * module) <= slack * ($1 == 3 ? 1.6 : 1) }
    }

    private static func finders(_ map: Bitmap) -> [Finder] {
        var found: [Finder] = []
        for y in 0..<map.height {
            var runs: [Int] = [], start = 0
            for x in 1...map.width where x == map.width || map.dark[y * map.width + x] != map.dark[y * map.width + x - 1] {
                runs.append(x - start)
                let wasDark = map.dark[y * map.width + x - 1]
                start = x
                guard wasDark, runs.count >= 5 else { continue }
                let last = Array(runs.suffix(5))
                guard fits(last) else { continue }
                let total = last.reduce(0, +), cx = x - last[4] - last[3] - (last[2] + 1) / 2
                guard let vertical = cross(map, cx, y, 0, 1, limit: total * 2) else { continue }
                let cy = Double(y) + vertical.offset
                guard let horizontal = cross(map, cx, Int(cy), 1, 0, limit: total * 2) else { continue }
                let center = Point(x: Double(cx) + horizontal.offset, y: cy), module = (vertical.module + horizontal.module) / 2
                guard max(vertical.module, horizontal.module) < 1.6 * min(vertical.module, horizontal.module) else { continue }
                if let i = found.firstIndex(where: { hypot($0.center.x - center.x, $0.center.y - center.y) < 3 * $0.module }) {
                    let n = Double(found[i].hits)
                    found[i].center = Point(x: (found[i].center.x * n + center.x) / (n + 1), y: (found[i].center.y * n + center.y) / (n + 1))
                    found[i].module = (found[i].module * n + module) / (n + 1)
                    found[i].hits += 1
                } else {
                    found.append(Finder(center: center, module: module, hits: 1))
                }
            }
        }
        return Array(found.sorted { $0.hits > $1.hits }.prefix(10))
    }

    private static func read(_ map: Bitmap) -> String? {
        let found = finders(map)
        guard found.count >= 3 else { return nil }
        var corners: [(score: Double, top: Finder, right: Finder, bottom: Finder)] = []
        for i in found.indices {
            for j in found.indices where j != i {
                for k in found.indices where k > j && k != i {
                    // i has the right angle; b and c are the ends of the diagonal.
                    let a = found[i], b = found[j], c = found[k]
                    let modules = [a.module, b.module, c.module]
                    guard modules.max()! < 1.7 * modules.min()! else { continue }
                    let ab = Point(x: b.center.x - a.center.x, y: b.center.y - a.center.y), ac = Point(x: c.center.x - a.center.x, y: c.center.y - a.center.y)
                    let lb = hypot(ab.x, ab.y), lc = hypot(ac.x, ac.y)
                    guard min(lb, lc) > 10 * modules.min()!, max(lb, lc) < 1.5 * min(lb, lc) else { continue }
                    let cosine = abs(ab.x * ac.x + ab.y * ac.y) / (lb * lc)
                    guard cosine < 0.35 else { continue }
                    let score = cosine + abs(lb - lc) / max(lb, lc) + (modules.max()! / modules.min()! - 1) * 0.5
                    let clockwise = ab.x * ac.y - ab.y * ac.x > 0
                    corners.append((score, a, clockwise ? b : c, clockwise ? c : b))
                }
            }
        }
        for corner in corners.sorted(by: { $0.score < $1.score }).prefix(6) {
            if let text = decode(map, corner.top, corner.right, corner.bottom) { return text }
        }
        return nil
    }

    // MARK: Modules

    /// From the unit coordinates of four modules to the picture (a projective map).
    private struct Transform {
        let h: [Double]
        init?(_ from: [Point], _ to: [Point]) {
            var m: [[Double]] = []
            for (p, q) in zip(from, to) {
                m.append([p.x, p.y, 1, 0, 0, 0, -p.x * q.x, -p.y * q.x, q.x])
                m.append([0, 0, 0, p.x, p.y, 1, -p.x * q.y, -p.y * q.y, q.y])
            }
            for i in 0..<8 {
                guard let pivot = (i..<8).max(by: { abs(m[$0][i]) < abs(m[$1][i]) }), abs(m[pivot][i]) > 1e-9 else { return nil }
                m.swapAt(i, pivot)
                for j in 0..<8 where j != i {
                    let factor = m[j][i] / m[i][i]
                    if factor != 0 { for k in i..<9 { m[j][k] -= factor * m[i][k] } }
                }
            }
            h = (0..<8).map { m[$0][8] / m[$0][$0] }
        }
        func callAsFunction(_ x: Double, _ y: Double) -> Point {
            let w = h[6] * x + h[7] * y + 1
            return Point(x: (h[0] * x + h[1] * y + h[2]) / w, y: (h[3] * x + h[4] * y + h[5]) / w)
        }
    }

    private static func decode(_ map: Bitmap, _ top: Finder, _ right: Finder, _ bottom: Finder) -> String? {
        let module = (top.module + right.module + bottom.module) / 3
        let side = (hypot(right.center.x - top.center.x, right.center.y - top.center.y) + hypot(bottom.center.x - top.center.x, bottom.center.y - top.center.y)) / 2
        let guess = Int(((side / module + 7 - 17) / 4).rounded())
        for version in [guess, guess + 1, guess - 1, guess + 2, guess - 2] where (1...40).contains(version) {
            let size = version * 4 + 17, far = Double(size) - 3.5
            let fourth = Point(x: right.center.x + bottom.center.x - top.center.x, y: right.center.y + bottom.center.y - top.center.y)
            let from = [Point(x: 3.5, y: 3.5), Point(x: far, y: 3.5), Point(x: 3.5, y: far)], to = [top.center, right.center, bottom.center]
            guard let flat = Transform(from + [Point(x: far, y: far)], to + [fourth]) else { continue }
            var transforms = [flat]
            if version >= 2, let seen = alignment(map, flat, at: Double(size) - 6.5, module: module),
               let exact = Transform(from + [Point(x: Double(size) - 6.5, y: Double(size) - 6.5)], to + [seen]) {
                transforms.insert(exact, at: 0)
            }
            for transform in transforms {
                var modules = [Bool](repeating: false, count: size * size)
                for y in 0..<size {
                    for x in 0..<size {
                        // Most of five points in the module's middle.
                        var votes = 0
                        for (dx, dy) in [(0.5, 0.5), (0.35, 0.5), (0.65, 0.5), (0.5, 0.35), (0.5, 0.65)] {
                            let p = transform(Double(x) + dx, Double(y) + dy)
                            if map.at(Int(p.x.rounded(.down)), Int(p.y.rounded(.down))) == true { votes += 1 }
                        }
                        modules[y * size + x] = votes >= 3
                    }
                }
                if let text = decode(modules: modules, version: version) { return text }
            }
        }
        return nil
    }

    /// The alignment square nearest the fourth corner: the place around the expected one that looks most like it.
    private static func alignment(_ map: Bitmap, _ transform: Transform, at middle: Double, module: Double) -> Point? {
        var best: (score: Int, distance: Double, point: Point)?
        let reach = 4.0, step = max(0.25, 1 / module)
        var oy = -reach
        while oy <= reach {
            var ox = -reach
            while ox <= reach {
                var score = 0
                for dy in -2...2 {
                    for dx in -2...2 {
                        let p = transform(middle + ox + Double(dx), middle + oy + Double(dy))
                        if map.at(Int(p.x.rounded(.down)), Int(p.y.rounded(.down))) == (max(abs(dx), abs(dy)) != 1) { score += 1 }
                    }
                }
                let distance = hypot(ox, oy)
                if score >= 23, best == nil || score > best!.score || (score == best!.score && distance < best!.distance) {
                    best = (score, distance, transform(middle + ox, middle + oy))
                }
                ox += step
            }
            oy += step
        }
        guard let point = best?.point else { return nil }
        // The middle of the dark centre module.
        func edge(_ dx: Int, _ dy: Int) -> Int {
            var i = 0
            while i < Int(module * 2), map.at(Int(point.x) + dx * (i + 1), Int(point.y) + dy * (i + 1)) == true { i += 1 }
            return i
        }
        let x = Double(Int(point.x)) + 0.5 + Double(edge(1, 0) - edge(-1, 0)) / 2, y = Double(Int(point.y)) + 0.5 + Double(edge(0, 1) - edge(0, -1)) / 2
        return Point(x: x, y: y)
    }

    // MARK: Codewords

    /// The text of a code given as its modules (row by row, true is dark).
    static func decode(modules: [Bool], version: Int) -> String? {
        let size = version * 4 + 17
        func at(_ x: Int, _ y: Int) -> Bool { modules[y * size + x] }
        // The format, written twice: the level and mask whose 15 bits are nearest.
        var first = 0, second = 0
        for i in 0...5 where at(8, i) { first |= 1 << i }
        if at(8, 7) { first |= 1 << 6 }
        if at(8, 8) { first |= 1 << 7 }
        if at(7, 8) { first |= 1 << 8 }
        for i in 9..<15 where at(14 - i, 8) { first |= 1 << i }
        for i in 0..<8 where at(size - 1 - i, 8) { second |= 1 << i }
        for i in 8..<15 where at(8, size - 15 + i) { second |= 1 << i }
        var best = (errors: 4, correction: QRCode.Correction.low, mask: 0)
        for correction in QRCode.Correction.allCases {
            for mask in 0..<8 {
                let data = correction.formatBits << 3 | mask
                var remainder = data
                for _ in 0..<10 { remainder = (remainder << 1) ^ ((remainder >> 9) * 0x537) }
                let bits = (data << 10 | remainder) ^ 0x5412
                let errors = min((bits ^ first).nonzeroBitCount, (bits ^ second).nonzeroBitCount)
                if errors < best.errors { best = (errors, correction, mask) }
            }
        }
        guard best.errors < 4 else { return nil }
        // The function patterns tell which modules hold data.
        var matrix = QRCode.Matrix(version: version)
        matrix.drawFunctionPatterns(correction: best.correction)
        for i in matrix.modules.indices where !matrix.function[i] { matrix.modules[i] = modules[i] }
        matrix.apply(mask: best.mask)
        var codewords = [UInt8](repeating: 0, count: QRCode.rawDataModules(version) / 8)
        var i = 0, right = size - 1
        while right >= 1 {
            if right == 6 { right = 5 }
            for vertical in 0..<size {
                for j in 0..<2 {
                    let x = right - j, y = (right + 1) & 2 == 0 ? size - 1 - vertical : vertical
                    guard !matrix.function[y * size + x], i < codewords.count * 8 else { continue }
                    if matrix.modules[y * size + x] { codewords[i >> 3] |= 1 << (7 - (i & 7)) }
                    i += 1
                }
            }
            right -= 2
        }
        // Back into blocks, each repaired by itself.
        let count = QRCode.blocks[best.correction.rawValue][version], eccLength = QRCode.eccPerBlock[best.correction.rawValue][version]
        let short = count - codewords.count % count, shortData = codewords.count / count - eccLength
        var blocks = (0..<count).map { [UInt8](repeating: 0, count: shortData + ($0 < short ? 0 : 1) + eccLength) }
        i = 0
        for k in 0...shortData {
            for b in 0..<count where k < shortData || b >= short { blocks[b][k] = codewords[i]; i += 1 }
        }
        for k in 0..<eccLength {
            for b in 0..<count { blocks[b][blocks[b].count - eccLength + k] = codewords[i]; i += 1 }
        }
        var data: [UInt8] = []
        for block in blocks {
            guard let repaired = repair(block, eccLength) else { return nil }
            data += repaired.dropLast(eccLength)
        }
        return text(data, version: version)
    }

    private static let exp: [UInt8] = {
        var table = [UInt8](repeating: 1, count: 255)
        for i in 1..<255 { table[i] = QRCode.multiply(table[i - 1], 2) }
        return table
    }()
    private static let log: [Int] = {
        var table = [Int](repeating: 0, count: 256)
        for (i, value) in exp.enumerated() { table[Int(value)] = i }
        return table
    }()
    private static func times(_ a: UInt8, _ b: UInt8) -> UInt8 { a == 0 || b == 0 ? 0 : exp[(log[Int(a)] + log[Int(b)]) % 255] }
    private static func inverse(_ a: UInt8) -> UInt8 { exp[(255 - log[Int(a)]) % 255] }
    /// A polynomial (lowest power first) at x.
    private static func value(_ polynomial: [UInt8], _ x: UInt8) -> UInt8 { polynomial.reversed().reduce(0) { times($0, x) ^ $1 } }

    /// Corrects up to half as many wrong codewords as there are correction codewords (Berlekamp–Massey, Chien, Forney).
    static func repair(_ block: [UInt8], _ eccLength: Int) -> [UInt8]? {
        func syndromes(_ block: [UInt8]) -> [UInt8] { (0..<eccLength).map { value(block.reversed(), exp[$0]) } }
        let syndrome = syndromes(block)
        if syndrome.allSatisfy({ $0 == 0 }) { return block }
        var locator: [UInt8] = [1], previous: [UInt8] = [1], length = 0, shift = 1, last: UInt8 = 1
        for n in 0..<eccLength {
            var delta = syndrome[n]
            for i in 1..<max(length + 1, 1) where i < locator.count { delta ^= times(locator[i], syndrome[n - i]) }
            if delta == 0 { shift += 1; continue }
            let before = locator, factor = times(delta, inverse(last))
            if locator.count < previous.count + shift { locator += [UInt8](repeating: 0, count: previous.count + shift - locator.count) }
            for (i, value) in previous.enumerated() { locator[i + shift] ^= times(factor, value) }
            if 2 * length <= n { length = n + 1 - length; previous = before; last = delta; shift = 1 } else { shift += 1 }
        }
        guard length * 2 <= eccLength else { return nil }
        var evaluator = [UInt8](repeating: 0, count: eccLength)
        for (i, a) in locator.enumerated() { for (j, b) in syndrome.enumerated() where i + j < eccLength { evaluator[i + j] ^= times(a, b) } }
        var result = block, errors = 0
        for position in 0..<block.count {
            let x = exp[position % 255], back = inverse(x)
            guard value(locator, back) == 0 else { continue }
            var slope: UInt8 = 0
            for i in stride(from: 1, to: locator.count, by: 2) { slope ^= times(locator[i], exp[(log[Int(back)] * (i - 1)) % 255]) }
            guard slope != 0 else { return nil }
            result[block.count - 1 - position] ^= times(x, times(value(evaluator, back), inverse(slope)))
            errors += 1
        }
        guard errors == length, syndromes(result).allSatisfy({ $0 == 0 }) else { return nil }
        return result
    }

    private static func text(_ data: [UInt8], version: Int) -> String? {
        var position = 0
        func take(_ count: Int) -> Int? {
            guard position + count <= data.count * 8 else { return nil }
            var value = 0
            for _ in 0..<count { value = value << 1 | Int(data[position >> 3] >> (7 - (position & 7))) & 1; position += 1 }
            return value
        }
        let range = version <= 9 ? 0 : version <= 26 ? 1 : 2
        let letters = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:".utf8)
        var bytes: [UInt8] = []
        while let mode = take(4), mode != 0 {
            switch mode {
            case 0b0001:
                guard var count = take([10, 12, 14][range]) else { return nil }
                while count > 0 {
                    let digits = min(3, count)
                    guard let value = take([0, 4, 7, 10][digits]) else { return nil }
                    bytes += Array(String(format: "%0\(digits)d", value).utf8)
                    count -= digits
                }
            case 0b0010:
                guard var count = take([9, 11, 13][range]) else { return nil }
                while count > 0 {
                    guard let value = take(count > 1 ? 11 : 6), value < 45 * 45 else { return nil }
                    if count > 1 { bytes.append(letters[value / 45]) }
                    bytes.append(letters[value % 45])
                    count -= min(2, count)
                }
            case 0b0100:
                guard let count = take([8, 16, 16][range]) else { return nil }
                for _ in 0..<count {
                    guard let byte = take(8) else { return nil }
                    bytes.append(UInt8(byte))
                }
            case 0b0111: _ = take(8) // the text's encoding: UTF-8 is assumed
            default: return nil
            }
        }
        return bytes.isEmpty ? nil : String(bytes: bytes, encoding: .utf8)
    }
}
