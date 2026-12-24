import AlkuCore
import Foundation
import TDClient

/// The preview of the first link in the composer's text (the Mac's ChatUrlPreviewModel), and how the message shows it:
/// not at all, above or below the text, with a large or a small picture. TDLib's `getLinkPreview` makes it; what is
/// chosen here goes out as `link_preview_options`.
public final class ComposerLink {
    let account: Account
    /// The preview over the field; nil: none (yet).
    public private(set) var preview: TDObject?
    /// What was chosen for these links.
    public private(set) var options = SendOptions.LinkPreview()
    public var onChange: (() -> Void)?
    /// Typing pauses this long before TDLib is asked.
    public var delay: TimeInterval = 0.4
    /// Whether links in a secret chat may be looked up, which tells the server of them; nil: the user was not asked yet.
    public var allowsSecret: () -> Bool? = { nil }

    /// The links the preview and the options are for.
    private var links: [String] = []
    private var generation = 0
    private var timer: Timer?

    init(account: Account) { self.account = account }

    private static let pattern = try? NSRegularExpression(pattern: #"(?i)(?<![\w@./:])(?:(?:https?|ftp|tg|ton)://[^\s<>"«»]+|(?:[\p{L}\p{N}](?:[\p{L}\p{N}-]*[\p{L}\p{N}])?\.)+\p{L}{2,}(?::\d+)?(?:[/?#][^\s<>"«»]*)?)"#)

    /// The links TDLib would look at, in order: formatted ones and those typed as they are.
    static func links(_ content: FormattedText) -> [String] {
        var found: [(Int, String)] = content.runs.compactMap { if case let .link(url) = $0.style { return ($0.range.lowerBound, url) } else { return nil } }
        // Code has no links.
        let code = content.runs.filter { $0.style.family == .code || $0.style.family == .pre }.map(\.range)
        for match in pattern?.matches(in: content.text, range: NSRange(location: 0, length: content.length)) ?? [] where !code.contains(where: { $0.contains(match.range.location) }) {
            found.append((match.range.location, (content.text as NSString).substring(with: match.range)))
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// The field's text changed. `allowed`: the chat and the message take a preview.
    func update(_ content: FormattedText, secret: Bool, allowed: Bool) {
        let now = allowed ? Self.links(content) : []
        guard now != links else { return }
        links = now
        generation += 1
        timer?.invalidate()
        timer = nil
        guard !now.isEmpty else {
            options = SendOptions.LinkPreview()
            if preview != nil { preview = nil; onChange?() }
            return
        }
        if secret, allowsSecret() != true {
            // Not looked up, and not by the send either.
            options.disabled = true
            return
        }
        let asked = generation
        let timer = Timer.after(delay) { [weak self] _ in self?.ask(content, asked) }
        if delay == 0 { timer.fire() } else { RunLoop.main.add(timer, forMode: .common) }
        self.timer = timer
    }
    var onAnswer: (() -> Void)?
    /// The user answered about secret chats: the text is looked at again.
    public func lookAgain() {
        guard !links.isEmpty else { return }
        links = []
        options = SendOptions.LinkPreview()
        if preview != nil { preview = nil; onChange?() }
        onAnswer?()
    }

    private func ask(_ content: FormattedText, _ asked: Int) {
        account.client.send(TDObject("getLinkPreview", ["text": content.readingMarkdown.td])) { [weak self] answer in
            guard let self, self.generation == asked else { return }
            // A link without a preview is an error for TDLib, and nothing to tell.
            let found = answer.type == "linkPreview" ? answer : nil
            // Another link: what was chosen for the one before does not hold.
            if found?.string("url") != self.preview?.string("url") { self.options = SendOptions.LinkPreview(url: found?.string("url") ?? "") }
            self.preview = found
            self.onChange?()
        }
    }

    /// A message is edited: its preview, and how it shows it.
    func begin(_ message: HistoryMessage) {
        generation += 1
        timer?.invalidate()
        let content = message.content
        links = Self.links(ChatPaneLibrary.formatted(message))
        preview = content?.object("link_preview")
        let given = content?.object("link_preview_options")
        options = SendOptions.LinkPreview(disabled: given?.bool("is_disabled") ?? false, url: given?.string("url") ?? preview?.string("url") ?? "",
                                          size: given?.bool("force_small_media") == true ? .small : given?.bool("force_large_media") == true ? .large : .automatic,
                                          aboveText: given?.bool("show_above_text") ?? preview?.bool("show_above_text") ?? false)
        if options.disabled { preview = nil }
        onChange?()
    }

    public func reset() {
        generation += 1
        timer?.invalidate()
        links = []
        options = SendOptions.LinkPreview()
        if preview != nil { preview = nil; onChange?() }
    }

    // MARK: Choices

    public var isLarge: Bool { options.size == .large || options.size == .automatic && preview?.bool("show_large_media") == true }
    public var canResize: Bool { preview?.bool("has_large_media") == true }
    public func setAbove(_ above: Bool) { options.aboveText = above; onChange?() }
    public func setLarge(_ large: Bool) { options.size = large ? .large : .small; onChange?() }
    /// No preview for these links.
    public func remove() {
        options = SendOptions.LinkPreview(disabled: true)
        preview = nil
        onChange?()
    }

    /// What the message is sent with; nil: as TDLib would do it.
    var chosen: SendOptions.LinkPreview? {
        if options.disabled { return SendOptions.LinkPreview(disabled: true) }
        guard !links.isEmpty, options.aboveText || options.size != .automatic else { return nil }
        return options
    }

    /// The bar's two lines.
    var title: String { preview?.string("site_name").flatMap { $0.isEmpty ? nil : $0 } ?? preview?.string("display_url") ?? "" }
    var text: String {
        [preview?.string("title"), preview?.object("description")?.string("text"), preview?.string("author"), preview?.string("display_url")].compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }
}
