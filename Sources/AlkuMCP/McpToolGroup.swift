import Foundation

/// Tools that live in files of their own: `Read/McpReadTools.swift` has the reading ones, `Write/McpWriteTools.swift` the changing ones.
/// `McpService` has made every check before `run` (the server and its switches, the lock, the program, the arguments). What is
/// left to a tool: chats through `McpReader.chat`, messages through `McpReader.json`, and `service.confirm` before a change.
struct McpToolGroup {
    typealias Run = @MainActor (McpCallContext, McpArguments) async throws -> Any

    let tools: [McpTool]
    let run: Run

    static let all: [McpToolGroup] = McpReadTools.groups + McpWriteTools.groups
    private static let byName = Dictionary(all.flatMap { group in group.tools.map { ($0.name, group) } }, uniquingKeysWith: { first, _ in first })

    static func of(_ name: String) -> McpToolGroup? { byName[name] }
}

/// Who calls which tool.
@MainActor
struct McpCallContext {
    let service: McpService, tool: McpTool, client: String
    var reader: McpReader { McpReader(service) }
}
