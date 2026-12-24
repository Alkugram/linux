import Foundation

/// glibc's <malloc.h>, which Swift's Glibc module leaves out.
@_silgen_name("malloc_trim") private func mallocTrim(_ pad: Int) -> CInt
@_silgen_name("mallopt") private func mallopt(_ parameter: CInt, _ value: CInt) -> CInt

/// Gives memory the client is done with back to the system. glibc keeps what is freed below something still in use:
/// after the packs, chats and pictures of a start that is a third of the process.
enum FreeMemory {
    /// Before the first thread. Two arenas instead of eight per processor, and large blocks (pictures) always in
    /// mappings of their own, which go back when they are freed: glibc otherwise raises that limit to 32 MB as it goes.
    /// A tenth of the process less on an account with many chats, at the same load.
    static func configure() {
        _ = mallopt(-8, 2) // M_ARENA_MAX
        _ = mallopt(-3, 128 << 10) // M_MMAP_THRESHOLD
        _ = mallopt(-1, 128 << 10) // M_TRIM_THRESHOLD
    }

    private static let queue = DispatchQueue(label: "alkugram.free-memory", qos: .utility)
    private nonisolated(unsafe) static var timer: DispatchSourceTimer?

    /// Once the start has settled, then now and then.
    static func begin() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 45, repeating: 180, leeway: .seconds(5))
        timer.setEventHandler { _ = mallocTrim(1 << 20) }
        timer.resume()
        self.timer = timer
    }
}
