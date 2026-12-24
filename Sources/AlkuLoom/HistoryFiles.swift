import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient

/// Files in the history: what a file row shows while its file is downloaded or sent (ChatLoomDrawnAudioLive for the
/// "file" kind), and what its button, thumbnail and "Show in Folder" do. Progress goes to the history document's `live`
/// state, so the rows are not laid out again for it.
public final class HistoryFiles {
    let account: Account
    unowned let history: ChatHistoryLibrary
    let strings: Strings
    /// The rows' live records by row key; the voice player's join them in the host.
    public var onLive: (([String: Value]) -> Void)?
    /// Opens a file with the desktop's application, or shows it in its folder.
    public var onOpen: ((String) -> Void)?
    public var onReveal: ((String) -> Void)?
    public var onToast: ((String) -> Void)?
    /// Asks where to save (the suggested name), and gives the path.
    public var onSaveDialog: ((String, @escaping (String?) -> Void) -> Void)?

    private var live: [String: Value] = [:]
    private var scheduled = false
    /// The files whose finished download changes the rows.
    private var finished = false

    public init(account: Account, history: ChatHistoryLibrary, strings: Strings) {
        self.account = account
        self.history = history
        self.strings = strings
        account.files.onChange { [weak self] id in self?.changed(id) }
        history.onPublished = { [weak self] in self?.publish() }
    }

    /// TDLib reports a download many times a second; the rows follow 10 times.
    private func changed(_ id: Int64) {
        guard history.transferFiles.contains(id) else { return }
        if account.files.path(id) != nil { finished = true }
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.scheduled = false
            if self.finished || self.history.hasMediaTransfers {
                self.finished = false
                self.history.setNeedsUpdate()
            }
            self.publish()
        }
    }

    public func publish() {
        var records: [String: Value] = [:]
        for (key, value) in history.presentations {
            guard case let .record(row) = value, case let .record(audio)? = row["audio"], let id = history.rowMessages[key] else { continue }
            if case let .list(slots)? = audio["slots"] {
                for case let .record(slot) in slots {
                    guard let name = slot["id"]?.asString, let message = message(name), let record = history.fileLive(message, group: audio["g"], rest: slot["l"]) else { continue }
                    records[name] = record
                }
            } else if let chat = history.chatId, let message = message("\(chat):\(id)"), let record = history.fileLive(message, group: audio["g"], rest: audio["l"]) {
                records["\(key)"] = record
            }
        }
        guard records != live else { return }
        live = records
        onLive?(records)
    }

    func message(_ name: String) -> HistoryMessage? {
        let ids = name.split(separator: ":").compactMap { Int64($0) }
        guard ids.count == 2 else { return nil }
        return account.history.messages(ids[0]).first { $0.id == ids[1] }
    }

    /// A click on "file:<chat>:<message>:<part>": `button` (the circle), `thumb`, `download`, `folder`.
    public func tap(_ target: String) {
        let parts = target.split(separator: ":").map(String.init)
        guard parts.count == 4, let message = message("\(parts[1]):\(parts[2])"), let file = message.file, let id = file.int("id") else { return }
        let state = account.files.state(file)
        let part = parts[3]
        if state.isUploading || message.delivery == .pending {
            // The Mac's circle cancels a message that is still being sent.
            if part == "button" { account.deleteMessages(message.chatId, [message.id], revoke: true) }
        } else if state.isDownloading {
            if part != "thumb" { account.files.cancel(id) }
        } else if let path = state.path {
            if part == "folder" { onReveal?(path) } else { open(path, message) }
        } else {
            download(message)
        }
        publish()
    }

    /// Downloads a message's file, saying so when it fails.
    public func download(_ message: HistoryMessage, then: ((String) -> Void)? = nil) {
        guard let id = message.file?.int("id") else { return }
        Lockdown.download(message) { [weak self] in
            self?.account.files.download(id, message: (message.chatId, message.id)) { path in
                if let path { then?(path) }
            }
            self?.publish()
        }
    }

    /// Hands a file to the desktop, except a program or a shortcut, which is only shown in its folder.
    public func open(_ path: String, _ message: HistoryMessage) {
        Lockdown.openFile(message) { [weak self] opens in
            guard let self else { return }
            if opens, FileOpening.mayOpen(path: path, name: message.fileName) {
                self.onOpen?(path)
            } else {
                self.onReveal?(path)
                self.onToast?(self.strings("AlkuGram.File.Program", fallback: "This file may be a program, so it is shown in its folder instead of being opened."))
            }
        }
    }

    // MARK: - Saving

    /// Save As… (the message menu): the file is downloaded first when it is not here.
    public func save(_ message: HistoryMessage) {
        guard let file = message.file else { return }
        Lockdown.export(message) { [weak self] in self?.saveCleared(message, file) }
    }

    private func saveCleared(_ message: HistoryMessage, _ file: TDObject) {
        let name = message.fileName
        onSaveDialog?(name) { [weak self] target in
            guard let self, let target else { return }
            let state = self.account.files.state(file)
            if let path = state.path {
                self.copy(path, to: target)
            } else {
                self.onToast?(self.strings("AlkuGram.File.SavesLater", fallback: "The file will be saved when it has been downloaded."))
                self.download(message) { [weak self] path in self?.copy(path, to: target) }
            }
        }
    }

    private func copy(_ source: String, to target: String) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failure: String?
            do {
                // The dialog has already asked before replacing a file.
                if FileManager.default.fileExists(atPath: target) { try FileManager.default.removeItem(atPath: target) }
                try FileManager.default.copyItem(atPath: source, toPath: target)
            } catch { failure = error.localizedDescription }
            DispatchQueue.main.async {
                guard let self else { return }
                if let failure { self.onToast?(failure); return }
                print("alkugram: file saved to \(target)")
                self.onToast?(self.strings("AlkuGram.File.Saved", fallback: "Saved: %@").replacingOccurrences(of: "%@", with: (target as NSString).lastPathComponent))
            }
        }
    }
}

extension ChatHistoryLibrary {
    /// The live record of a file row (ChatLoomDrawnAudioLive.record, .file). `group`: the row's `g`, which the document
    /// compares before it takes a live record.
    /// A song or a voice message only while it is sent or fetched; `rest`: its record at rest.
    func fileLive(_ message: HistoryMessage, group: Value?, rest: Value? = nil) -> Value? {
        if ["messageAudio", "messageVoiceNote", "messageVideoNote"].contains(message.contentType) {
            let state = account.files.state(message.file)
            guard message.delivery == .pending || state.isDownloading, case let .record(own)? = rest else { return nil }
            var live = Dictionary(uniqueKeysWithValues: own.map { ($0.key, $0.value) })
            if let group { live["g"] = group }
            if message.contentType == "messageAudio" { live["prog"] = .bool(true) }
            live["st"] = .string("fetching")
            live["p"] = .num(state.progress)
            live["badge"] = nil
            return .record(LoomRecord(live))
        }
        guard message.contentType == "messageDocument", let document = message.content?.object("document"), let file = document.object("document") else { return nil }
        let state = account.files.state(file)
        let sending = message.delivery == .pending
        let active = state.isActive || sending
        let progress = state.progress
        var live: [String: Value] = [:]
        if let group { live["g"] = group }
        let glyph = state.isLocal && !sending
        if hasThumbnail(document) {
            if !glyph { live["tst"] = .string(active ? "fetching" : "remote"); live["tp"] = .num(active ? max(0.05, progress) : 0) }
        } else {
            live["st"] = .string(active ? "fetching" : state.isLocal ? "icon" : "remote")
            live["p"] = .num(active ? max(0.1, progress) : 0)
            live["ic"] = .string(message.isIncoming ? "icon.fileThumbIn" : "icon.fileThumbOut")
        }
        if active {
            live["a"] = .string("text")
            live["at"] = .string(sending
                ? strings("Messages.File.State.FetchingOut_2", fallback: "%@ uploaded").replacingOccurrences(of: "%@", with: "\(Int(progress * 100))%")
                : Self.prettySized(Int(Double(state.size) * progress), decimal: true) + " / " + Self.prettySized(Int(state.size)))
        } else {
            live["a"] = .string(state.isLocal ? "finder" : "download")
        }
        return .record(live)
    }

    func hasThumbnail(_ document: TDObject) -> Bool {
        document.object("thumbnail")?.object("file") != nil || !(document.object("minithumbnail")?.string("data") ?? "").isEmpty
    }
}
