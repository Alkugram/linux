import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The libraries of the Mac's New Group, New Channel and channel introduction pages: createChannel, groupCreate,
/// channelIntro, peers and navigate (group.create, channel.create, compose.channel_intro).
public final class ComposeLibrary {
    public static let libraryNames = ["createChannel", "groupCreate", "channelIntro", "peers", "navigate", "ui", "motion"]

    let account: Account
    let avatars: Avatars
    let strings: Strings
    /// Picks a picture: the path of a square JPEG made of it, or nil.
    public var onPickPhoto: ((@escaping (String?) -> Void) -> Void)?
    /// Picks people for the group, but not these.
    public var onAddMembers: ((_ except: [Int64], _ done: @escaping ([Int64]) -> Void) -> Void)?
    /// The group or channel exists: open it.
    public var onGroup: ((_ chat: Int64, _ refused: [Int64]) -> Void)?
    public var onIntroNext: (() -> Void)?
    public var onError: ((String) -> Void)?
    public var onLink: ((String) -> Void)?
    /// The files behind the pictures the pages show, by image name.
    private var photos: [String: String] = [:]
    /// The account is in too many groups and channels to make another.
    public var onTooMany: (() -> Void)?
    private var peerSources: [UUID: () -> Void] = [:]
    /// People picked before the New Group page opened.
    public var firstMembers: [Int64] = []

    public init(account: Account, avatars: Avatars, strings: Strings) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
    }

    /// The file behind an image name of a page's `photo`.
    public func path(_ image: String) -> String? { photos[image] }

    /// People or their status changed.
    public func update() { for emit in peerSources.values { emit() } }

    static func ids(_ value: Value?) -> [Int64] { (value?.asList ?? []).compactMap { Int64($0.text) } }

    public func install(into libraries: LoomLibraries) {
        func text(_ args: [Value], _ i: Int) -> String { args.indices.contains(i) && !args[i].isNull ? args[i].text : "" }
        // createChannel
        libraries.implementSource("createChannel.options") { _, _, emit in
            // Our pages never require a public link: it is asked after the channel is made, as on the Mac.
            emit(.record(["ready": .bool(true), "requiresUsername": .bool(false), "prefix": .string("t.me/"), "channels": .list([])]))
            return {}
        }
        libraries.implementSource("createChannel.validateUsername") { [weak self] args, _, emit in
            let name = text(args, 0)
            guard let self, name.utf16.count >= 5 else { emit(.null); return {} }
            func say(_ status: String) { emit(.record(["username": .string(name), "status": .string(status)])) }
            if let problem = Account.usernameProblem(name) { say(problem); return {} }
            say("checking")
            var cancelled = false
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !cancelled else { return }
                let status = await self.account.checkUsername(name)
                if !cancelled { say(status) }
            }
            return { cancelled = true }
        }
        libraries.implementAction("createChannel.revoke") { args, call in call.send(text(args, 0), [.bool(false)]); call.reply() }
        libraries.implementAction("createChannel.pickPhoto") { [weak self] args, call in
            let event = text(args, 0)
            self?.onPickPhoto? { path in
                guard let self, let path else { return }
                // The avatar's own drawing: a round picture of the file.
                let name = "avatar:photo:52:" + path
                self.photos[name] = path
                call.send(event, [.string(name)])
            }
            call.reply()
        }
        libraries.implementAction("createChannel.removePhoto") { _, call in call.reply() }
        libraries.implementAction("createChannel.inactiveChannels") { [weak self] _, call in
            if let open = self?.onTooMany { open(); call.reply(); return }
            self?.onError?(self?.strings("Create.ChannelsTooMuch", fallback: "Sorry, you are a member of too many groups and channels.") ?? "")
            call.reply()
        }
        libraries.implementAction("createChannel.create") { [weak self] args, call in
            // create(event, name, about, username, photo)
            call.reply()
            guard let self else { return }
            let event = text(args, 0)
            Task { @MainActor in
                do {
                    let chat = try await self.account.createChannel(title: text(args, 1), about: text(args, 2), photo: self.path(text(args, 4)))
                    call.send(event, [.string("\(chat)"), .null, .bool(false)])
                } catch {
                    let message = (error as? TDError)?.message ?? ""
                    call.send(event, [.null, message.isEmpty ? .null : .string(message), .bool(message == "CHANNELS_TOO_MUCH")])
                }
            }
        }
        // groupCreate
        libraries.implementSource("groupCreate.suggestedTitle") { [weak self] _, _, emit in
            // "Me & A, B" for fewer than five members.
            guard let self, let me = self.account.store.myId.flatMap({ self.account.store.users[$0] }), (1..<5).contains(self.firstMembers.count) else { emit(.string("")); return {} }
            func first(_ user: UserSummary) -> String { user.firstName.isEmpty ? user.name : user.firstName }
            emit(.string(first(me) + " & " + self.firstMembers.compactMap { self.account.store.users[$0].map(first) }.joined(separator: ", ")))
            return {}
        }
        libraries.implementSource("groupCreate.autoremove") { [weak self] _, _, emit in
            guard let self else { return {} }
            Task { @MainActor in
                let time = try? await self.account.client.request(TDObject("getDefaultMessageAutoDeleteTime"))
                self.defaultTimer = Int(time?.int("time") ?? 0)
                emit(.record(["available": .bool(time?.type == "messageAutoDeleteTime"), "timeout": .num(Double(time?.int("time") ?? 0))]))
            }
            return {}
        }
        libraries.implement("groupCreate.timerTitle") { args in Self.interval(args.first?.asDouble.map { Int($0) } ?? 0) }
        libraries.implementAction("groupCreate.step") { _, call in call.reply() }
        libraries.implementAction("groupCreate.addMembers") { [weak self] args, call in
            let event = text(args, 0)
            self?.onAddMembers?(Self.ids(args.count > 1 ? args[1] : nil)) { ids in call.send(event, [.list(ids.map { .string("\($0)") })]) }
            call.reply()
        }
        libraries.implementAction("groupCreate.create") { [weak self] args, call in
            // create(event, title, photo, peerIds, autoremove, username)
            call.reply()
            guard let self else { return }
            let event = text(args, 0)
            Task { @MainActor in
                do {
                    let (chat, refused) = try await self.account.createGroup(
                        title: text(args, 1), members: Self.ids(args.count > 3 ? args[3] : nil), autoDelete: args.count > 4 ? args[4].asDouble.map { Int($0) } ?? self.defaultTimer : self.defaultTimer,
                        photo: self.path(text(args, 2)))
                    call.send(event, [.bool(true)])
                    self.onGroup?(chat, refused)
                } catch {
                    let message = (error as? TDError)?.message ?? ""
                    self.onError?(message.isEmpty ? self.strings("UnknownError", fallback: "An error occurred.") : message)
                    call.send(event, [.bool(false)])
                }
            }
        }
        libraries.implementAction("channelIntro.next") { [weak self] _, call in self?.onIntroNext?(); call.reply() }
        libraries.implementAction("navigate.link") { [weak self] args, call in self?.onLink?(text(args, 0)); call.reply() }
        libraries.implementSource("peers.get") { [weak self] args, _, emit in
            guard let self else { return {} }
            let ids = Self.ids(args.first), key = UUID()
            let send = { [weak self] in if let self { emit(self.peers(ids)) } }
            self.peerSources[key] = send
            send()
            Task { @MainActor in await self.account.loadUsers(ids); send() }
            return { [weak self] in self?.peerSources[key] = nil }
        }
    }

    /// The account's own timer, used when the page's was not touched (the page sends nil then).
    var defaultTimer = 0

    func peers(_ ids: [Int64]) -> Value {
        .list(ids.compactMap { id -> Value? in
            guard let user = account.store.users[id] else { return nil }
            let bot = user.type == "userTypeBot", marks = PeerMarks(id, account.store)
            let status = bot ? (strings("Presence.bot"), false) : PeerStatus.presence(account.store.statuses[id], strings: strings)
            return .record([
                "id": .string("\(id)"), "title": .string(user.name), "status": .string(status.0), "statusColor": .string(status.1 ? "accent" : "secondary"),
                "username": .string(user.username ?? ""), "avatar": .string(avatars.name(forUser: user, id: id, size: 32)), "verified": .bool(user.isVerified),
                "premium": .bool(user.isPremium), "scam": .bool(marks.isScam), "fake": .bool(marks.isFake), "bot": .bool(bot), "user": .bool(true), "group": .bool(false), "channel": .bool(false),
            ])
        })
    }

    /// `groupCreate.timerTitle`: the largest unit that divides the interval.
    static func interval(_ seconds: Int) -> Value {
        let units: [(String, Int)] = [("years", 31_536_000), ("months", 2_592_000), ("weeks", 604_800), ("days", 86_400), ("hours", 3600), ("minutes", 60), ("seconds", 1)]
        let unit = units.first { seconds >= $0.1 && seconds % $0.1 == 0 } ?? units[6]
        return .record(["unit": .string(unit.0), "count": .num(Double(seconds / unit.1))])
    }
}
