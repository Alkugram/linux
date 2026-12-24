import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient

/// Votes and results of the polls in the history (ChatPollActions, ChatController+PollsActions and
/// PollResultLoomLibrary on the Mac).
public final class HistoryPolls {
    let account: Account
    unowned let history: ChatHistoryLibrary
    let strings: Strings
    let avatars: Avatars
    let modals: ModalHost
    public var onOpenPeer: ((Int64) -> Void)?
    public var onCopy: ((String) -> Void)?
    /// A quiz was answered right (a sound).
    public var onRightAnswer: (() -> Void)?

    public init(account: Account, history: ChatHistoryLibrary, avatars: Avatars, strings: Strings, modals: ModalHost) {
        self.account = account
        self.history = history
        self.avatars = avatars
        self.strings = strings
        self.modals = modals
    }

    /// A click on "poll:<chat>:<message>:<part>".
    public func tap(_ target: String) {
        let parts = target.split(separator: ":").map(String.init)
        guard parts.count == 4, let chat = Int64(parts[1]), let id = Int64(parts[2]),
              let message = account.history.messages(chat).first(where: { $0.id == id }), let poll = message.poll else { return }
        let key = "\(chat):\(id)"
        switch parts[3] {
        case "solution":
            if history.pollSolutions.remove(key) == nil { history.pollSolutions.insert(key) }
            history.setNeedsUpdate()
        case "voters":
            if poll.hasVoted || poll.isClosed { openResults(message, poll) }
        case "action":
            if canVote(message, poll), !poll.hasVoted {
                let picked = history.pollAnswers[key] ?? []
                if !picked.isEmpty { send(picked, message, poll) }
            } else {
                openResults(message, poll)
            }
        default:
            guard let option = Int(parts[3].dropFirst()) else { return }
            if poll.hidesResults {
                modals.toast(strings("ChatPoll.ResultsAfterEnd", fallback: "Results will appear after the poll ends"))
            } else if canVote(message, poll), !poll.hasVoted {
                var picked = history.pollAnswers[key] ?? []
                if picked.remove(option) == nil { picked.insert(option) }
                history.pollAnswers[key] = picked
                if poll.isMultiple { history.setNeedsUpdate() } else { send(picked, message, poll) }
            } else if poll.showsResults, !poll.isAnonymous {
                openResults(message, poll, focus: option)
            }
        }
    }

    private func canVote(_ message: HistoryMessage, _ poll: Poll) -> Bool {
        message.delivery == .sent && message.deletedAt == nil && !poll.isClosed && !poll.isSending && !history.pollSending.contains("\(message.chatId):\(message.id)")
    }

    /// setPollAnswer; no options takes the vote back.
    private func send(_ options: Set<Int>, _ message: HistoryMessage, _ poll: Poll) {
        let key = "\(message.chatId):\(message.id)"
        if !options.isEmpty, let text = restriction(poll) {
            history.pollAnswers[key] = nil
            history.setNeedsUpdate()
            modals.toast(text)
            return
        }
        history.pollSending.insert(key)
        history.setNeedsUpdate()
        account.client.send(TDObject("setPollAnswer", ["chat_id": message.chatId, "message_id": message.id, "option_ids": options.sorted()])) { [weak self] result in
            guard let self else { return }
            self.history.pollSending.remove(key)
            self.history.pollAnswers[key] = nil
            self.history.setNeedsUpdate()
            if result.type == "error" {
                self.modals.toast(self.restriction(poll) ?? result.string("message") ?? "")
            } else if poll.isQuiz, !options.isEmpty, let answered = self.account.history.messages(message.chatId).first(where: { $0.id == message.id })?.poll, answered.options.contains(where: \.chosen) {
                // ChatPollVoteFeedback: confetti for a right answer, the explanation after a wrong one.
                if answered.options.contains(where: { $0.chosen && answered.correct.contains($0.index) }) {
                    Confetti.play?()
                    self.onRightAnswer?()
                } else if answered.explanation != nil { self.history.pollSolutions.insert(key) }
            }
        }
    }

    /// Why the user may not vote, in the Mac's words (pollVoteRestrictionText).
    func restriction(_ poll: Poll) -> String? {
        guard let reason = poll.restriction else { return nil }
        switch reason.type {
        case "pollVoteRestrictionReasonCountryRestricted":
            let countries = (poll.raw.fields["country_codes"] as? [String] ?? []).map { TimeFormat.locale.localizedString(forRegionCode: $0) ?? $0 }
            var names = countries.dropLast().joined(separator: ", ")
            if let last = countries.last { names += (names.isEmpty ? "" : strings("ChatMessageMenuItems.AndJoiner", fallback: " and ")) + last }
            return strings("ChatMessageMenuItems.OnlyUsersFromCountriesCanVote", fallback: "Only users from %1$@ can vote.").replacingOccurrences(of: "%1$@", with: names)
        case "pollVoteRestrictionReasonMembershipRequired":
            guard let title = reason.int("chat_id").flatMap({ account.store.chats[$0]?.title }), !title.isEmpty else {
                return strings("ChatMessageMenuItems.OnlyOldSubscribersCanVote", fallback: "Only subscribers who joined more than 24 hours ago can vote.")
            }
            return strings("ChatMessageMenuItems.OnlySubscribersOfCanVote", fallback: "Only subscribers of %1$@ can vote.").replacingOccurrences(of: "%1$@", with: title)
        default:
            return nil
        }
    }

    // MARK: - The message menu

    public func retract(_ message: HistoryMessage) {
        guard let poll = message.poll, poll.canRetract else { return }
        send([], message, poll)
    }

    public func stop(_ message: HistoryMessage) {
        guard let poll = message.poll, !poll.isClosed else { return }
        let kind = poll.isQuiz ? "Quiz" : "Poll"
        Task { @MainActor in
            guard await modals.confirm(title: strings("Chat.\(kind).Stop.Confirm.Header", fallback: "Stop Poll?"),
                                       text: strings("Chat.\(kind).Stop.Confirm.Text", fallback: "If you stop this poll now, nobody will be able to vote in it anymore. This action cannot be undone."),
                                       ok: strings("Alert.Confirm.Stop", fallback: "Stop")) else { return }
            account.client.send(TDObject("stopPoll", ["chat_id": message.chatId, "message_id": message.id])) { [weak self] result in
                if result.type == "error" { self?.modals.toast(result.string("message") ?? "") }
            }
        }
    }

    // MARK: - Results

    private final class Page {
        var voters: [(id: Int64, date: Int)] = []
        var total: Int?
        var loaded = false, loading = false, ended = false
    }

    /// The Mac's poll results window: voters by option.
    public func openResults(_ message: HistoryMessage, _ poll: Poll, focus: Int? = nil) {
        guard poll.canListVoters else { return }
        let options = poll.options.filter { $0.votes > 0 }
        let pages = Dictionary(uniqueKeysWithValues: options.map { ($0.index, Page()) })
        let canCopy = !account.keepsContent(message.chatId)
        var update: ((Value) -> Void)?
        func spans(_ text: String) -> Value { .list([.record(["text": .string(text)])]) }
        func publish() {
            update?(.record([
                "question": spans(poll.question?.string("text") ?? ""), "canCopy": .bool(canCopy),
                "pages": .record(LoomRecord(Dictionary(uniqueKeysWithValues: pages.map { index, page in
                    ("\(index)", Value.record([
                        "count": page.total.map(Value.int) ?? .null, "loaded": .bool(page.loaded), "loading": .bool(page.loading), "canLoadMore": .bool(!page.ended),
                        "voters": .list(page.voters.map { voter($0.id, $0.date) }),
                    ]))
                }))),
            ]))
        }
        func load(_ index: Int) {
            guard let page = pages[index], !page.loading, !page.ended else { return }
            page.loading = true
            publish()
            account.client.send(TDObject("getPollVoters", ["chat_id": message.chatId, "message_id": message.id, "option_id": index,
                                                           "offset": page.voters.count, "limit": page.loaded ? 50 : 15])) { result in
                page.loading = false
                page.loaded = true
                if result.type == "error" {
                    page.ended = true
                } else {
                    let new = result.objects("voters").compactMap { item in
                        item.object("voter_id").flatMap(Poll.sender).map { (id: $0, date: Int(item.int("date") ?? 0)) }
                    }
                    page.total = result.int("total_count").map(Int.init)
                    page.voters += new.filter { voter in !page.voters.contains { $0.id == voter.id } }
                    page.ended = new.isEmpty || page.voters.count >= (page.total ?? 0)
                }
                publish()
            }
        }
        let ballot: [Value] = poll.options.map { option in
            .record(["id": .string("\(option.index)"), "text": spans(option.string), "votes": .int(option.votes),
                     "voteRatio": .double(poll.total > 0 ? Double(option.votes) * 100 / Double(poll.total) : 0)])
        }
        modals.open("poll.results", state: ["quiz": .bool(poll.isQuiz), "total": .int(poll.total), "ballot": .list(ballot), "focus": focus.map { .string("\($0)") } ?? .null],
                    libraries: ["pollResults"]) { libraries in
            libraries.implementSource("pollResults.state") { _, _, emit in
                update = emit
                publish()
                for option in options { load(option.index) }
                return { update = nil }
            }
            libraries.implementAction("pollResults.loadMore") { args, call in
                if let index = args.first?.asString.flatMap({ Int($0) }) { load(index) }
                call.reply()
            }
            libraries.implementAction("pollResults.copy") { [weak self] args, call in
                let id = args.first?.asString ?? ""
                if canCopy, let text = id == "question" ? poll.question?.string("text") : poll.options.first(where: { "\($0.index)" == id })?.string { self?.onCopy?(text) }
                call.reply()
            }
        } done: { [weak self] value in
            if let id = value?.asString.flatMap({ Int64($0) }) { self?.onOpenPeer?(id) }
        }
    }

    private static let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = TimeFormat.locale
        formatter.setLocalizedDateFormatFromTemplate("dMMMjm")
        return formatter
    }()

    private func voter(_ id: Int64, _ date: Int) -> Value {
        let user = account.store.users[id], chat = account.store.chats[id]
        let name = user?.name ?? chat?.title ?? ""
        let marks = PeerMarks(id, account.store)
        return .record([
            "id": .string("\(id)"), "name": .string(name), "avatar": .string(history.avatarName(id, size: 32)),
            "date": .string(Self.dates.string(from: Date(timeIntervalSince1970: TimeInterval(date)))),
            "badge": .string(marks.badge), "mark": .string(marks.mark), "markWidth": .int(marks.width), "leftMark": .string(marks.leftMark),
            "trustKey": .string(marks.trust),
        ])
    }
}
