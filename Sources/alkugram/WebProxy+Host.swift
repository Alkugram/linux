import AlkuCore
import CAlkuWeb
import Foundation

/// The relay pages of web proxies (WebProxyCarriers) in WebKitGTK, one page each, out of sight.
private final class WebKitCarrier: WebProxyPage {
    private var carrier: OpaquePointer?
    private let message: (String, Bool) -> Void
    private let failed: (WebProxyCarriers.Failure) -> Void

    init?(_ request: WebProxyCarriers.Request, _ message: @escaping (String, Bool) -> Void, _ failed: @escaping (WebProxyCarriers.Failure) -> Void) {
        self.message = message
        self.failed = failed
        var callbacks = alkucarrier_callbacks()
        callbacks.context = Unmanaged.passUnretained(self).toOpaque() // `close` ends the calls
        callbacks.message = { context, binary, data in
            guard let context, let data else { return }
            Unmanaged<WebKitCarrier>.fromOpaque(context).takeUnretainedValue().message(String(cString: data), binary != 0)
        }
        callbacks.failed = { context, reason, code in
            guard let context, let reason else { return }
            Unmanaged<WebKitCarrier>.fromOpaque(context).takeUnretainedValue().failed(String(cString: reason) == "load" ? .load(Int(code)) : .terminated)
        }
        let rules = NSTemporaryDirectory() + "alkugram-carrier-\(ProcessInfo.processInfo.processIdentifier)"
        carrier = alkucarrier_new(request.url, request.origin, request.pathPrefix, request.object, rules, callbacks)
        if carrier == nil { return nil }
    }

    deinit { close() }
    func send(_ data: String, binary: Bool) { if let carrier { alkucarrier_send(carrier, binary ? 1 : 0, data) } }
    func close() {
        if let carrier { alkucarrier_free(carrier) }
        carrier = nil
    }
}

/// Lets an account use web proxies.
func followWebProxies(_ account: Account, onUnsupported: (() -> Void)? = nil) {
    let carriers = WebProxyCarriers(client: account.client) { WebKitCarrier($0, $1, $2) }
    carriers.onUnsupported = onUnsupported
    let raw = account.onRawUpdate
    account.onRawUpdate = { update in raw?(update); carriers.apply(update) }
}

private var carrier: WebKitCarrier? // the check's

/// `--demo --web-carrier-check`: a relay page from memory in the real engine answers what it can reach, and sends back what it gets.
func checkWebCarrier() {
    let page = """
    <!DOCTYPE html><script>
    const bridge = window.TelegramWebProxy, lines = [];
    try { window.TelegramWebProxy = 1 } catch (e) {}
    lines.push('fixed ' + (window.TelegramWebProxy === bridge && Object.isFrozen(bridge)));
    try { bridge.postMessage(5); lines.push('number passed') } catch (e) { lines.push('number refused') }
    bridge.onmessage = e => { bridge.postMessage(e.data); if (typeof e.data === 'string') location.href = 'https://elsewhere.example.org/' };
    const reach = (name, address) => fetch(address).then(() => lines.push(name + ' reached'), e => lines.push(name + ' ' + e.message));
    const seen = performance.now();
    Promise.all([reach('other folder', 'https://localhost/other/'), reach('other site', 'https://example.org/'), reach('own folder', 'https://localhost/r/x')])
      .then(() => new Promise(done => setTimeout(done, 100))).then(() => {
        lines.push('timer ' + (performance.now() - seen < 5000));
        bridge.postMessage(lines.join('; ')); bridge.postMessage(new Uint8Array([9, 1, 2, 255]).subarray(1));
      });
    </script>
    """
    alkucarrier_test_page = UnsafePointer(strdup(page))
    let request = WebProxyCarriers.Request(url: "https://localhost/r/?bridge=test#x", origin: "https://localhost", pathPrefix: "/r/", object: "TelegramWebProxy")
    carrier = WebKitCarrier(request, { data, binary in
        print("alkugram: carrier: \(binary ? "bytes" : "text") \(data)")
        if data == "AQL/" { carrier?.send("AAECAwQ=", binary: true) }
        if data == "AAECAwQ=" { carrier?.send(#"{"t":"close"}"#, binary: false) }
    }, { print("alkugram: carrier failed: \($0)") })
    // Then a real address: with nobody there it fails with the system's own error, not with the rules'.
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
        alkucarrier_test_page = nil
        carrier = WebKitCarrier(request, { _, _ in }, { print("alkugram: carrier at a real address: \($0)") })
    }
    print("alkugram: carrier \(carrier == nil ? "cannot open" : "opened")")
}
