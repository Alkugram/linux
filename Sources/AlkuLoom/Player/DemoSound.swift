import Foundation

/// Invented sound for demo mode's voice messages and songs: a tone of its own for each, in the temporary folder.
public enum DemoSound {
    public static func file(for track: PlayerTrack) -> String? {
        if track.type == "messageVoiceNote", let clip = ChatHistoryLibrary.demoClip("voice.ogg") { return clip }
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("alkugram-demo-tone-\(track.messageId).wav")
        if FileManager.default.fileExists(atPath: url.path) { return url.path }
        let rate = 16000, count = Int(max(1, min(600, track.duration)) * Double(rate)), pitch = 220 * pow(2, Double(track.messageId % 12) / 12)
        func le(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        var wav = Array("RIFF".utf8) + le(36 + count * 2, 4) + Array("WAVEfmt ".utf8) + le(16, 4) + le(1, 2) + le(1, 2) + le(rate, 4) + le(rate * 2, 4) + le(2, 2) + le(16, 2)
            + Array("data".utf8) + le(count * 2, 4)
        wav.reserveCapacity(44 + count * 2)
        for i in 0..<count { let v = UInt16(bitPattern: Int16(4000 * sin(2 * .pi * pitch * Double(i) / Double(rate)))); wav.append(UInt8(v & 255)); wav.append(UInt8(v >> 8)) }
        guard (try? Data(wav).write(to: url)) != nil else { return nil }
        return url.path
    }
}
