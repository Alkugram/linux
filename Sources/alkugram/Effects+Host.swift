import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import LoomPlatform
import LoomUICore

/// Message effects over the chat (MessageEffects) and what a click on dice says.
/// For shots and checks: `--card-tap <message id>:effect`, `--card-tap <message id>:dice`, `--confetti`.
func installEffects(_ app: AppContext, view: LoomView, clicks: HistoryClicks, playback: MediaPlayback, emoji: CustomEmoji, picked: @escaping () -> CGPoint?) {
    let effects = MessageEffects(account: app.account, history: app.history)
    app.history.effects = effects
    let click = clicks.onClick
    clicks.onClick = { target, row in
        if effects.tap(target) || effects.tapEmoji(target) { return }
        guard target.hasPrefix("dice:") else { click?(target, row); return }
        let emoji = String(target.dropFirst(5)), strings = app.strings
        // Only where the user may write, and with a "Send" that throws one more (ChatDiceContentView.executeInteraction).
        let content: [String: Any] = ["@type": "inputMessageDice", "emoji": emoji]
        guard app.pane.takesDice else { return }
        let text = switch emoji {
        case "🎲": strings("Chat.Emoji.Dice.ResultNew", fallback: "Send a dice emoji to roll a die.")
        case "🎯": strings("Chat.Emoji.Dart.ResultNew", fallback: "Send a dart emoji to try your luck.")
        default: strings("Chat.Emoji.Def.ResultNew", fallback: "Send a %@ emoji to try your luck.").replacingOccurrences(of: "%@", with: emoji)
        }
        let chat = app.pane.chatId
        app.modals.toast(text, link: strings("Chat.Emoji.Send", fallback: "Send")) { [weak app] in
            guard let app, app.pane.chatId == chat else { return }
            app.pane.send([[content]])
        }
    }
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in
        raw?(update)
        if update.type == "updateAnimatedEmojiMessageClicked" { effects.clicked(update) }
    }
    guard let overlay = try? app.makeView("alkugram.chat.effects", libraries: LoomLibraries()) else { return }
    overlay.hostedLayers = { playback.hostedLayer($0) }
    let host = EffectsOverlay(overlay)
    host.isHidden = true
    app.addOverlay(host)
    let confetti = ConfettiView(frame: .zero)
    confetti.isHidden = true
    app.addOverlay(confetti)
    let play = { [weak app] (stars: Bool) in
        guard let app else { return }
        confetti.frame = app.shell.bounds
        confetti.play(stars: stars)
    }
    Confetti.play = { play(false) }
    Confetti.playStars = { play(true) }
    AnimatedMediaLayer.onMark = { _ in Confetti.play?() }
    if app.flag("--confetti") { app.after(0.5) { Confetti.play?() } }
    AnimatedMediaLayer.onPlayed = { effects.finished($0) }

    let landing = ReactionLanding(history: app.history, view: view, effects: effects, emoji: emoji, over: app.shell)
    let react = app.actions.onReact
    app.actions.onReact = { key, big, message in
        react?(key, big, message)
        landing.put(key, big: big, on: message, from: picked())
    }

    var waits: [String: Int] = [:]
    /// The effects follow their messages; one whose message has left the screen ends.
    func place() {
        let size = app.shell.bounds.size
        overlay.runtime.set("w", .double(Double(size.width)))
        overlay.runtime.set("h", .double(Double(size.height)))
        var items: [Value] = []
        for effect in effects.playing {
            if let reaction = effect.reaction {
                guard let icon = ReactionLanding.icon(reaction, message: effect.message, in: app.history, view), size.height > 0 else { effects.finished(effect.id); continue }
                let frame = effects.reactionPlace(effect, icon: app.shell.convert(icon, from: view), room: size.width)
                guard frame.maxY > 0, frame.minY < size.height else { effects.finished(effect.id); continue }
                items.append(.record(["k": .string(effect.id), "s": .string(effect.slot), "x": .double(Double(frame.minX)), "y": .double(Double(frame.minY)), "w": .double(Double(frame.width)), "h": .double(Double(frame.height))]))
                continue
            }
            let history = app.history, frameOf = { (row: Int) in effect.isSticker || effect.isEmoji ? history.pictureFrame(row: row) ?? history.emojiFrame(row: row) : history.bubbleFrame(row: row) }
            let key = history.rows(forMessage: effect.message).last { frameOf($0) != nil }
            guard let key, let bubble = frameOf(key), let element = view.element(id: "m\(key)") else {
                // The row of a message that has just come is not drawn yet.
                if waits[effect.id, default: 0] < 8 {
                    waits[effect.id, default: 0] += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { place(); LoomTransaction.flush() }
                } else { effects.finished(effect.id) }
                continue
            }
            waits[effect.id] = 8
            let row = view.rect(of: element)
            let corner = view.convert(CGPoint(x: row.minX + bubble.minX, y: row.minY + bubble.minY), to: app.shell)
            let frame = MessageEffects.frame(CGRect(origin: corner, size: bubble.size), mirrored: effect.mirrored, isSticker: effect.isSticker, isEmoji: effect.isEmoji)
            guard frame.maxY > 0, frame.minY < size.height else { effects.finished(effect.id); continue }
            items.append(.record(["k": .string(effect.id), "s": .string(effect.slot), "x": .double(Double(frame.minX)), "y": .double(Double(frame.minY)), "w": .double(Double(frame.width)), "h": .double(Double(frame.height))]))
        }
        overlay.runtime.set("items", .list(items))
        host.isHidden = items.isEmpty
    }
    effects.onChange = place
    let scroll = view.onScroll
    view.onScroll = { element in
        scroll?(element)
        if !effects.playing.isEmpty { place() }
    }
    app.demo?.installEffects()
    // `--demo-win dice|sticker|emoji|animoji`, from the user or `:in` from the other side; `--demo-win-reply` to the chat's last message.
    if let win = app.option("--demo-win")?.split(separator: ":"), let kind = win.first {
        app.after(2) {
            let chat = app.history.chatId ?? 2001
            let last = app.flag("--demo-win-reply") ? app.account.history.messages(chat).last { !$0.text.isEmpty }?.id : nil
            app.demo?.pushWin(String(kind), to: chat, outgoing: win.count < 2, replyTo: last)
        }
    }
}

/// The effects' layer: the whole window, no clicks.
private final class EffectsOverlay: LoomCoreView {
    let content: LoomView

    init(_ content: LoomView) {
        self.content = content
        super.init(frame: .zero)
        addSubview(content)
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        content.frame = CGRect(origin: .zero, size: newSize)
    }

    override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }
}
