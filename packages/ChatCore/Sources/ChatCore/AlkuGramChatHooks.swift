import LoomUI
import TelegramContext
import TelegramCore

public enum AlkuGramChatHooks {
    public enum Outcome: Equatable { case unchanged, send(String), clear, keep }
    public struct Draft {
        public let context: any AccountContextProtocol, peerId: EnginePeer.Id, peer: EnginePeer?, replyTo: EngineMessage.Id?, text: String
        public init(context: any AccountContextProtocol, peerId: EnginePeer.Id, peer: EnginePeer?, replyTo: EngineMessage.Id?, text: String) { (self.context, self.peerId, self.peer, self.replyTo, self.text) = (context, peerId, peer, replyTo, text) }
        func with(_ text: String) -> Draft { Draft(context: context, peerId: peerId, peer: peer, replyTo: replyTo, text: text) }
    }
    public struct Step {
        public let wants: (Draft) -> Bool, run: (Draft, @escaping (Outcome) -> Void) -> Void
        public let refuseFormatted: ((Draft) -> Void)?
        public init(wants: @escaping (Draft) -> Bool, run: @escaping (Draft, @escaping (Outcome) -> Void) -> Void, refuseFormatted: ((Draft) -> Void)? = nil) { (self.wants, self.run, self.refuseFormatted) = (wants, run, refuseFormatted) }
    }

    public static var plugins: Step?, hidden: Step?
    public static var reveal: ((String) -> (text: String, isBlurred: Bool)?)?
    public static var closedPeers: () -> Set<EnginePeer.Id> = { [] }
    public static var messageMenu: ((any AccountContextProtocol, EngineRawMessage) -> [ContextMenuItem])?
    public static var chatMenu: ((any AccountContextProtocol, EnginePeer.Id) -> [ContextMenuItem])?

    public static func isHidden(_ draft: Draft) -> Bool { hidden?.wants(draft) == true }

    public static func rewrite(_ draft: Draft, done: @escaping (Outcome) -> Void) -> Bool {
        let steps = [plugins, hidden].compactMap { $0 }.filter { $0.wants(draft) }
        guard !steps.isEmpty else { return false }
        run(steps[...], draft, isChanged: false, done)
        return true
    }

    private static func run(_ steps: ArraySlice<Step>, _ draft: Draft, isChanged: Bool, _ done: @escaping (Outcome) -> Void) {
        guard let step = steps.first else { return done(isChanged ? .send(draft.text) : .unchanged) }
        step.run(draft) { outcome in
            switch outcome {
            case .unchanged: run(steps.dropFirst(), draft, isChanged: isChanged, done)
            case let .send(text): run(steps.dropFirst(), draft.with(text), isChanged: isChanged || text != draft.text, done)
            case .clear, .keep: done(outcome)
            }
        }
    }
}
