import AlkuCore
import AlkuLoom
import Foundation
import Glibc

/// A file of the user's that an AI tool wants to send. It is opened once, before the window; what goes is a copy made from that
/// open file, so nothing put in its place later goes instead. Refused: links anywhere in the path, hidden files and folders (keys,
/// keyrings, settings of programs), AlkuGram's own data, the system's, and names that keys have.
final class McpFile {
    static let limit = 40 << 20

    let path: String, size: Int
    private let file: Int32, changed: (Int, Int)
    var name: String { (path as NSString).lastPathComponent }
    var type: String { (path as NSString).pathExtension.lowercased() }

    /// `own`: folders of AlkuGram.
    init(_ path: String, own: [String], limit: Int = McpFile.limit) throws {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw McpError("The path must be absolute, from /.") }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else { throw McpError("The path must be plain, without . and ...") }
        let plain = "/" + parts.joined(separator: "/")
        try Self.check(plain, parts, own)
        // Without waiting for a pipe's other end.
        let file = open(plain, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw McpError(errno == ELOOP ? "This path is a link; pass the file itself." : "There is no such file, or it can't be read: \(McpText.line(plain, limit: 300))") }
        var info = stat(), link = [CChar](repeating: 0, count: 4097)
        let length = readlink("/proc/self/fd/\(file)", &link, 4096)
        let real = length > 0 ? String(decoding: link.prefix(length).map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
        do {
            guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw McpError("This is not a file.") }
            guard real == plain else { throw McpError("This path goes through a link. Pass the file's own path.") }
            // A second name of a file from a closed folder looks like any other.
            guard info.st_nlink == 1 else { throw McpError("This file has several names (hard links); pass a copy of it.") }
            guard info.st_size > 0 else { throw McpError("The file is empty.") }
            guard info.st_size <= limit else { throw McpError("The file is larger than \(limit >> 20) MB.") }
        } catch { close(file); throw error }
        self.file = file
        self.path = plain
        size = Int(info.st_size)
        changed = (Int(info.st_mtim.tv_sec), Int(info.st_mtim.tv_nsec))
    }

    deinit { close(file) }

    private static func check(_ path: String, _ parts: [String], _ own: [String]) throws {
        func isIn(_ folder: String) -> Bool { !folder.isEmpty && folder != "/" && (path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")) }
        guard !parts.contains(where: { $0.hasPrefix(".") }) else { throw McpError("Files in hidden folders are closed to AI tools: programs keep keys and settings there. The user can copy the file elsewhere.") }
        let resolved = own + own.compactMap { folder in realpath(folder, nil).map { defer { free($0) }; return String(cString: $0) } }
        guard !resolved.contains(where: isIn) else { throw McpError("AlkuGram's own files are closed to AI tools.") }
        let system = ["/proc", "/sys", "/dev", "/etc", "/boot", "/root", "/var/lib", "/var/log"].contains(where: isIn) || isIn("/run") && !isIn("/run/media")
        guard !system else { throw McpError("System files are closed to AI tools.") }
        let name = parts.last!.lowercased(), type = (name as NSString).pathExtension
        guard !["kdbx", "kdb", "keyring", "keystore", "kwl", "pem", "key", "p12", "pfx", "ppk", "jks", "gpg", "ovpn"].contains(type), !["id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"].contains(where: { name == $0 }) else {
            throw McpError("Files with keys and passwords are closed to AI tools.")
        }
    }

    /// The program's folders: its data with all accounts, settings, cache, and what it is about to send.
    @MainActor static func own(_ account: Account) -> [String] {
        let environment = ProcessInfo.processInfo.environment, home = NSHomeDirectory()
        var all = [account.config.directory.path, OutgoingFile.folder.path]
        for (key, standard) in [("XDG_DATA_HOME", ".local/share"), ("XDG_CONFIG_HOME", ".config"), ("XDG_CACHE_HOME", ".cache"), ("XDG_STATE_HOME", ".local/state")] {
            let base = environment[key].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? home + "/" + standard
            all += [base + "/AlkuGram", base + "/alkugram"]
        }
        if let folder = environment["ALKUGRAM_CONFIG_DIR"], folder.hasPrefix("/") { all.append(folder) }
        return all
    }

    /// A copy AlkuGram sends from, with the file's own name. Not on the main thread for big ones.
    func copy() throws -> String {
        var info = stat()
        guard fstat(file, &info) == 0, Int(info.st_size) == size, changed == (Int(info.st_mtim.tv_sec), Int(info.st_mtim.tv_nsec)) else { throw McpError("The file has changed since the user was asked. Call again.") }
        let folder = OutgoingFile.folder.appendingPathComponent("mcp-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = folder.appendingPathComponent(name).path
        let output = open(target, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw McpError("The file can't be copied.") }
        defer { close(output) }
        var buffer = [UInt8](repeating: 0, count: 1 << 18), done = 0
        while done < size {
            let count = pread(file, &buffer, min(buffer.count, size - done), off_t(done))
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw McpError("The file can't be read.") }
            var written = 0
            while written < count {
                let part = buffer.withUnsafeBytes { write(output, $0.baseAddress! + written, count - written) }
                if part < 0, errno == EINTR { continue }
                guard part > 0 else { throw McpError("The file can't be copied: is the disk full?") }
                written += part
            }
            done += count
        }
        return target
    }

    static func size(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

extension McpChange {
    func file(_ name: String = "path", types: [String]? = nil, limit: Int = McpFile.limit) throws -> McpFile {
        guard let path = arguments.text(name) else { throw McpError("\(name) is required.") }
        let file = try McpFile(path, own: McpFile.own(service.account), limit: limit)
        if let types, !types.contains(file.type) { throw McpError("\(name) must be a file of these kinds: \(types.joined(separator: ", ")).") }
        return file
    }

    /// The whole path, never shortened.
    func about(_ file: McpFile) -> [Fact] { [Self.fact("Файл", "File", file.path), Self.fact("Размер", "Size", McpFile.size(file.size))] }
}

/// Off the main thread.
func mcpInBackground<T>(_ body: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { done in
        DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result(catching: body)) }
    }
}

extension McpFile {
    static let pictures = ["jpg", "jpeg", "png"]

    /// A JPEG of the picture for a profile (its middle, square) or a story (1080 × 1920 at most as it is). Not on the main thread.
    func jpeg(square: Bool) throws -> String {
        guard let picture = OutgoingFile.editable(try copy()) else { throw McpError("The picture can't be read: it must be a JPEG or PNG.") }
        var shown = picture
        if square, picture.width != picture.height {
            let side = min(picture.width, picture.height), left = (picture.width - side) / 2, top = (picture.height - side) / 2
            var pixels: [UInt8] = []
            pixels.reserveCapacity(side * side * 4)
            for y in top..<(top + side) { pixels += picture.pixels[((y * picture.width + left) * 4)..<((y * picture.width + left + side) * 4)] }
            guard let cut = PhotoPicture(pixels: pixels, width: side, height: side) else { throw McpError("The picture can't be cut.") }
            shown = cut
        }
        guard shown.width >= 160, shown.height >= 160 else { throw McpError("The picture is too small: at least 160 × 160 points are needed.") }
        guard let path = square ? OutgoingFile.cover(shown, PhotoEdit()) : OutgoingFile.jpeg(shown, box: 1920) else { throw McpError("The picture can't be written.") }
        return path
    }
}
