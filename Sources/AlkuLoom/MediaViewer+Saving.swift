import AlkuCore
import Foundation
import LoomCore

/// "Save Video" of a video with qualities (GalleryViewer.showControlsPopoverReady): the original and each quality with its size.
/// The Mac offers the original only to Premium accounts; the server gives it to everybody, so everybody can save it here.
extension MediaViewer {
    func saveItems() -> [Value] {
        guard let item = current, item.selfDestruct == nil, account.store.chats[chatId]?.raw.bool("has_protected_content") != true, !qualities.isEmpty else { return [] }
        let verb = strings("Gallery.Context.SaveVideo", fallback: "Save Video")
        func row(_ id: String, _ title: String, _ size: Int64) -> Value {
            .record(["id": .string("save:" + id), "title": .string("\(verb): \(title)" + (size > 0 ? " (\(ChatHistoryLibrary.prettySized(Int(size))))" : ""))])
        }
        let original = Self.media(item)?.file
        return [row("", strings("Gallery.Context.Original", fallback: "Original"), original?.int("size") ?? 0)] + qualities.map { row(String($0.key), $0.title, $0.size) }
    }

    /// Fetches what is missing and copies it to Downloads; nil: the original.
    func saveVideo(_ key: Int?) {
        guard let item = current, let kind = Self.kind(item), item.selfDestruct == nil else { return }
        let level = key.flatMap { key in VideoLevels.read(item.content).first { $0.key == key } }
        guard let file = level?.file ?? Self.media(item)?.file?.int("id") else { return }
        menuShown = false
        if account.files.path(file) == nil {
            // The Mac's words without their link: its list of downloads does not open from here.
            let text = strings("Gallery.Context.Alert.Downloading", fallback: "Downloading")
            toastText(text.contains("[") ? String(text.prefix { $0 != "[" }).trimmingCharacters(in: .whitespaces) : text)
        }
        // The original joins the list of downloads; a quality is no file of the message that TDLib would list.
        account.files.download(file, message: level == nil && item.id > 0 ? (item.chatId, item.id) : nil) { [weak self] path in
            guard let self else { return }
            guard let path else { print("alkugram: viewer: the file did not come"); return }
            self.save(path, of: item, kind: kind, quality: level?.title)
        }
    }
}
