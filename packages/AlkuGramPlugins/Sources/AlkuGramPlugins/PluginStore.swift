import AlkuPluginKit
import ContentDigest
import Foundation
import PlatformServices

struct PluginAgreement: Codable, Equatable {
    var hash: String
    var permissions: [PluginPermission]
    var from: String
    var date: Date
}

final class PluginStore {
    struct State: Codable {
        var enabled: Set<String> = []
        var agreements: [String: PluginAgreement] = [:]
        var stopped: [String: String] = [:]
    }

    let folder: URL
    private(set) var state = State()
    private var values: [String: [String: Any]] = [:]
    private var unsaved = Set<String>()

    init(folder: URL) {
        self.folder = folder
        let files = FileManager.default
        for url in [folder, folder.appendingPathComponent("storage")] {
            try? files.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let data = try? Data(contentsOf: stateURL), let read = try? decoder.decode(State.self, from: data) { state = read }
    }

    private var stateURL: URL { folder.appendingPathComponent("plugins.json") }

    @discardableResult
    func change(_ body: (inout State) -> Void) -> Bool {
        body(&state)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return (try? encoder.encode(state)).map { PlatformFiles.save(Array($0), to: stateURL) } ?? false
    }

    private func url(_ id: String, python: Bool) -> URL { folder.appendingPathComponent(id + (python ? ".plugin" : ".js")) }

    func source(_ id: String) -> String? {
        for python in [true, false] {
            let file = url(id, python: python)
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true, (values.fileSize ?? .max) <= PluginLimits.source else { continue }
            if let source = try? String(contentsOf: file, encoding: .utf8) { return source }
        }
        return nil
    }

    func ids() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return Array(Set(files.filter { ["js", "plugin"].contains($0.pathExtension) }.map { $0.deletingPathExtension().lastPathComponent })).sorted()
    }

    func write(_ source: String, info: PluginInfo) -> Bool {
        guard PlatformFiles.save(Array(source.utf8), to: url(info.id, python: info.isPython)) else { return false }
        try? FileManager.default.removeItem(at: url(info.id, python: !info.isPython))
        return true
    }

    func remove(_ id: String) {
        for python in [true, false] { try? FileManager.default.removeItem(at: url(id, python: python)) }
        values[id] = [:]
        unsaved.remove(id)
        try? FileManager.default.removeItem(at: storageURL(id))
        change { $0.enabled.remove(id); $0.agreements[id] = nil; $0.stopped[id] = nil }
    }

    static func hash(_ source: String) -> String { SHA256Digest.hexadecimal(SHA256Digest.hash(Array(source.utf8))) }

    private func storageURL(_ id: String) -> URL { folder.appendingPathComponent("storage/\(id).json") }

    func storage(_ id: String) -> [String: Any] {
        if let known = values[id] { return known }
        let read = (try? Data(contentsOf: storageURL(id))).flatMap { PluginPipe.object($0) } ?? [:]
        values[id] = read
        return read
    }

    func setStorage(_ id: String, _ new: [String: Any]) -> Bool {
        guard JSONSerialization.isValidJSONObject(new), let data = try? JSONSerialization.data(withJSONObject: new), data.count <= PluginLimits.storage else { return false }
        values[id] = new
        if unsaved.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.save() } }
        unsaved.insert(id)
        return true
    }

    func save() {
        for id in unsaved {
            guard let data = try? JSONSerialization.data(withJSONObject: values[id] ?? [:], options: [.sortedKeys]) else { continue }
            PlatformFiles.save(Array(data), to: storageURL(id))
        }
        unsaved = []
    }
}
