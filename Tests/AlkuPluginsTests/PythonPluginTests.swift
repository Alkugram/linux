import AlkuCore
@testable import AlkuPluginKit
@testable import AlkuPlugins
import Foundation
import TDClient
import XCTest

/// exteraGram-style plugins over pocketpy, good ones and hostile ones.
final class PythonPluginTests: PluginCase {
    static func header(_ id: String = "t") -> String { "__id__ = \"\(id)\"\n__name__ = \"\(id)\"\n__version__ = \"2.0\"\n__author__ = \"me\"\n" }

    @discardableResult
    func python(_ body: String, id: String = "t", runs: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws -> PluginManager.Offer {
        try install(body, header: Self.header(id), runs: runs, file: file, line: line)
    }

    func testTheSendHookSettingsAndMenu() throws {
        let offer = try python("""
            from base_plugin import BasePlugin, HookResult, HookStrategy, MenuItemData, MenuItemType
            from client_utils import send_text
            from ui.settings import Header, Switch, Input
            from ui.bulletin import BulletinHelper
            import re, json, hashlib

            class P(BasePlugin):
                def on_plugin_load(self):
                    self.add_on_send_message_hook()
                    self.add_menu_item(MenuItemData(menu_type=MenuItemType.MESSAGE_CONTEXT_MENU, text="Hash it", on_click=self.click))
                def click(self, context):
                    BulletinHelper.show_info(hashlib.sha256("abc".encode()).hexdigest()[:8])
                    send_text(5, "from python")
                def create_settings(self):
                    return [Header(text="Main"), Switch(key="loud", text="Loud", default=False)]
                def on_send_message_hook(self, account, params):
                    if params.message == "stop":
                        return HookResult(strategy=HookStrategy.CANCEL)
                    if params.message == "boom":
                        raise ValueError("boom")
                    params.message = re.sub("[0-9]+", "#", params.message) + ("!" if self.get_setting("loud", False) else "")
                    return HookResult(strategy=HookStrategy.MODIFY, params=params)
            """)
        XCTAssertEqual(offer.permissions, [.outgoing, .menu, .send])
        XCTAssertEqual(outgoing("a 12 b"), .send("a # b"))
        XCTAssertEqual(outgoing("stop"), .cancelled)
        XCTAssertEqual(outgoing("boom"), .send("boom"))
        XCTAssertTrue(error("py-t").contains("boom"), error("py-t"))
        var rows: [[String: Any]]?
        plugins.settings("py-t") { rows = $0 }
        wait("rows") { rows != nil }
        XCTAssertEqual(rows?.compactMap { $0["text"] as? String }, ["Main", "Loud"])
        plugins.setSetting("py-t", key: "loud", value: true)
        XCTAssertEqual(outgoing("a"), .send("a!"))
        let message = HistoryMessage(TDObject("message", ["id": Int64(7) << 20, "chat_id": 5, "date": 1, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "hey"]]]))
        XCTAssertEqual(plugins.actions(for: message).map(\.title), ["Hash it"])
        plugins.actions(for: message).first?.run(message)
        wait("both") { !toasts.isEmpty && server.requests("sendMessage").count == 1 }
        XCTAssertEqual(toasts, ["t: ba7816bf"])
        plugins.stopAll()
        make()
        XCTAssertEqual(outgoing("a"), .send("a!"), "the setting is kept")
    }

    func testRequests() throws {
        plugins.allowsLocalRequests = true
        let web = try LocalServer { _ in LocalServer.ok("{\"a\": 5}") }
        try python("""
            from base_plugin import BasePlugin
            from client_utils import run_on_queue
            from ui.bulletin import BulletinHelper
            import requests
            class P(BasePlugin):
                def on_plugin_load(self):
                    run_on_queue(self.work)
                def work(self):
                    r = requests.get("http://127.0.0.1:\(web.port)/x", params={"q": "1"})
                    BulletinHelper.show_info(str(r.status_code) + " " + str(r.json()["a"]))
            """)
        wait("an answer") { !toasts.isEmpty }
        XCTAssertEqual(toasts, ["t: 200 5"])
        XCTAssertTrue(web.seen.first?.hasPrefix("GET /x?q=1 ") == true, web.seen.first ?? "")
    }

    func testHangsAndMemory() throws {
        try python("""
            from base_plugin import BasePlugin
            class P(BasePlugin):
                def on_plugin_load(self):
                    self.add_on_send_message_hook()
                def on_send_message_hook(self, account, params):
                    while True:
                        pass
            """)
        let start = Date()
        XCTAssertNotNil(outgoing("x"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
        XCTAssertFalse(error("py-t").isEmpty, "the user is told")
        try python("""
            from base_plugin import BasePlugin
            class P(BasePlugin):
                def on_plugin_load(self):
                    a = []
                    while True:
                        a.append("x" * 10000000 + str(len(a)))
            """, id: "m", runs: false)
        wait("it does not run", 45) { !error("py-m").isEmpty }
        XCTAssertEqual(item("py-m")?.isRunning, false)
    }

    func testNoFilesNoProgramsNoOtherPluginsData() throws {
        try python("""
            from base_plugin import BasePlugin
            from ui.bulletin import BulletinHelper
            class P(BasePlugin):
                def on_plugin_load(self):
                    out = []
                    def attempt(name, f):
                        try:
                            f()
                            out.append(name)
                        except Exception as e:
                            pass
                    def a():
                        open("/etc/passwd").read()
                    def b():
                        import os
                        os.system("true")
                    def c():
                        import subprocess
                    def d():
                        import socket
                    def e():
                        import _alku
                        data = _alku.call("settings_load", '{"id": "py-other"}')
                        assert "secret" in data
                    attempt("open", a); attempt("os", b); attempt("subprocess", c); attempt("socket", d); attempt("other", e)
                    BulletinHelper.show_info("through: " + ",".join(out))
            """)
        wait("done") { !toasts.isEmpty }
        XCTAssertEqual(toasts, ["t: through: "])
    }

    func testAndroidPluginsSayWhy() throws {
        try python("from base_plugin import BasePlugin\nfrom hook_utils import find_class\nclass P(BasePlugin):\n    pass\n", runs: false)
        wait("told") { error("py-t").contains("Android") }
    }
}
