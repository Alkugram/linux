import AlkuGramBase
import InputDataUI
import LoomCore
import PlatformServices
import TelegramContext
import TelegramCore

/// Chats and folders behind the fingerprint reader or the app's passcode.
public enum AlkuGramLock {
    static var hasPasscode: (any AccountContextProtocol) -> Bool = { $0.sharedContext.appEncryptionValue.hasPasscode() }
    static var present: (any AccountContextProtocol, [String: Value], @escaping (Value) -> Void, @escaping () -> Void) -> Bool = { context, state, result, close in
        LoomScreens.present("passcode.unlock", context: context, state: state, onResult: result, onClose: close) != nil
    }

    public static func canAsk(_ context: any AccountContextProtocol) -> Bool {
        Platform.current.userVerification.isAvailable || hasPasscode(context)
    }

    /// Without a reader and a passcode there is nothing to ask for: the answer is yes, as on a Mac without a password.
    public static func authenticate(_ context: any AccountContextProtocol, reason: String, completion: @escaping (Bool) -> Void) {
        guard canAsk(context) else { return completion(true) }
        let hasReader = Platform.current.userVerification.isAvailable
        var isAnswered = false
        let answer: (Bool) -> Void = { unlocked in
            guard !isAnswered else { return }
            isAnswered = true
            completion(unlocked)
        }
        let state: [String: Value] = ["texts": texts(reason: reason, hasReader: hasReader), "hasPasscode": .bool(hasPasscode(context))]
        if !present(context, state, { answer($0 == .bool(true)) }, { answer(false) }) { answer(false) }
    }

    static func texts(reason: String, hasReader: Bool) -> Value {
        .record([
            "title": .string(reason), "wrong": .string(alkuL("Неверный код-пароль", "Wrong passcode")),
            "placeholder": .string(alkuL("Код-пароль приложения", "App passcode")), "ok": .string(alkuL("Открыть", "Unlock")),
            "fingerprint": .string(hasReader ? alkuL("Приложите палец к сканеру", "Touch the fingerprint reader") : "")
        ])
    }

    /// A lock that nothing could open again is not set.
    public static func refusesToLock(_ context: any AccountContextProtocol) -> Bool {
        guard !canAsk(context) else { return false }
        LoomAppUI.info(alkuL("Сначала установите код-пароль приложения: Настройки → Конфиденциальность → Код-пароль. Без него замок нечем открыть.",
                             "Set an app passcode first: Settings → Privacy and Security → Local Passcode. Without it nothing could open the lock."), for: context.window)
        return true
    }

    public static func openChat(_ peerId: EnginePeer.Id, in context: any AccountContextProtocol, rules: AlkuGramChatRules = .shared, cancelled: @escaping () -> Void = {}, open: @escaping () -> Void) {
        let id = peerId.toInt64()
        guard !rules.isOpen(id) else { return open() }
        authenticate(context, reason: alkuL("Чат защищён. Подтвердите, что это вы.", "This chat is locked. Confirm that it’s you.")) { unlocked in
            guard unlocked else { return cancelled() }
            rules.markUnlocked(id)
            open()
        }
    }

    public static func openFolder(_ id: Int32, in context: any AccountContextProtocol, rules: AlkuGramChatRules = .shared, cancelled: @escaping () -> Void = {}, open: @escaping () -> Void) {
        authenticate(context, reason: alkuL("Папка защищена. Подтвердите, что это вы.", "This folder is locked. Confirm that it’s you.")) { unlocked in
            guard unlocked else { return cancelled() }
            rules.markFolderUnlocked(id)
            open()
        }
    }

    public static func setChatLocked(_ locked: Bool, _ peerId: EnginePeer.Id, in context: any AccountContextProtocol, rules: AlkuGramChatRules = .shared) {
        if locked {
            if !refusesToLock(context) { rules.set(.locked, true, peerId: peerId.toInt64()) }
        } else {
            authenticate(context, reason: alkuL("Подтвердите, что это вы, чтобы снять защиту с чата.", "Confirm that it’s you to remove the chat’s lock.")) {
                if $0 { rules.set(.locked, false, peerId: peerId.toInt64()) }
            }
        }
    }

    public static func setFolderLocked(_ locked: Bool, _ id: Int32, in context: any AccountContextProtocol, rules: AlkuGramChatRules = .shared) {
        if locked {
            if !refusesToLock(context) { rules.setFolderLocked(id, true) }
        } else {
            authenticate(context, reason: alkuL("Подтвердите, что это вы, чтобы снять замок с папки.", "Confirm that it’s you to unlock the folder.")) {
                if $0 { rules.setFolderLocked(id, false) }
            }
        }
    }
}
