import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Recent Actions' Filters (channel.eventfilter.loom): the kinds of events and whose.
public final class AdminFilterPage: AdminPage {
    private let filter: ChatEventLog.Filter
    private var admins: [(id: Int64, creator: Bool)] = []
    private var ready = false

    init(_ admin: Admin, _ chat: Int64, _ filter: ChatEventLog.Filter) {
        self.filter = filter
        super.init(admin, chat, "channel.eventfilter", ["recentActions"])
        state = ["events": .list(filter.events.sorted().map { .string($0) }), "excludedAdmins": .list(filter.excluded.sorted().map { .string("\($0)") }), "expanded": .list(filter.expanded.map { .string($0) })]
    }

    override func start() {
        run { [self] in
            let list = (try? await account.members(chat, "Administrators").members) ?? []
            admins = list.map { (Admin.peer($0), $0.object("status")?.type == "chatMemberStatusCreator") }
            await admin.load(admins.map(\.id))
            ready = true
            update()
        }
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "recentActions.admins") { [unowned self] in
            .record(["ready": .bool(ready), "channel": .bool(rights?.isChannel == true), "antiSpamBot": .null,
                     "admins": .list(admins.map { .record(["id": .string("\($0.id)"), "title": .string(admin.name($0.id)), "role": .string($0.creator ? "creator" : "member")]) })])
        }
    }

    static func filter(_ value: Value?) -> ChatEventLog.Filter? {
        guard case let .record(fields)? = value else { return nil }
        func peers(_ name: String) -> Set<Int64> { Set((fields[name]?.asList ?? []).compactMap { Int64($0.text) }) }
        var filter = ChatEventLog.Filter()
        filter.events = Set((fields["events"]?.asList ?? []).map(\.text))
        filter.excluded = peers("excludedAdmins")
        filter.admins = peers("allAdmins")
        filter.expanded = (fields["expanded"]?.asList ?? []).map(\.text)
        return filter
    }
}

extension Admin {
    /// Opens Filters; `done` gets what was chosen (not when the window was closed).
    public func openFilter(_ chat: Int64, _ filter: ChatEventLog.Filter, done: @escaping (ChatEventLog.Filter) -> Void) {
        AdminFilterPage(self, chat, filter).present { AdminFilterPage.filter($0).map(done) }
    }
}

extension AdminPage {
    /// Opens this page as a modal over whatever is there.
    @discardableResult
    func present(_ done: ((Value?) -> Void)? = nil) -> Modal? { openModal(self, done: done) }
}
