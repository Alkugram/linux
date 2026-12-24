import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// Voice and round messages as text (`chatInteraction.transcribeAudio`): the row's "→A" button asks TDLib to recognize
/// the speech (`recognizeSpeech`), and only a click on it does. The text comes in the message's own content
/// (`speech_recognition_result`), piece by piece; the button then hides and shows it.
public final class Transcriptions {
    public enum State: Equatable {
        case possible, locked, loading
        /// The text is known and hidden.
        case collapsed
        case shown(String, pending: Bool)
        case failed
    }

    let account: Account
    let strings: Strings
    /// updateSpeechRecognitionTrial: what an account without Premium may recognize.
    public private(set) var trial = (maxDuration: 0, weekly: 0, left: 0, reset: 0)
    private var open: Set<String> = [], asked: Set<String> = [], failed: Set<String> = []
    public var onChange: (() -> Void)?
    /// How many free ones are left, or when there will be more.
    public var onNotice: ((String) -> Void)?
    /// A date as the Mac's stringForMediumDate.
    public var date: (Int) -> String = {
        let formatter = DateFormatter()
        formatter.locale = TimeFormat.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: Date(timeIntervalSince1970: Double($0)))
    }

    public init(account: Account, strings: Strings) {
        self.account = account
        self.strings = strings
    }

    public func handle(_ update: TDObject) {
        guard update.type == "updateSpeechRecognitionTrial" else { return }
        func field(_ name: String) -> Int { Int(update.int(name) ?? 0) }
        trial = (field("max_media_duration"), field("weekly_count"), field("left_count"), field("next_reset_date"))
        onChange?()
    }

    private var isPremium: Bool { account.store.myId.flatMap { account.store.users[$0]?.isPremium } ?? false }
    private var isLocked: Bool { !isPremium && trial.left <= 0 && trial.reset > Int(Date().timeIntervalSince1970) }
    private static func key(_ message: HistoryMessage) -> String { "\(message.chatId):\(message.id)" }
    private static func note(_ content: TDObject?) -> TDObject? { content?.object("voice_note") ?? content?.object("video_note") }

    /// nil: the message has no such button (canTranscribeMessage).
    public func state(_ message: HistoryMessage, content: TDObject? = nil) -> State? {
        guard ["messageVoiceNote", "messageVideoNote"].contains(message.contentType), message.delivery == .sent, !message.isOnce, message.deletedAt == nil, !HistoryStore.isSecret(message.chatId),
              let note = Self.note(content ?? message.content) else { return nil }
        let result = note.object("speech_recognition_result"), known = result?.type == "speechRecognitionResultText"
        guard isPremium || known || (trial.weekly > 0 && trial.maxDuration > Int(note.int("duration") ?? 0)) else { return nil }
        let key = Self.key(message)
        guard open.contains(key) else { return known ? .collapsed : isLocked ? .locked : .possible }
        switch result?.type {
        case "speechRecognitionResultText":
            let text = result?.string("text") ?? ""
            return text.isEmpty ? .failed : .shown(text, pending: false)
        case "speechRecognitionResultPending":
            let text = result?.string("partial_text") ?? ""
            return text.isEmpty ? .loading : .shown(text, pending: true)
        case "speechRecognitionResultError" where !asked.contains(key): return .failed
        default: return failed.contains(key) ? .failed : .loading
        }
    }

    /// The text, or the dots of a request, is under the message: a round one is then drawn as a voice.
    public func isOpen(_ message: HistoryMessage) -> Bool { open.contains(Self.key(message)) && state(message) != nil }

    private var revealed: Set<String> = []

    /// AlkuGram's "Voice as Text": an incoming voice message on screen shows its text by itself, once; one the server has not
    /// recognized yet is asked for only with Premium, where that costs none of the free tries.
    public func reveal(_ message: HistoryMessage, asks: Bool) {
        guard message.isIncoming, message.contentType == "messageVoiceNote", let state = state(message) else { return }
        guard state == .collapsed || (state == .possible && isPremium && asks), revealed.insert(Self.key(message)).inserted else { return }
        toggle(chatId: message.chatId, messageId: message.id)
    }

    /// The button was clicked.
    public func toggle(chatId: Int64, messageId: Int64) {
        guard let message = account.history.messages(chatId).first(where: { $0.id == messageId }), let state = state(message) else { return }
        let key = Self.key(message)
        switch state {
        case .loading: return
        case .shown, .failed:
            open.remove(key)
        case .collapsed:
            open.insert(key)
        case .locked:
            onNotice?(strings.plural("Conversation.FreeTranscriptionCooldownTooltip", trial.weekly) + " "
                + strings("Conversation.FreeTranscriptionWaitOrSubscribe").replacingOccurrences(of: "%@", with: date(trial.reset)))
            return
        case .possible:
            open.insert(key)
            // One that failed is not asked for again.
            if !failed.contains(key), Self.note(message.content)?.object("speech_recognition_result")?.type != "speechRecognitionResultPending" {
                if !isPremium { onNotice?(strings.plural("Conversation.FreeTranscriptionLimitTooltip", trial.left)) }
                asked.insert(key)
                account.client.send(TDObject("recognizeSpeech", ["chat_id": chatId, "message_id": messageId])) { [weak self] result in
                    guard let self else { return }
                    self.asked.remove(key)
                    if result.type == "error" { self.failed.insert(key) }
                    self.onChange?()
                }
            }
        }
        onChange?()
    }

    // MARK: The button's glyph

    /// `transcribe:<animation>:<colour>`: the button at rest.
    public static func image(_ name: String, scale: Double) -> LoomCGImage? {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count == 3, let color = RGBA(parts[2]), let lottie = TintedLottie(parts[1], "tgs") else { return nil }
        return lottie.image(frame: 0, side: 25, scale: scale, color: color)
    }

    private var glyphs: [String: String] = [:], turns: [String: (source: String, start: CFTimeInterval)] = [:]

    /// One glyph turning into the other when the button's meaning changes (ChatLoomDrawnAudioLive.transcribeGlyph);
    /// "" for a button that has not changed.
    func turn(_ message: HistoryMessage, _ state: State, color: RGBA) -> String {
        let key = Self.key(message), glyph = Self.glyph(state)
        defer { glyphs[key] = glyph }
        if let before = glyphs[key], before != glyph {
            let locked = [before, glyph].contains("transcription_locked")
            turns[key] = locked ? nil : ("transcribe-turn:\(key):\(before):\(color.hex)", MediaClock.now())
        }
        return turns[key]?.source ?? ""
    }

    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        let parts = element.style.image.split(separator: ":").map(String.init)
        guard parts.first == "transcribe-turn", parts.count == 5, let color = RGBA(parts[4]),
              let lottie = TintedLottie(parts[3], "tgs") else { return nil }
        return TurnLayer(lottie, color: color, start: turns[parts[1] + ":" + parts[2]]?.start ?? 0)
    }

    final class TurnLayer: LoomHostedLayer {
        let layer = LoomCALayer()
        private let lottie: TintedLottie, color: RGBA, start: CFTimeInterval
        private var side: CGFloat = 0, scale: CGFloat = 2, shown = -1

        init(_ lottie: TintedLottie, color: RGBA, start: CFTimeInterval) {
            self.lottie = lottie
            self.color = color
            self.start = start
            layer.contentsGravity = .resizeAspect
        }

        deinit { MediaClock.shared.remove(self) }

        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
            guard size.width != side || scale != self.scale else { return }
            side = size.width
            self.scale = scale
            layer.contentsScale = scale
            shown = -1
            draw(MediaClock.now())
            if shown < lottie.frames - 1 { MediaClock.shared.add(self) { [weak self] in self?.draw($0) } }
        }

        private func draw(_ now: CFTimeInterval) {
            let frame = max(0, min(lottie.frames - 1, Int((now - start) * 60)))
            if frame != shown, side > 0 {
                shown = frame
                layer.setPicture(lottie.image(frame: frame, side: side, scale: scale, color: color))
            }
            if frame == lottie.frames - 1 { MediaClock.shared.remove(self) }
        }
    }

    static func glyph(_ state: State) -> String {
        switch state {
        case .locked: return "transcription_locked"
        case .shown, .failed: return "text_to_voice"
        default: return "voice_to_text"
        }
    }
}

extension ChatHistoryLibrary {
    /// The waveform a round message gets while its text is shown (ChatCompactAttachmentItem.roundTranscriptionWaveform).
    static let roundTranscriptionWaveform = "DAAOAAkACQAGAAwADwAMABAADQAPABsAGAALAA0AGAAfABoAHgATABgAGQAYABQADAAVABEAHwANAA0ACQAWABkACQAOAAwACQAfAAAAGQAVAAAAEwATAAAACAAfAAAAHAAAABwAHwAAABcAGQAAABQADgAAABQAHwAAAB8AHwAAAAwADwAAAB8AEwAAABoAFwAAAB8AFAAAAAAAHwAAAAAAHgAAAAAAHwAAAAAAHwAAAAAAHwAAAAAAHwAAAAAAHwAAAAAAAAA="

    /// The button's room beside the waveform, and its size.
    static let transcribeReserve: CGFloat = 35, transcribeSide: CGFloat = 25

    /// What a voice row's button and text add (ChatLoomDrawnAudio.addTranscription): fields for the row's document, the
    /// text (45 under the content's top), and the height they need with the time under them.
    func transcription(_ message: HistoryMessage, _ state: Transcriptions.State, incoming: Bool, waveMaxX: CGFloat, width: CGFloat)
        -> (fields: [String: Value], text: HostTexts.Shaped?, height: CGFloat) {
        let color = palette[incoming ? "textBubble_incoming" : "textBubble_outgoing"], gray = palette[incoming ? "grayTextBubble_incoming" : "grayTextBubble_outgoing"]
        let glyph = palette[incoming ? "fileActivityBackgroundBubble_incoming" : "fileActivityBackgroundBubble_outgoing"]
        let back = incoming ? palette["accent"] : gray
        var pending = state == .loading, string: String?
        switch state {
        case let .shown(text, more): string = text; pending = more
        case .failed: string = strings("Chat.Voice.Transribe.Error")
        default: break
        }
        var fields: [String: Value] = ["tc": .record([
            "x": .num(waveMaxX + 10), "y": .num(0), "w": .num(Self.transcribeSide), "h": .num(Self.transcribeSide), "c": .string(back.withAlpha(back.a * 0.1).hex), "bl": .bool(false),
            "pending": .bool(pending), "pc": .string(glyph.hex), "img": .string("transcribe:\(Transcriptions.glyph(state)):\(glyph.hex)"), "s": .string(transcriptions?.turn(message, state, color: glyph) ?? ""),
        ])]
        guard let string else { return (fields, nil, 0) }
        let text = texts.shape("tr\(message.chatId):\(message.id)", [TextPiece(string, bodyFont, state == .failed ? gray : color)], maxWidth: width)
        var height = text.size.height
        let dots: CGFloat = 18
        if text.lastLine + dots > width { height += 10 }
        if pending {
            fields["dots"] = .record(["color": .string(color.hex), "w": .num(dots), "h": .num(dots), "x": .num(text.lastLine + dots > width ? -3 : text.lastLine),
                                      "y": .num(45 + height - dots + 1), "start": .num(0)])
        }
        return (fields, text, height)
    }
}
