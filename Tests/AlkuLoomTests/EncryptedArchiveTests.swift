@testable import AlkuLoom
import Foundation
import XCTest

/// The zip is opened here by libarchive, which this program does not use otherwise. Without it these are skipped.
final class EncryptedArchiveTests: XCTestCase {
    private typealias New = @convention(c) () -> OpaquePointer?
    private typealias One = @convention(c) (OpaquePointer?) -> Int32
    private typealias Text = @convention(c) (OpaquePointer?, UnsafePointer<CChar>) -> Int32
    private typealias Open = @convention(c) (OpaquePointer?, UnsafePointer<CChar>, Int) -> Int32
    private typealias Next = @convention(c) (OpaquePointer?, UnsafeMutablePointer<OpaquePointer?>) -> Int32
    private typealias Name = @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
    private typealias Read = @convention(c) (OpaquePointer?, UnsafeMutableRawPointer, Int) -> Int

    private func unzip(_ file: URL, _ password: String?) throws -> [String: Data]? {
        // In the C locale it has no name for a Russian file.
        let before = setlocale(LC_CTYPE, nil).map { String(cString: $0) }
        setlocale(LC_CTYPE, "C.UTF-8")
        defer { if let before { setlocale(LC_CTYPE, before) } }
        guard let library = dlopen("libarchive.so.13", RTLD_NOW) else { throw XCTSkip("no libarchive") }
        func f<T>(_ name: String, _ type: T.Type) -> T { unsafeBitCast(dlsym(library, name), to: type) }
        let archive = f("archive_read_new", New.self)()
        defer { _ = f("archive_read_free", One.self)(archive) }
        _ = f("archive_read_support_format_zip", One.self)(archive)
        if let password { _ = f("archive_read_add_passphrase", Text.self)(archive, password) }
        guard f("archive_read_open_filename", Open.self)(archive, file.path, 65536) == 0 else { return nil }
        var found: [String: Data] = [:], entry: OpaquePointer?
        while true {
            let status = f("archive_read_next_header", Next.self)(archive, &entry)
            if status == 1 { return found }
            // -20: a warning (a name that the C locale cannot spell).
            guard status == 0 || status == -20, let name = f("archive_entry_pathname_utf8", Name.self)(entry) else { return nil }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = f("archive_read_data", Read.self)(archive, &buffer, buffer.count)
                if count < 0 { return nil }
                if count == 0 { break }
                data.append(contentsOf: buffer[..<count])
            }
            found[String(cString: name)] = data
        }
    }

    func testAnotherProgramOpensIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)"), folder = root.appendingPathComponent("Export")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("chats/Марина"), withIntermediateDirectories: true)
        // Longer than a block of the key stream, and an empty one.
        let long = Data((0..<700_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let files = ["index.html": Data("<p>Hello</p>".utf8), "chats/Марина/photo.jpg": long, "empty.txt": Data()]
        for (name, data) in files { try data.write(to: folder.appendingPathComponent(name)) }
        // For a look with other tools: ALKUGRAM_TEST_ZIP=<file> keeps one.
        if let keep = ProcessInfo.processInfo.environment["ALKUGRAM_TEST_ZIP"] {
            let copy = root.appendingPathComponent("copy/Export")
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: folder, to: copy)
            try EncryptedArchive.pack(copy, into: URL(fileURLWithPath: keep), password: ExportPassword("correct horse battery"))
        }
        let zip = root.appendingPathComponent("Export.zip"), password = "пароль с пробелом 1"
        var last = 0.0
        try EncryptedArchive.pack(folder, into: zip, password: ExportPassword(password)) { last = $0 }
        XCTAssertEqual(last, 1, accuracy: 0.001)
        for name in files.keys { XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), name) }

        XCTAssertNil(try unzip(zip, nil))
        XCTAssertNil(try unzip(zip, "something else"))
        let outer = try XCTUnwrap(unzip(zip, password))
        XCTAssertEqual(Array(outer.keys), ["Export.zip"])
        let inner = root.appendingPathComponent("inner.zip")
        try XCTUnwrap(outer["Export.zip"]).write(to: inner)
        let found = try XCTUnwrap(unzip(inner, nil))
        XCTAssertEqual(found.count, 3)
        for (name, data) in files { XCTAssertEqual(found["Export/" + name], data, name) }
        // One changed byte is noticed.
        var broken = try Data(contentsOf: zip)
        broken[broken.count / 2] ^= 1
        try broken.write(to: zip)
        XCTAssertNil(try unzip(zip, password))
    }

    func testNothingIsLeftOfACancelledOne() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)"), folder = root.appendingPathComponent("Export")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: 3_000_000).write(to: folder.appendingPathComponent("a"))
        var calls = 0
        XCTAssertThrowsError(try EncryptedArchive.pack(folder, into: root.appendingPathComponent("Export.zip"), password: ExportPassword("12345678"), isCancelled: { calls += 1; return calls > 15 }))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["Export"])
    }
}
