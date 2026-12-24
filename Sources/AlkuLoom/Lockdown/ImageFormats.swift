import LoomLinux

/// Every picture that Telegram sends passes here on its way to gdk-pixbuf and its loaders: in this module the name stands
/// before LoomLinux's own. With Lockdown Mode's rule for rare image formats only the common ones are read, told by their
/// first bytes (the Mac's list: JPEG, PNG, GIF, WebP, HEIC, TIFF, ICNS).
enum ImageCodec {
    /// Set on the main thread (`Lockdown.changed`), read wherever pictures are decoded.
    nonisolated(unsafe) static var commonOnly = false

    static func decode(_ bytes: [UInt8]) -> DecodedImage? {
        guard !commonOnly || isCommon(bytes) else { return nil }
        return LoomLinux.ImageCodec.decode(bytes)
    }

    static func isCommon(_ b: [UInt8]) -> Bool {
        func has(_ text: String, at i: Int = 0) -> Bool { b.count >= i + text.utf8.count && b[i..<(i + text.utf8.count)].elementsEqual(text.utf8) }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) || b.starts(with: [0x89, 0x50, 0x4E, 0x47]) || has("GIF8") || has("icns") { return true }
        if b.starts(with: [0x49, 0x49, 0x2A, 0]) || b.starts(with: [0x4D, 0x4D, 0, 0x2A]) { return true }
        if has("RIFF"), has("WEBP", at: 8) { return true }
        return has("ftyp", at: 4) && ["heic", "heix", "hevc", "heim", "heis", "mif1", "msf1"].contains { has($0, at: 8) }
    }
}
