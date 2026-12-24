import AlkuCore
import Foundation
import LoomCore

/// A bot's widget in its bubble (ChatCompactWidgetMediaItem): it stands where a picture would, with the same header,
/// caption, time and reactions around it.
extension ChatHistoryLibrary {
    static let widgetNotice: CGFloat = 20

    func widgetPicture(_ message: HistoryMessage, room: CGFloat) -> Picture? {
        guard let widget = BotWidget(message), let run = widgets?.run(widget, incoming: message.isIncoming) else { return nil }
        let size = run.size(in: room)
        return Picture(size: size) { [weak self] origin, corners in
            let frame = CGRect(origin: origin, size: size), corners = corners(Self.everySide)
            return PictureDrawing(widget: { stamp in
                run.setStamp(stamp?.size)
                var record: [String: Value] = [
                    "s": .string(widget.place.name), "x": .num(frame.minX), "y": .num(frame.minY), "w": .num(size.width), "h": .num(size.height),
                    "tl": .num(corners.tl), "tr": .num(corners.tr), "bl": .num(corners.bl), "br": .num(corners.br), "k": .string("\(message.chatId):\(message.id)"),
                ]
                run.notice = nil
                if widget.canQuery, let self {
                    // The mark that a press may send something to the bot, before the time or in the corner.
                    let over = stamp.flatMap { $0.intersects(frame) ? $0 : nil }
                    let mark = CGRect(x: over.map { $0.minX - 24 } ?? frame.maxX - 24, y: frame.maxY - 24, width: Self.widgetNotice, height: Self.widgetNotice)
                    record["notice"] = .string(self.strings("ChatHTML.RowItem.NetworkWarning", fallback: "A tap may send data to the bot’s server"))
                    record["nx"] = .num(mark.minX)
                    record["ny"] = .num(mark.minY)
                    run.notice = mark.offsetBy(dx: -frame.minX, dy: -frame.minY)
                    self.pendingHits.append(HistoryHit(rect: mark, target: "widgetnotice:\(message.chatId)"))
                }
                // The page takes the presses; what comes here all the same does nothing.
                self?.pendingHits.append(HistoryHit(rect: frame, target: "widget:\(message.chatId):\(message.id)"))
                return .record(LoomRecord(record))
            })
        }
    }
}
