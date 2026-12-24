import AlkuCore
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import LoomPlatform
import TDClient

/// `mainShell.connecting` for the Mac's main.connecting.loom: the glass pill over the bottom of the chat list while
/// TDLib is not connected (`updateConnectionState`), which widens to its text under the pointer.
public final class ConnectingStatus {
    let strings: Strings
    private var emitters: [UUID: (Value) -> Void] = [:]
    /// TDLib's `ConnectionState` type; ready (nothing shown) until it says otherwise.
    public private(set) var state = "connectionStateReady"
    public var onChange: (() -> Void)?

    public init(strings: Strings) { self.strings = strings }

    /// The words for a state, nil when connected.
    public static func key(_ state: String) -> String? {
        switch state {
        case "connectionStateWaitingForNetwork": return "ConnectionStatus.WaitingForNetwork"
        case "connectionStateConnectingToProxy": return "ConnectionStatus.ConnectingToProxy"
        case "connectionStateConnecting": return "ConnectionStatus.Connecting"
        case "connectionStateUpdating": return "ConnectionStatus.Updating"
        default: return nil
        }
    }

    public var text: String? { Self.key(state).map { strings($0) } }

    static let font = LoomShapedFont.systemFont(ofSize: 13, weight: .medium)

    func value() -> Value {
        guard let text else { return .null }
        return .record(["text": .string(text), "progress": .bool(true), "textWidth": .num(Double(ceil(ChatPaneLibrary.width(text, Self.font))))])
    }

    public func handle(_ update: TDObject) {
        guard update.type == "updateConnectionState", let type = update.object("state")?.type, type != state else { return }
        state = type
        publish()
    }

    /// Again after a change of language.
    public func publish() {
        let value = value()
        for emit in emitters.values { emit(value) }
        onChange?()
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("mainShell.connecting") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.value())
            return { [weak self] in self?.emitters.removeValue(forKey: id) }
        }
    }
}

/// Holds a view at a place of the window that `place` computes from the window's size, and lets every click outside
/// it through.
public final class FloatingHost: LoomCoreView {
    let content: LoomCoreView
    let place: (CGSize) -> CGRect

    public init(_ content: LoomCoreView, place: @escaping (CGSize) -> CGRect) {
        self.content = content
        self.place = place
        super.init(frame: .zero)
        addSubview(content)
    }

    public required init?(coder: NSCoder) { nil }

    public override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        relayout()
    }

    public func relayout() {
        let frame = place(bounds.size)
        if content.frame != frame { content.frame = frame }
    }

    public override func hitTest(_ point: CGPoint) -> LoomCoreView? {
        guard !content.isHidden, let hit = super.hitTest(point), hit !== self else { return nil }
        return hit
    }
}
