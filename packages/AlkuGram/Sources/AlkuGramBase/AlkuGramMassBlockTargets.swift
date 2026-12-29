/// Who "Block / Unblock All Members" of a chat is about.
public struct AlkuGramMassBlockTargets {
    public struct Member: Equatable {
        public let id: Int64
        public let isAdmin: Bool, isBot: Bool

        public init(id: Int64, isAdmin: Bool, isBot: Bool) { (self.id, self.isAdmin, self.isBot) = (id, isAdmin, isBot) }
    }

    private let settings: AlkuGramSettings
    private let candidates: [Int64]

    public init(_ members: [Member], own: Int64, settings: AlkuGramSettings) {
        self.settings = settings
        var seen: Set<Int64> = [own]
        candidates = members.filter { member in
            !(settings.massBlockSkipAdmins && member.isAdmin) && !(settings.massBlockSkipBots && member.isBot) && seen.insert(member.id).inserted
        }.map(\.id)
    }

    public var ids: [Int64] { candidates }

    public func targets(block: Bool, contacts: Set<Int64>, blocked: Set<Int64>) -> [Int64] {
        candidates.filter { !(settings.massBlockSkipContacts && contacts.contains($0)) && blocked.contains($0) != block }
    }
}
