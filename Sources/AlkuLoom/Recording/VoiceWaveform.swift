import Foundation

/// The waveform of a voice message as Telegram sends it: 100 values of 5 bits, packed from the lowest bit
/// (AudioWaveform.makeBitstream), made from the loudest sample of each part of the recording.
public enum VoiceWaveform {
    public static let samplesPerPeak = 100

    /// `peaks`: the loudest absolute sample of every 100. As on the Mac, a part louder than 1.8 times the average (and
    /// at least 2500) is drawn full.
    public static func values(peaks: some RandomAccessCollection<UInt16>, count: Int = 100) -> [UInt8] {
        guard !peaks.isEmpty, count > 0 else { return [UInt8](repeating: 0, count: max(0, count)) }
        var scaled = [Int](repeating: 0, count: count)
        for (i, peak) in peaks.enumerated() {
            let index = i * count / peaks.count
            scaled[index] = max(scaled[index], Int(peak))
        }
        let ceiling = max(2500, Int(Double(scaled.reduce(0, +)) * 1.8 / Double(count)))
        return scaled.map { UInt8(min(31, min($0, ceiling) * 31 / ceiling)) }
    }

    public static func pack(_ values: [UInt8]) -> Data {
        var data = Data(count: (values.count * 5 + 7) / 8)
        for (i, value) in values.enumerated() {
            let bit = i * 5, bits = UInt16(value & 31) << UInt16(bit % 8)
            data[bit / 8] |= UInt8(bits & 0xFF)
            if bits > 0xFF { data[bit / 8 + 1] |= UInt8(bits >> 8) }
        }
        return data
    }
}
