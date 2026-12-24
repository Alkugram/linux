import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The window's only content while AlkuGram is locked: the Mac's passcode.coldstart.loom over PasscodeStore. The host puts it in
/// place of everything else (the chats are out of the window, not under a cover) and makes a new one for each lock, so the
/// field is empty and masked every time.
public final class PasscodeLockScreen: LoomCoreView {
    public let content: LoomView
    /// The lock's own dialogs: the window's lie with the chats.
    public let modals: ModalHost
    /// The right passcode was typed.
    public var onUnlock: (() -> Void)?
    /// Log Out was confirmed.
    public var onLogOut: (() -> Void)?
    /// What Log Out warns of; the host knows whether the databases can still be opened.
    public var logOutText: () -> String

    /// Shown in place of the passcode's field when the database's key cannot be had: the reason (a string of
    /// `AlkuGram.Key.…`), whether trying again may help, and what else can be done ("switch", "reset", "quit").
    public struct Recovery {
        public var reason: String
        public var canRetry: Bool
        public var actions: [String]
        public init(reason: String, canRetry: Bool, actions: [String]) { self.reason = reason; self.canRetry = canRetry; self.actions = actions }
    }
    public var recovery: Recovery? { didSet { emit?(state) } }
    public var onRetry: (() -> Void)?
    public var onAction: ((String) -> Void)?

    private let store: PasscodeStore
    private let strings: Strings
    private var emit: ((Value) -> Void)?
    private var verifying = false { didSet { emit?(state) } }
    private var opened = false
    /// A wrong passcode keeps the spinner this long, as on the Mac.
    var holds: TimeInterval = 1

    public init(store: PasscodeStore, strings: Strings, compile: @escaping (_ document: String, _ libraries: LoomLibraries) throws -> LoomView) throws {
        self.store = store
        self.strings = strings
        logOutText = { strings("AlkuGram.Passcode.LogOut") }
        let libraries = Screens.declarations(["ui", "motion", "coldStartLock"]), ui = SettingsUILibrary()
        modals = ModalHost(strings: strings, compile: compile)
        modals.connect(ui)
        ui.onDone = { _ in }
        ui.onResult = { _ in }
        ui.install(into: libraries)
        weak var owner: PasscodeLockScreen?
        libraries.implementSource("coldStartLock.state") { _, _, emit in
            owner?.emit = emit
            emit(owner?.state ?? PasscodeLockScreen.state(verifying: false, recovery: nil))
            return {}
        }
        libraries.implementSource("coldStartLock.appearance") { _, _, emit in
            emit(.record(["bubbled": .bool(false), "sameColors": .bool(true)]))
            return {}
        }
        let actions: [String: (PasscodeLockScreen) -> Void] = ["submit": { $0.submit() }, "logOut": { $0.logOut() }, "retry": { $0.onRetry?() }, "touchId": { _ in }]
        for (name, action) in actions {
            libraries.implementAction("coldStartLock." + name) { _, call in
                if let owner { action(owner) }
                call.reply()
            }
        }
        libraries.implementAction("coldStartLock.action") { args, call in
            if let owner, let index = args.first?.asInt, let actions = owner.recovery?.actions, actions.indices.contains(index) { owner.onAction?(actions[index]) }
            call.reply()
        }
        content = try compile("passcode.coldstart", libraries)
        super.init(frame: .zero)
        owner = self
        // The source may have started before the owner was known.
        if emit == nil { emit = { [weak self] in self?.content.runtime.set("lock", $0) } }
        content.secretField("coldStartLock.passcode").onSubmit = { [weak self] _ in self?.submit() }
        addSubview(content)
        addSubview(modals.view)
    }

    public required init?(coder: NSCoder) { nil }

    public override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        content.frame = CGRect(origin: .zero, size: newSize)
        modals.view.frame = CGRect(origin: .zero, size: newSize)
    }

    /// Puts the caret into the field (once the screen is in the window).
    public func focus() { _ = content.focusField(id: "passcode") }

    private static func state(verifying: Bool, recovery: Recovery?) -> Value {
        .record(["coldStart": .bool(false), "logout": .bool(recovery == nil), "touchId": .bool(false), "verifying": .bool(verifying),
                 "recovery": recovery.map { .string($0.reason) } ?? .null, "canRetry": .bool(recovery?.canRetry == true),
                 "actions": .list((recovery?.actions ?? []).map { .string($0) })])
    }
    private var state: Value { Self.state(verifying: verifying, recovery: recovery) }

    public func submit() {
        guard !verifying, !opened, recovery == nil, !modals.isOpen else { return }
        let field = content.secretField("coldStartLock.passcode"), typed = field.text
        guard !typed.isEmpty else { reject(); return }
        verifying = true
        let start = Date()
        store.check(typed) { [weak self] answer in
            guard let self else { return }
            switch answer {
            case .right:
                self.opened = true
                field.clear()
                self.onUnlock?()
            case .wrong:
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, self.holds - Date().timeIntervalSince(start))) { [weak self] in
                    self?.verifying = false
                    self?.reject()
                    LoomTransaction.flush()
                }
            case let .wait(seconds):
                self.verifying = false
                self.reject()
                self.modals.toast(self.strings.plural("PasscodeController.Cooldown", seconds).replacingOccurrences(of: "%1$d", with: String(seconds)))
            }
            LoomTransaction.flush()
        }
    }

    private func reject() {
        content.handle("lockRejected")
        content.handle("lockFocus")
    }

    private func logOut() {
        guard !opened, !modals.isOpen else { return }
        modals.openAlert(title: strings("Account.Confirm.Logout"), text: logOutText(),
                         buttons: [.init("ok", strings("AccountSettings.Logout"), .red), .init("cancel", strings("Modal.Cancel"))]) { [weak self] id, _ in
            if id == "ok" { self?.onLogOut?() } else { self?.focus() }
        }
    }
}
