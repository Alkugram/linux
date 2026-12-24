import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// ChatCompactPollCard + ChatLoomDrawnPoll.
extension ChatHistoryLibrary {
    /// The question in 13 medium, the poll type in 12 grey with the last voters beside it, then one row per option at least
    /// 44 tall (the answer 46 in; once results show, the percentage in 12 bold left of it and a 5-point bar under it, as
    /// wide relative to the leading option), the total or the button centred under them. A quiz's explanation opens above
    /// the question from the lamp at the right.
    /// Clicks: "poll:<chat>:<message>:" + "o<option>", "action", "voters", "solution".
    func pollRow(_ message: HistoryMessage, _ context: MediaRowContext, _ poll: Poll) -> (CGFloat, Value) {
        let incoming = message.isIncoming
        let side = incoming ? "incoming" : "outgoing"
        let key = "\(message.chatId):\(message.id)"
        let textColor = palette["textBubble_\(side)"], gray = palette["grayTextBubble_\(side)"], activity = palette["webPreviewActivityBubble_\(side)"]
        let width = min(cardBlockWidth(message, context), 300)
        let inner: CGFloat = 7, leftOption: CGFloat = 46, optionInset: CGFloat = 13, avatar: CGFloat = 16
        let smallFont = LoomShapedFont.systemFont(ofSize: 12)
        let shown = poll.showsResults
        let picked = pollAnswers[key] ?? []
        let sending = poll.isSending || pollSending.contains(key)
        let maximum = max(1, poll.options.map(\.percent).max() ?? 0)

        func styled(_ id: String, _ value: TDObject?, _ font: LoomShapedFont, _ maxWidth: CGFloat) -> HostTexts.Shaped {
            let string = value?.string("text") ?? ""
            let pieces = MessageText(palette: palette, incoming: incoming, font: font, copyLabel: "").pieces(string, entities: value?.objects("entities") ?? [], revealed: true)
            return texts.shape("\(id)\(key)", pieces.isEmpty ? [TextPiece(" ", font, textColor)] : pieces, maxWidth: maxWidth)
        }

        // The explanation, in a box like a link preview's.
        let revealed = shown && poll.explanation != nil && pollSolutions.contains(key)
        var explanation: HostTexts.Shaped?
        if revealed, let value = poll.explanation {
            let body = MessageText(palette: palette, incoming: incoming, font: bodyFont, copyLabel: "").pieces(value.string("text") ?? "", entities: value.objects("entities"), revealed: true)
            explanation = texts.shape("pe\(key)", [TextPiece(strings("ChatPoll.Explanation", fallback: "Explanation") + "\n", nameFont, activity)] + body, maxWidth: width - 14)
        }
        let explanationHeight = explanation.map { $0.size.height + 8 + inner } ?? 0
        let hasLamp = shown && poll.explanation != nil

        let title = styled("pq", poll.question, nameFont, width - 11 - (hasLamp ? 10 : 0))
        // A poll may have a text of its own (the message's description).
        let description = message.content?.object("description").flatMap { ($0.string("text") ?? "").isEmpty ? nil : $0 }.map { styled("pd", $0, bodyFont, width - 11) }
        let typeText: String
        if poll.isClosed {
            typeText = strings("Chat.Poll.Type.Closed", fallback: "Final Results")
        } else if poll.isQuiz {
            typeText = poll.isAnonymous ? strings("Chat.Poll.Type.AnonymousQuiz", fallback: "Anonymous Quiz") : strings("Chat.Poll.Type.Quiz", fallback: "Quiz")
        } else {
            typeText = poll.isAnonymous ? strings("Chat.Poll.Type.Anonymous", fallback: "Anonymous Poll") : strings("Chat.Poll.Type.Public", fallback: "Poll")
        }
        let type = texts.shape("pt\(key)", [TextPiece(typeText, smallFont, gray)], maxWidth: width - 11)

        let names = poll.options.map { styled("po\($0.index):", $0.text, bodyFont, width - leftOption - 42) }
        let heights = names.map { max(10 + $0.size.height, 44) }

        // ChatPollActions.actionButtonText, else the total.
        func viewVotes() -> String { strings.plural("ChatPoll.ViewVotes", poll.total).replacingOccurrences(of: "%1$d", with: "\(poll.total)") }
        var action: String?, enabled = true
        if poll.isClosed {
            if poll.total > 0, !poll.isAnonymous { action = viewVotes() }
        } else if poll.isMultiple, !poll.hasVoted {
            action = strings("Chat.Poll.SubmitVote", fallback: "Vote")
            enabled = !picked.isEmpty && !sending
        } else if !poll.isAnonymous, poll.hasVoted {
            action = viewVotes()
        }
        var totalLine: HostTexts.Shaped?
        if action == nil {
            let text: String
            if poll.total > 0 {
                text = strings.pluralTemplate(poll.isQuiz ? "Chat.Quiz.TotalVotes" : "Chat.Poll.TotalVotes1", poll.total).replacingOccurrences(of: "%d", with: Numbers.spaced(poll.total))
            } else if poll.isQuiz {
                text = poll.isClosed ? strings("Chat.Quiz.TotalVotesResultEmpty", fallback: "No answers") : strings("Chat.Quiz.TotalVotesEmpty", fallback: "No answers yet")
            } else {
                text = poll.isClosed ? strings("Chat.Poll.TotalVotesResultEmpty", fallback: "No votes") : strings("Chat.Poll.TotalVotesEmpty", fallback: "No votes yet")
            }
            totalLine = texts.shape("pv\(key)", [TextPiece(text, smallFont, gray)], maxWidth: width - 11)
        }
        let actionLine = action.map { texts.shape("pa\(key)", [TextPiece($0, bodyFont, activity.withAlpha(enabled ? 1 : 0.5))], maxWidth: width - 11) }
        // When a timed poll ends (the text is renewed with the rows).
        var ends: HostTexts.Shaped?
        if poll.closeDate > 0, !poll.isClosed, !poll.hasVoted || poll.hidesResults {
            ends = texts.shape("px\(key)", [TextPiece(strings("ChatPoll.ResultsIn", fallback: "results in %1$@").replacingOccurrences(of: "%1$@", with: Self.remaining(poll.closeDate, strings)),
                                                      LoomShapedFont.systemFont(ofSize: 11), gray)], maxWidth: width - 11)
        }

        var height = explanationHeight + title.size.height + inner + type.size.height + inner + heights.reduce(0, +)
        if let description { height += description.size.height + inner }
        if let totalLine { height += inner + totalLine.size.height }
        if actionLine != nil { height += inner + 15 }
        if ends != nil { height += 16 }
        // The bubble's inner width is the content's plus 6 on the tail side; the last line is centred in it.
        let viewWidth = width + 28 - 6
        let lastWidth = (ends ?? totalLine ?? actionLine).map { (viewWidth + $0.size.width) / 2 - 11 }

        return cardBubble(message, context, contentWidth: width, contentHeight: height, lastLine: lastWidth) { origin, bubble, d in
            func hit(_ rect: CGRect, _ part: String) { pendingHits.append(HistoryHit(rect: rect, target: "poll:\(key):\(part)")) }
            let x0 = bubble.minX + (incoming ? 6 : 0), w = bubble.width - 6
            var y = origin.y
            if let explanation {
                let box = CGRect(x: origin.x, y: y, width: width, height: explanation.size.height + 8)
                d.box(box, activity.withAlpha(0.1), radius: 4)
                d.box(CGRect(x: box.minX, y: box.minY, width: 3, height: box.height), activity, radius: 1.5)
                d.text(explanation, box.minX + 8, box.minY + 3)
                d.image("media:cards:close:\(activity.hex)", CGRect(x: box.maxX - 14, y: box.minY + 5, width: 9, height: 9))
                hit(CGRect(x: box.maxX - 22, y: box.minY, width: 22, height: 22), "solution")
                for link in explanation.links { pendingHits.append(HistoryHit(rect: link.rect.offsetBy(dx: box.minX + 8, dy: box.minY + 3), target: link.target)) }
                y += explanationHeight
            }
            d.text(title, origin.x, y)
            for link in title.links { pendingHits.append(HistoryHit(rect: link.rect.offsetBy(dx: origin.x, dy: y), target: link.target)) }
            y += title.size.height + inner
            if let description {
                d.text(description, origin.x, y)
                for link in description.links { pendingHits.append(HistoryHit(rect: link.rect.offsetBy(dx: origin.x, dy: y), target: link.target)) }
                y += description.size.height + inner
            }
            d.text(type, origin.x, y)
            if hasLamp, !revealed {
                let lamp = CGRect(x: x0 + w - 24 - 6, y: y - 8, width: 24, height: 24)
                d.image(incoming ? "icon.pollSolutionIn" : "icon.pollSolutionOut", lamp)
                hit(lamp, "solution")
            }
            func faces(_ peers: [Int64], x: CGFloat, y: CGFloat) {
                // The first of them lies on top (ChatLoomDrawnPoll.addAvatars).
                for (index, peer) in peers.prefix(3).enumerated().reversed() {
                    d.image(avatarName(peer, size: Int(avatar)), CGRect(x: x + 15 * CGFloat(index), y: y, width: avatar, height: avatar))
                }
            }
            let recent = poll.voters
            if !recent.isEmpty {
                let x = origin.x + type.size.width + 6
                faces(recent, x: x, y: y)
                hit(CGRect(x: x, y: y, width: CGFloat(min(3, recent.count)) * 15 + 2, height: avatar), "voters")
            }
            y += type.size.height
            let percentFont = LoomShapedFont.systemFont(ofSize: 12, weight: .bold)
            for (option, (name, h)) in zip(poll.options, zip(names, heights)) {
                let nameY = y + ((h - name.size.height) / 2).rounded()
                let square = poll.isMultiple ? "square" : "ring"
                d.text(name, x0 + leftOption, nameY)
                let progressWidth = w - leftOption - optionInset
                let correct = poll.correct.contains(option.index)
                if shown {
                    let voted = poll.isQuiz && option.chosen ? palette[(correct ? "greenBubble_" : "redBubble_") + side] : activity
                    let track = incoming ? gray.withAlpha(0.2) : voted.withAlpha(0.2)
                    let bar = CGRect(x: x0 + leftOption, y: y + h - 5, width: progressWidth, height: 5)
                    d.box(bar, track, radius: 2.5)
                    d.box(CGRect(x: bar.minX, y: bar.minY, width: max(progressWidth * CGFloat(option.percent) / CGFloat(maximum), 5), height: 5), voted, radius: 2.5)
                    let percent = texts.shape("pp\(key):\(option.index)", [TextPiece("\(option.percent)%", percentFont, textColor)], maxWidth: 1000)
                    d.text(percent, x0 + leftOption - 6 - percent.size.width, nameY + 1)
                    if option.chosen || correct {
                        d.image("media:cards:check:\(voted.hex)", CGRect(x: x0 + leftOption - 16, y: bar.midY - 6, width: 12, height: 12))
                    }
                    var right = x0 + w - optionInset
                    if !option.voters.isEmpty {
                        let stack = CGFloat(min(3, option.voters.count)) * 15 + 2
                        faces(option.voters, x: right - stack, y: y + ((h - avatar) / 2).rounded(.down))
                        right -= stack + 4
                    }
                    if option.votes > 0 {
                        let count = texts.shape("pc\(key):\(option.index)", [TextPiece(Numbers.spaced(option.votes), LoomShapedFont.systemFont(ofSize: 11), gray)], maxWidth: 100)
                        d.text(count, right - count.size.width, y + ((h - count.size.height) / 2).rounded(.down) + 3)
                    }
                } else {
                    d.box(CGRect(x: x0 + leftOption, y: y + h - 1, width: progressWidth, height: 1), gray.withAlpha(0.2))
                    let frame = CGRect(x: x0 + optionInset, y: y + ((h - 22) / 2).rounded(), width: 22, height: 22)
                    let chosen = option.chosen || option.sending || picked.contains(option.index)
                    if chosen {
                        // Being sent: the mark is pale until TDLib answers.
                        d.image("media:cards:chosen:\(activity.withAlpha(sending ? 0.4 : 1).hex):\(square)", frame)
                    } else if !poll.hidesResults {
                        d.image("media:cards:\(square):\(gray.withAlpha(0.3).hex)", frame)
                    }
                }
                hit(CGRect(x: x0, y: y, width: w, height: h), "o\(option.index)")
                y += h
            }
            if let totalLine {
                y += inner + 3
                d.text(totalLine, x0 + ((w - totalLine.size.width) / 2).rounded(.down), y)
                y += totalLine.size.height
            }
            if let actionLine {
                y += inner - 1
                let x = x0 + ((w - actionLine.size.width) / 2).rounded(.down)
                d.text(actionLine, x, y + 2)
                hit(CGRect(x: x - 10, y: y - 2, width: actionLine.size.width + 20, height: actionLine.size.height + 8), "action")
                y += actionLine.size.height + 4
            }
            if let ends { d.text(ends, x0 + ((w - ends.size.width) / 2).rounded(.down), y + 1) }
        }
    }

    /// "2d", "3:05:09" or "05:09" until a time (ChatLoomDrawnPoll.timeText).
    static func remaining(_ end: Int, _ strings: Strings, now: Int = Int(Date().timeIntervalSince1970)) -> String {
        let left = max(0, end - now)
        if left >= 86400 { return strings("MessageTimer.ShortDays", fallback: "%@d").replacingOccurrences(of: "%@", with: "\(left / 86400)") }
        let h = left / 3600, m = left % 3600 / 60, s = left % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    // MARK: - Images

    /// An option picked but not sent yet: the filled circle (or rounded square), 22 points, with a tick.
    static func drawChosen(_ color: RGBA, square: Bool, scale s: Double) -> LoomCGImage? {
        let side = Int(22 * s)
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        let inset = 0.8 * s, d = Double(side) - inset * 2
        let shape = PathBuilder()
        let r = square ? 6 * s : d / 2, k = r * 0.4477152502
        shape.moveTo(inset + r, inset); shape.lineTo(inset + d - r, inset)
        shape.cubicTo(inset + d - k, inset, inset + d, inset + k, inset + d, inset + r); shape.lineTo(inset + d, inset + d - r)
        shape.cubicTo(inset + d, inset + d - k, inset + d - k, inset + d, inset + d - r, inset + d); shape.lineTo(inset + r, inset + d)
        shape.cubicTo(inset + k, inset + d, inset, inset + d - k, inset, inset + d - r); shape.lineTo(inset, inset + r)
        shape.cubicTo(inset, inset + k, inset + k, inset, inset + r, inset); shape.close()
        canvas.fillPath(shape, false, color.canvas)
        let tick = PathBuilder()
        tick.moveTo(6.4 * s, 11.4 * s); tick.lineTo(9.7 * s, 14.6 * s); tick.lineTo(15.8 * s, 8 * s)
        canvas.strokePath(tick, Palette.onFillColor(color).canvas, Canvas.StrokeStyle(width: 1.8 * s, cap: .round, join: .round, miter: 4, dashes: [], phase: 0), Matrix(1, 0, 0, 1, 0, 0))
        return LoomCGImage.bgra(canvas.pixels(), width: side, height: side)
    }

    /// The cross that closes an explanation, 9 points.
    static func drawClose(_ color: RGBA, scale s: Double) -> LoomCGImage? {
        let side = Int(9 * s)
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        let a = 1.5 * s, b = Double(side) - a
        let cross = PathBuilder()
        cross.moveTo(a, a); cross.lineTo(b, b); cross.moveTo(b, a); cross.lineTo(a, b)
        canvas.strokePath(cross, color.canvas, Canvas.StrokeStyle(width: 1.3 * s, cap: .round, join: .round, miter: 4, dashes: [], phase: 0), Matrix(1, 0, 0, 1, 0, 0))
        return LoomCGImage.bgra(canvas.pixels(), width: side, height: side)
    }
}
