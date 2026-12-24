import Foundation

/// Where the videos of a group call go (the Mac's `tileViews`, GroupCallTiles.swift): a grid with 5 points between, one over
/// the whole area when it is pinned (the others wait beside it, outside).
enum GroupCallTiles {
    static let gap = 5.0
    static let minimum = CGSize(width: 240, height: 135)

    static func grid(_ count: Int, wide: Bool, in area: CGSize) -> (size: CGSize, columns: Int, rows: Int) {
        guard count > 1 else { return (area, count, count) }
        if count == 2 {
            return wide ? (CGSize(width: area.width, height: area.height / 2), 1, 2) : (CGSize(width: area.width / 2, height: area.height), 2, 1)
        }
        var size = area, columns = 2
        for _ in 0..<100 {
            if size.width / size.height > 2 { columns += Int(floor(size.width / size.height / 3)) }
            let rows = Int(ceil(Double(count) / Double(columns)))
            if floor(area.height / Double(rows)) <= minimum.height {
                columns = Int(max(floor(area.width / minimum.width), 2))
                let rows = Int(ceil(Double(count) / Double(columns)))
                return (CGSize(width: area.width / Double(columns), height: max(minimum.height, area.height / Double(rows))), columns, rows)
            }
            let fits = floor(Double(rows) * size.height) <= floor(area.height)
            size = CGSize(width: area.width / Double(columns), height: area.height / Double(rows))
            if fits { return (size, columns, rows) }
        }
        return (size, columns, Int(ceil(Double(count) / Double(columns))))
    }

    static func frames(_ count: Int, wide: Bool, in area: CGSize, pinned: Int? = nil) -> [CGRect] {
        guard count > 0, area.width > 0, area.height > 0 else { return [] }
        let (cell, columns, rows) = grid(count, wide: wide, in: area)
        let size = CGSize(width: floor(cell.width) - floor(Double(columns - 1) * gap / Double(columns)),
                          height: floor(cell.height) - floor(Double(rows - 1) * gap / Double(rows)))
        // An odd one out in two columns gets the first row to itself.
        let large = rows * columns > count && columns == 2
        func place(_ i: Int) -> (column: Int, row: Int) {
            guard large else { return (i % columns, i / columns) }
            return i == 0 ? (0, 0) : ((i - 1) % 2, (i - 1) / 2 + 1)
        }
        return (0..<count).map { i in
            let (column, row) = place(i)
            if let pinned {
                let (c, r) = place(pinned)
                return CGRect(x: Double(column - c) * (area.width + gap), y: Double(row - r) * (area.height + gap), width: area.width, height: area.height)
            }
            return CGRect(x: Double(column) * (size.width + gap), y: Double(row) * (size.height + gap), width: large && i == 0 ? area.width : size.width, height: size.height)
        }
    }

    /// videoContainerSize: the videos' area in a window.
    static func area(window: CGSize, full: Bool, sidebar: Bool) -> CGSize {
        full ? CGSize(width: max(120, sidebar ? window.width - 215 : window.width - 10), height: max(120, window.height - 59))
            : CGSize(width: max(120, min(window.width - 40, 600)), height: max(200, window.height - 380))
    }
}
