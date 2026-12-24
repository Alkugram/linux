import AlkuCore
import Foundation
import TDClient

/// Stories kept to be finished later (the Mac's StoryCreationDrafts): each in a folder of its own with a copy of the
/// photo or video and what was done to it.
public final class StoryDrafts {
    public struct Draft: Codable, Identifiable {
        public var id = UUID()
        public var created = Date()
        /// The file's name in the draft's folder.
        var file: String
        /// `formattedText`.
        var caption = "", period = 24
        /// The photo's crop; the place on the canvas, what is on it, the colours, a video's kept part.
        var cut = PhotoEdit()
        var edit: VideoEdit
        var cover: Double?

        var text: FormattedText { FormattedText(TDObject.parse(caption)) }
    }

    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    private func folder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString) }
    public func path(_ draft: Draft) -> String { folder(draft.id).appendingPathComponent(draft.file).path }

    /// Newest first; a broken one is left out.
    public func list() -> [Draft] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder -> Draft? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("draft.json")), let draft = try? JSONDecoder().decode(Draft.self, from: data),
                  folder.lastPathComponent == draft.id.uuidString, (draft.file as NSString).lastPathComponent == draft.file, FileManager.default.isReadableFile(atPath: path(draft)) else { return nil }
            return draft
        }.sorted { $0.created > $1.created }
    }

    /// Copies the file and writes the draft; one that is there already is written over. Any thread.
    func save(_ draft: Draft, from source: String) throws -> Draft {
        var draft = draft
        let kind = (source as NSString).pathExtension
        draft.file = "media" + (kind.isEmpty ? "" : "." + kind)
        let folder = folder(draft.id), known = FileManager.default.fileExists(atPath: folder.path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            let target = path(draft)
            if source != target {
                try? FileManager.default.removeItem(atPath: target)
                try FileManager.default.copyItem(atPath: source, toPath: target)
            }
            // The stickers' files: TDLib may drop its own.
            for at in draft.edit.story?.elements.indices ?? 0..<0 {
                guard let from = draft.edit.story?.elements[at].sticker?.path else { continue }
                let name = "sticker-\(at)-" + UUID().uuidString.prefix(8) + "." + (from as NSString).pathExtension, to = folder.appendingPathComponent(name).path
                if from.hasPrefix(folder.path + "/") { continue }
                try FileManager.default.copyItem(atPath: from, toPath: to)
                draft.edit.story?.elements[at].sticker?.path = to
            }
            if let from = draft.edit.music?.path, !from.hasPrefix(folder.path + "/") {
                let to = folder.appendingPathComponent("music-" + UUID().uuidString.prefix(8) + "." + (from as NSString).pathExtension).path
                try FileManager.default.copyItem(atPath: from, toPath: to)
                draft.edit.music?.path = to
            }
            try JSONEncoder().encode(draft).write(to: folder.appendingPathComponent("draft.json"), options: .atomic)
        } catch {
            if !known { try? FileManager.default.removeItem(at: folder) }
            throw error
        }
        return draft
    }

    public func remove(_ id: UUID) { try? FileManager.default.removeItem(at: folder(id)) }
}

extension FormattedText {
    /// As a draft's file keeps it.
    var json: String { TDObject(td).json() }
}
