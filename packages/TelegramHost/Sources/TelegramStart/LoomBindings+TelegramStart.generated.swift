import LoomCore
import LoomTelegram

extension LoomBind {
    var alkugram: AlkugramLibrary { AlkugramLibrary(libraries: libraries) }

    struct AlkugramLibrary {
        let libraries: LoomLibraries

        func plugins(_ body: @escaping (_ emit: LoomEmit) -> () -> Void) { libraries.bindSource("alkugram.plugins", body) }
        func setPlugin(_ body: @escaping (_ id: String, _ on: Bool, _ call: LoomCall) -> Void) { libraries.bindAction("alkugram.setPlugin", body) }
        func choosePlugin(_ body: @escaping (_ call: LoomCall) -> Void) { libraries.bindAction("alkugram.choosePlugin", body) }
        func examplePlugin(_ body: @escaping (_ index: Int, _ call: LoomCall) -> Void) { libraries.bindAction("alkugram.examplePlugin", body) }
        func removePlugin(_ body: @escaping (_ id: String, _ call: LoomCall) -> Void) { libraries.bindAction("alkugram.removePlugin", body) }
        func pluginRows(_ body: @escaping (_ id: String, _ emit: LoomEmit) -> () -> Void) { libraries.bindSource("alkugram.pluginRows", body) }
        func tapPlugin(_ body: @escaping (_ id: String, _ index: Int, _ value: Value, _ call: LoomCall) -> Void) { libraries.bindAction("alkugram.tapPlugin", body) }
        func mcp(_ body: @escaping (_ emit: LoomEmit) -> () -> Void) { libraries.bindSource("alkugram.mcp", body) }
        func forgetMcpClients(_ body: @escaping (_ call: LoomCall) -> Void) { libraries.bindAction("alkugram.forgetMcpClients", body) }
    }
}
