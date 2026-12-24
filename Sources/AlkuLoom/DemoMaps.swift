import AlkuCore
import Foundation
import TDClient

/// Maps and places for the demo: an invented town that stays where it is while the map moves.
extension DemoServer {
    func installMaps() {
        server.on("getMapThumbnailFile") { request in
            let place = request.object("location")
            let latitude = place?.double("latitude") ?? 0, longitude = place?.double("longitude") ?? 0
            let zoom = Int(request.int("zoom") ?? 16), scale = Int(request.int("scale") ?? 1), w = Int(request.int("width") ?? 16) * scale, h = Int(request.int("height") ?? 16) * scale
            return Self.mapFile(latitude: latitude, longitude: longitude, zoom: zoom, scale: scale, width: w, height: h)
        }
    }

    /// A picture of the town, in pixels, as a downloaded file.
    static func mapFile(latitude: Double, longitude: Double, zoom: Int, scale: Int, width: Int, height: Int) -> TDObject {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-demo-maps", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(String(format: "%.5f,%.5f,%d,%dx%d.bmp", latitude, longitude, zoom, width, height))
        if !FileManager.default.fileExists(atPath: url.path) {
            try? map((latitude, longitude), zoom: zoom, scale: scale, width: width, height: height).write(to: url)
        }
        return TDObject("file", ["id": 77_000, "size": 1, "local": ["@type": "localFile", "path": url.path, "is_downloading_completed": true] as [String: Any]])
    }

    // DemoLinks and DemoStickers answer searchPublicChat and getInlineQueryResults with these.
    static var placesBot: TDObject { TDObject("chat", ["id": 7_700, "title": "Foursquare", "type": ["@type": "chatTypePrivate", "user_id": 7_700] as [String: Any]]) }

    static func places(_ request: TDObject) -> TDObject {
            let at = request.object("user_location"), query = (request.string("query") ?? "").lowercased()
            let latitude = at?.double("latitude") ?? 0, longitude = at?.double("longitude") ?? 0
            let places = [("Corner Bakery", "12 Mill Street", "food/bakery"), ("Riverside Park", "Quay Lane", "parks_outdoors/park"), ("Loom Museum", "3 Weaver Square", "arts_entertainment/museum"),
                          ("Central Station", "1 Station Road", "travel/trainstation"), ("Paper & Ink", "40 Mill Street", "shops/bookstore"), ("Hotel Linen", "8 Quay Lane", "travel/hotel")]
            let found = places.enumerated().filter { query.isEmpty || $0.element.0.lowercased().contains(query) }.map { index, place -> [String: Any] in
                ["@type": "inlineQueryResultVenue", "id": "venue\(index)", "venue": [
                    "@type": "venue", "title": place.0, "address": place.1, "provider": "foursquare", "id": "demo\(index)", "type": place.2,
                    "location": ["@type": "location", "latitude": latitude + Double(index - 2) * 0.0007, "longitude": longitude + Double(index % 3 - 1) * 0.001, "horizontal_accuracy": 0.0] as [String: Any],
                ] as [String: Any]]
            }
            return TDObject("inlineQueryResults", ["inline_query_id": "1", "results": found, "next_offset": ""])
    }

    /// Streets every 128 points of zoom 16, wider ones every fourth, some blocks green and a river.
    private static func map(_ center: (Double, Double), zoom: Int, scale: Int, width: Int, height: Int) -> Data {
        let middle = Mercator.point((latitude: center.0, longitude: center.1), zoom: zoom), unit = pow(2, Double(16 - zoom)) / Double(scale)
        func line(_ count: Int, _ start: Double) -> [(cell: Int, street: Int)] {
            (0..<count).map { i in
                let at = start * pow(2, Double(16 - zoom)) + (Double(i) - Double(count) / 2) * unit
                let cell = Int((at / 128).rounded(.down)), inside = at - Double(cell) * 128
                return (cell, cell % 4 == 0 && inside < 14 ? 2 : inside < 8 ? 1 : 0)
            }
        }
        let columns = line(width, Double(middle.x)), rows = line(height, Double(middle.y))
        func little(_ value: Int, _ size: Int) -> [UInt8] { (0..<size).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        var bytes = [UInt8]("BM".utf8) + little(54 + width * height * 4, 4) + little(0, 4) + little(54, 4)
        bytes += little(40, 4) + little(width, 4) + little(-height, 4) + little(1, 2) + little(32, 2) + little(0, 4) + little(width * height * 4, 4) + little(0, 16)
        bytes.reserveCapacity(54 + width * height * 4)
        for row in rows {
            for column in columns {
                let street = max(row.street, column.street)
                let color: (UInt8, UInt8, UInt8) = row.cell % 9 == 4 ? (170, 211, 223)
                    : street == 2 ? (252, 214, 164) : street == 1 ? (255, 255, 255) : (row.cell &* 7 &+ column.cell &* 3) % 11 == 0 ? (200, 230, 180) : (238, 234, 226)
                bytes.append(color.2); bytes.append(color.1); bytes.append(color.0); bytes.append(255)
            }
        }
        return Data(bytes)
    }
}
