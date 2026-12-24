import AlkuPluginKit
import CAlkuPlugins
import Foundation

/// JavaScriptCore with the API's prelude (Prelude.swift). Each entry has PluginLimits.javaScript milliseconds, promises' own
/// callbacks included: they run before the call returns.
final class JavaScriptEngine: Engine {
    func prepare() -> String? {
        if let problem = alkujs_load() { return String(cString: problem) }
        // What JavaScriptCore and ICU read from files (time zones, languages) is read here, by a script of ours.
        let error = alkujs_start(preludeSource, "") { text in if let text { javaScriptPosted(String(cString: text)) } }
            ?? alkujs_eval("""
                (function () { var d = new Date(1e12); return [d.toString(), d.toLocaleString(), d.toLocaleDateString("ru"), d.toLocaleString("en"), (1234.5).toLocaleString(),
                "é".normalize("NFD").localeCompare("e"), "I".toLocaleLowerCase("tr"), /\\p{L}+/u.test("я"), typeof Intl !== "undefined" && new Intl.DateTimeFormat().format(d)]; })()
                """, "warm-up")
        return take(error)
    }

    private func take(_ error: UnsafeMutablePointer<CChar>?) -> String? {
        guard let error else { return nil }
        defer { alkujs_free(error) }
        return String(cString: error)
    }

    private func call(_ message: [String: Any]) {
        alkubox_begin(Int32(PluginLimits.javaScript))
        defer { alkubox_end() }
        if let error = take(alkujs_call(PluginPipe.json(message))) { send(["ev": "error", "text": error]) }
    }

    func load(source: String, id: String, storage: [String: Any], russian: Bool) -> String? {
        call(["op": "storage", "values": storage])
        alkubox_begin(Int32(PluginLimits.javaScript))
        let error = take(alkujs_eval(source, id + ".js"))
        alkubox_end()
        if error == nil { call(["op": "loaded"]) }
        return error
    }

    func handle(_ message: [String: Any]) { call(message) }
    func timer(_ id: Int) { call(["op": "timer", "id": id]) }
}

/// Timers are this process's own; everything else goes to the client.
private func javaScriptPosted(_ text: String) {
    if text.hasPrefix("{\"ev\":\"timer\""), let message = PluginPipe.object(text), let id = message["id"] as? Int {
        if !timers.add(id, after: (message["ms"] as? NSNumber)?.doubleValue ?? 0) { send(["ev": "error", "text": "Too many timers"]) }
    } else if text.hasPrefix("{\"ev\":\"untimer\""), let id = PluginPipe.object(text)?["id"] as? Int {
        timers.remove(id)
    } else {
        send(line: Data(text.utf8) + [10])
    }
}
