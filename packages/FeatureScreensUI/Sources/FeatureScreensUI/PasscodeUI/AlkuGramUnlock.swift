import AppRecovery
import Foundation
import InputDataUI
import LoomCore
import LoomTelegramAPI
import LoomUI
import PlatformServices
import TelegramContext
import TelegramCore

/// The host of `passcode.unlock`: a locked chat or folder opens by the fingerprint reader or by the app's passcode.
final class AlkuGramUnlockHost: LoomBoundLibrary, LoomAppDataHost {
    private let rootPath: String, reason: String
    private let verification = PasscodeVerification()
    private var reader: PlatformObservation?

    init?(_ arguments: LoomScreenArguments) {
        guard let context = arguments.account as? any AccountContextProtocol else { return nil }
        rootPath = (context.sharedContext.accountManager.basePath as NSString).deletingLastPathComponent
        guard case let .record(texts)? = arguments.state["texts"] else { return nil }
        reason = texts["title"]?.asString ?? ""
    }

    func attach(_ screen: LoomScreenController) {
        guard Platform.current.userVerification.isAvailable else { return }
        reader = Platform.current.userVerification.verify(.biometrics, reason: reason) { [weak self, weak screen] result in
            DispatchQueue.main.async {
                guard let self, let screen, self.reader != nil else { return }
                switch result {
                case .success: _ = screen.handle("unlocked")
                case .failure(.failed): self.attach(screen)
                case .failure: break
                }
            }
        }
    }

    func close() {
        reader = nil
        verification.cancel()
    }

    func perform(_ request: LoomActionRequest, call: LoomCall) {
        guard case let .verifyCurrentPasscode(event) = request.fields else { return }
        let code = (call.origin as? LoomView)?.secretField("passcode.current").text ?? "", rootPath = rootPath
        if !verification.run({ PasscodeFormHost.opens(code, rootPath: rootPath) }, completion: { call.send(event, [.bool($0)]) }) { call.send(event, [.bool(false)]) }
    }
}
