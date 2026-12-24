import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    /// Demo mode's polls: a vote, its return and a stopped poll come back as TDLib's updateMessageContent; voters are the
    /// invented contacts.
    public func installPolls() {
        func change(_ request: TDObject, _ body: (inout [String: Any], inout [[String: Any]]) -> Void) -> TDObject {
            guard let chat = request.int("chat_id"), let id = request.int("message_id"),
                  let message = attached?.history.messages(chat).first(where: { $0.id == id }), var content = message.content?.fields,
                  var poll = content["poll"] as? [String: Any], var options = poll["options"] as? [[String: Any]] else {
                return TDObject("error", ["code": 400, "message": "Message not found"])
            }
            body(&poll, &options)
            let voted = poll["is_closed"] as? Bool == true || options.contains { $0["is_chosen"] as? Bool == true }
            poll["options"] = options
            poll["can_see_results"] = voted
            poll["can_get_voters"] = voted && poll["is_anonymous"] as? Bool == false
            content["poll"] = poll
            server.push(TDObject("updateMessageContent", ["chat_id": chat, "message_id": id, "new_content": content]))
            return TDObject("ok")
        }
        func count(_ poll: inout [String: Any], _ options: inout [[String: Any]]) {
            let votes = options.map { $0["voter_count"] as? Int ?? 0 }, people = max(1, poll["total_voter_count"] as? Int ?? 1)
            for index in options.indices { options[index]["vote_percentage"] = Int((Double(votes[index]) * 100 / Double(people)).rounded()) }
        }
        server.on("getPollVoteStatistics") { _ in
            TDObject("pollVoteStatistics", ["vote_graph": ["@type": "statisticalGraphData", "zoom_token": "",
                                                           "json_data": DemoAdmin.graph([("GTK 4", "BLUE#3497ED", 14, 6), ("Qt 6", "GREEN#34C759", 8, 4)], points: 48, step: 3600)] as [String: Any]])
        }
        server.on("setPollAnswer") { request in
            change(request) { poll, options in
                let picked = Set(request.ints("option_ids").map(Int.init)), before = options.contains { $0["is_chosen"] as? Bool == true }
                for index in options.indices {
                    let was = options[index]["is_chosen"] as? Bool ?? false, now = picked.contains(index)
                    options[index]["is_chosen"] = now
                    options[index]["voter_count"] = (options[index]["voter_count"] as? Int ?? 0) + (now ? 1 : 0) - (was ? 1 : 0)
                }
                poll["total_voter_count"] = (poll["total_voter_count"] as? Int ?? 0) + (picked.isEmpty ? 0 : 1) - (before ? 1 : 0)
                if (poll["type"] as? [String: Any])?["@type"] as? String == "pollTypeQuiz" {
                    poll["type"] = ["@type": "pollTypeQuiz", "correct_option_ids": [1],
                                    "explanation": ["@type": "formattedText", "text": "Phobos and Deimos, found in 1877.", "entities": [[String: Any]]()] as [String: Any]] as [String: Any]
                }
                count(&poll, &options)
            }
        }
        server.on("addPollOption") { request in
            change(request) { _, options in
                options.append(["@type": "pollOption", "id": "\(options.count)", "text": request.object("option")?.object("text")?.fields ?? [:], "voter_count": 0, "vote_percentage": 0,
                                "recent_voter_ids": [[String: Any]](), "is_chosen": false, "is_being_chosen": false, "addition_date": 0])
            }
        }
        server.on("stopPoll") { request in change(request) { poll, options in poll["is_closed"] = true; count(&poll, &options) } }
        server.on("getPollVoters") { [weak self] request in
            guard let chat = request.int("chat_id"), let id = request.int("message_id"),
                  let poll = self?.attached?.history.messages(chat).first(where: { $0.id == id })?.poll,
                  let option = poll.options.first(where: { $0.index == Int(request.int("option_id") ?? -1) }) else { return TDObject("error", ["code": 400, "message": "Poll not found"]) }
            var people: [Int64] = option.chosen ? [self?.attached?.store.myId ?? 0] : []
            people += [2001, 2002, 2003, 2004, 2005, 2006]
            let page = people.prefix(option.votes).dropFirst(Int(request.int("offset") ?? 0)).prefix(Int(request.int("limit") ?? 50))
            let now = Int(Date().timeIntervalSince1970)
            return TDObject("pollVoters", ["total_count": option.votes, "voters": page.enumerated().map { index, user in
                ["@type": "pollVoter", "voter_id": ["@type": "messageSenderUser", "user_id": user] as [String: Any], "date": now - 3600 * (index + 1)] as [String: Any]
            }])
        }
    }
}
