import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// The "→A" button of voice and round messages (Transcriptions.swift, docs/parity.md P7).
///   --transcribe <message id|last> [--transcribe-again] [--transcribe-locked] [--transcribe-wait <s>]   demo: clicks the button (twice)
func installTranscription(_ app: AppContext, theme: AppTheme) {
    let transcriptions = Transcriptions(account: app.account, strings: app.strings)
    app.history.transcriptions = transcriptions
    theme.generated["transcribe"] = { Transcriptions.image($0, scale: theme.scale) }
    let layers = historyView.hostedLayers
    historyView.hostedLayers = { transcriptions.hostedLayer($0) ?? layers?($0) }
    LiveRestyle.apply(theme.loomTheme, to: historyView)
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { raw?($0); transcriptions.handle($0) }
    transcriptions.onChange = { app.history.setNeedsUpdate() }
    transcriptions.onNotice = {
        if app.demo != nil { print("alkugram: transcribe: \($0)") }
        app.modals.toast($0.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]()", with: ""))
    }
    let emit = historyView.onEmit
    historyView.onEmit = { name, args in
        emit?(name, args)
        guard name == "chatAudio", args.count >= 2, args[1].asString == "transcribe", let ids = args[0].asString?.split(separator: ":").compactMap({ Int64($0) }), ids.count == 2 else { return }
        transcriptions.toggle(chatId: ids[0], messageId: ids[1])
    }
    let click = historyClicks.onClick
    historyClicks.onClick = { target, row in
        guard target.hasPrefix("transcribe:") else { click?(target, row); return }
        let ids = target.split(separator: ":").dropFirst().compactMap { Int64($0) }
        if ids.count == 2 { transcriptions.toggle(chatId: ids[0], messageId: ids[1]) }
    }

    // MARK: Demo
    guard app.demo != nil else { return }
    transcriptions.handle(TDObject("updateSpeechRecognitionTrial", ["max_media_duration": 300, "weekly_count": 2, "left_count": app.flag("--transcribe-locked") ? 0 : 2,
                                                                    "next_reset_date": Int(Date().timeIntervalSince1970) + 86400 * 3]))
    guard let which = app.option("--transcribe") else { return }
    app.after(1.5) {
        guard let chat = app.pane.chatId, let id = Int64(which) ?? app.account.history.messages(chat).last(where: { transcriptions.state($0) != nil })?.id else { return }
        app.revealMessage(id)
        try? await Task.sleep(nanoseconds: 800_000_000)
        /// A real click in the middle of the button.
        func press() {
            for key in app.history.rows(forMessage: id) {
                guard let row = historyView.element(id: "m\(key)").map({ historyView.rect(of: $0) }), case let .record(record)? = app.history.presentations[key] else { continue }
                var button: CGRect?
                if case let .record(audio)? = record["audio"], case let .record(tc)? = audio["tc"] {
                    func n(_ r: LoomRecord, _ k: String) -> Double { r[k]?.asDouble ?? 0 }
                    button = CGRect(x: n(audio, "cx") + n(tc, "x"), y: n(audio, "cy") + n(tc, "y"), width: n(tc, "w"), height: n(tc, "h"))
                } else { button = app.history.hits(row: key).first { $0.target.hasPrefix("transcribe:") }?.rect }
                guard let button else { print("alkugram: transcribe: no button"); continue }
                let point = historyView.convert(CGPoint(x: row.minX + button.midX, y: row.minY + button.midY), to: app.shell)
                for type in [LoomInputEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                    app.window.sendEvent(LoomInputEvent(type: type, locationInWindow: point, timestamp: ProcessInfo.processInfo.systemUptime, window: app.window))
                    LoomTransaction.flush()
                }
                return
            }
        }
        for _ in 0..<(app.flag("--transcribe-again") ? 2 : 1) {
            press()
            let message = app.account.history.messages(chat).first { $0.id == id }
            print("alkugram: transcribe \(id): \(message.flatMap { transcriptions.state($0) }.map { "\($0)" } ?? "none")")
            try? await Task.sleep(nanoseconds: UInt64((app.option("--transcribe-wait").flatMap(Double.init) ?? 2.5) * 1e9))
            print("alkugram: transcribe \(id) then: \(app.account.history.messages(chat).first { $0.id == id }.flatMap { transcriptions.state($0) }.map { "\($0)" } ?? "none")")
        }
    }
}
