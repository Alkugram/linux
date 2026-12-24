import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// What the viewer offers for a story, yours or not: sharing it, reporting it, hiding its author's stories, and the
/// stealth mode (the Mac's stories.stealthmode.loom). Whatever others can notice goes out only while `poster.mayPost`.
public final class StoryActions {
    private let account: Account
    private let strings: Strings
    private let modals: ModalHost
    private let poster: StoryPoster
    private let share: ChatShare
    private let report: ChatModal

    /// Says something over the story.
    public var notice: (String) -> Void = { _ in }
    public var onPremium: () -> Void = {}

    /// Keeps a story's music: in Saved Messages, or in your profile.
    public static func keep(_ music: StoryItem.Music, toProfile: Bool, me: Int64) -> TDObject {
        toProfile ? TDObject("addProfileAudio", ["audio": music.td])
            : TDObject("sendMessage", ["chat_id": me, "input_message_content": ["@type": "inputMessageAudio", "audio": music.td] as [String: Any]])
    }

    public init(account: Account, strings: Strings, modals: ModalHost, poster: StoryPoster, share: ChatShare, report: ChatModal) {
        self.account = account
        self.strings = strings
        self.modals = modals
        self.poster = poster
        self.share = share
        self.report = report
    }

    private var isPremium: Bool { account.store.users[account.store.myId ?? 0]?.isPremium == true }

    // MARK: Sharing

    /// The share picker (ShareStoryObject): the story to each chat, then the comment. `repost` is its first row.
    public func share(_ item: StoryItem, repost: (() -> Void)? = nil) {
        guard item.canForward else { notice(strings("Story.Input.CantShare")); return }
        share.onSend = { [weak self] targets, comment in
            guard let self, self.poster.mayPost else { return }
            for chat in targets {
                self.account.send(content: item.message, to: chat)
                if !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.account.sendText(comment, to: chat) }
            }
            self.notice(self.strings("Story.Tooltip.MessageSent"))
        }
        share.open([], from: 0, repost: repost)
    }

    // MARK: Reporting

    /// `reportStory`, step by step: the reasons, perhaps more of them, perhaps a comment.
    public func report(_ item: StoryItem, option: String = "", text: String = "") {
        guard poster.mayPost else { return }
        let title = strings("Report.Complicated.Story.Title")
        report.setBusy(true)
        let request = TDObject("reportStory", ["story_poster_chat_id": item.chatId, "story_id": item.id, "option_id": option, "text": text])
        account.client.send(request) { [weak self] result in
            guard let self else { return }
            switch result.type {
            case "reportStoryResultOptionRequired":
                let rows = result.objects("options").map { (id: $0.string("id") ?? "", text: $0.string("text") ?? "") }
                self.report.report(title: title, heading: result.string("title") ?? "", rows: rows, pick: { [weak self] in self?.report(item, option: $0) }, send: { _ in })
            case "reportStoryResultTextRequired":
                let next = result.string("option_id") ?? option
                self.report.report(title: title, heading: "", rows: [],
                                   comment: (self.strings("Report.AdditionText.Placeholder"), self.strings("Report.Complicated.SendReport")),
                                   pick: { _ in }, send: { [weak self] in self?.report(item, option: next, text: $0) })
            case "reportStoryResultOk":
                self.report.close()
                self.notice(self.strings("AlkuGram.Story.Reported"))
            default:
                self.report.close()
                self.notice(self.strings("UnknownError"))
            }
            LoomTransaction.flush()
        }
    }

    // MARK: Hiding someone's stories

    public func isHidden(_ chat: Int64) -> Bool { account.stories.active[chat]?.list == .archive }
    /// Only a chat whose stories are in one of the lists can be moved to the other.
    public func canHide(_ chat: Int64) -> Bool { chat != account.store.myId && account.stories.active[chat]?.list != nil }

    @MainActor public func setHidden(_ chat: Int64, _ hidden: Bool) async {
        let list = hidden ? StoryListKind.archive : .main
        guard await poster.change(TDObject("setChatActiveStoriesList", ["chat_id": chat, "story_list": list.td])) else { notice(strings("UnknownError")); return }
        let store = account.store, user = store.users[chat], name = user.map { $0.firstName.isEmpty ? $0.lastName : $0.firstName } ?? store.chats[chat]?.title ?? ""
        notice(strings("Story.Tooltip." + (hidden ? "Archive" : "Unarchive")).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "%@", with: name))
    }

    // MARK: Stealth mode

    /// Its page, or, while it is on, how long it still lasts.
    public func stealth(closed: @escaping () -> Void = {}) {
        let left = account.stories.stealth.left()
        if left > 0 {
            notice(strings("Story.Tooltip.StealthMode.Active").replacingOccurrences(of: "%1$@", with: StoryStealth.text(left)))
            closed()
            return
        }
        modals.open("stories.stealthmode", libraries: ["storyStealthMode", "time", "format"], implement: { [weak self] libraries in
            libraries.implementSource("storyStealthMode.status") { [weak self] _, _, emit in
                guard let self else { return {} }
                let until = self.account.stories.stealth.cooldownUntil
                emit(.record(["peerPremium": .bool(self.isPremium), "accountPremium": .bool(self.isPremium), "timeDifference": .int(0),
                              "cooldownUntil": until > Int(Date().timeIntervalSince1970) ? .int(until) : .null]))
                return {}
            }
            libraries.implementAction("storyStealthMode.openPremium") { [weak self] _, call in
                call.reply()
                self?.modals.top?.finish(nil)
                self?.onPremium()
            }
        }) { [weak self] value in
            closed()
            guard value == .bool(true) else { return }
            Task { @MainActor [weak self] in await self?.activate(); LoomTransaction.flush() }
        }
    }

    @MainActor private func activate() async {
        guard await poster.change(TDObject("activateStoryStealthMode")) else { notice(strings("UnknownError")); return }
        func minutes(_ period: String, _ usual: Int) -> String { strings.plural("Timer.Minutes", account.option("story_stealth_mode_\(period)_period", usual * 60) / 60) }
        notice(strings("Story.Tooltip.StealthMode.Activate").replacingOccurrences(of: "%1$@", with: minutes("past", 5)).replacingOccurrences(of: "%2$@", with: minutes("future", 25)))
    }
}
