import Foundation

/// Writes a file so that after a crash, a power cut or a full disk there is either the old file or the whole new one:
/// into a new file beside it (0600), synced, renamed over it, and the folder synced.
public enum SafeFile {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ what: String) { description = "\(what): \(String(cString: strerror(errno)))" }
    }

    public static func write(_ data: Data, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = folder.appendingPathComponent(".\(url.lastPathComponent)-\(UUID().uuidString)").path
        let file = open(part, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Failure("cannot create \(url.lastPathComponent)") }
        do {
            try data.withUnsafeBytes { bytes in
                var done = 0
                while done < bytes.count {
                    let count = Glibc.write(file, bytes.baseAddress! + done, bytes.count - done)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { throw Failure("cannot write \(url.lastPathComponent)") }
                    done += count
                }
            }
            guard fsync(file) == 0 else { throw Failure("cannot sync \(url.lastPathComponent)") }
        } catch {
            close(file)
            unlink(part)
            throw error
        }
        guard close(file) == 0, rename(part, url.path) == 0 else {
            let failure = Failure("cannot replace \(url.lastPathComponent)")
            unlink(part)
            throw failure
        }
        syncFolder(folder)
    }

    static func syncFolder(_ folder: URL) {
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { return }
        fsync(directory)
        close(directory)
    }

    /// Free bytes for this user where `url` lies; nil when that cannot be told.
    static func freeSpace(at url: URL) -> Int64? {
        var info = statvfs()
        guard statvfs(url.path, &info) == 0 else { return nil }
        return Int64(info.f_bavail) * Int64(info.f_frsize)
    }
}
