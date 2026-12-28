// WorklogMCP — a local Model Context Protocol server (stdio) for Worklog.
//
// An MCP client (Claude Code, Claude Desktop, …) starts this binary and talks to it over
// stdin/stdout. It makes no network connections. All behaviour lives in WorklogCore.AgentAPI;
// this file only translates between the MCP SDK's types and the core's.
import Foundation
import MCP
import WorklogCore

func convert<A: Encodable, B: Decodable>(_ value: A, to type: B.Type) -> B? {
    guard let data = try? JSONEncoder().encode(value) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
}

if CommandLine.arguments.contains("--version") {
    print("WorklogMCP \(WorklogInfo.version) (data folder: \(Paths.root.path))")
    exit(0)
}

let server = Server(
    name: "worklog",
    version: WorklogInfo.version,
    instructions: """
        Worklog is a local time tracker. Timesheet entries (one per project per day) carry a customer note \
        that is shown to the client: plain English, past tense, one or two sentences about the work done, \
        never naming apps or tools. Every write tool accepts dry_run to preview the change, returns a \
        change_id, and can be reverted with undo. Entries marked invoiced need override_invoiced. Days are \
        this Mac's local days; the reading tools and the two note tools take time_zone (an IANA name such as \
        America/New_York) to group days in another zone, and it must then be passed on every call. \
        list_changes and get_entry show whether a note was last written by hand (source app) or by an agent. \
        With two or more projects, time recorded before the user said which project it is for is held as \
        "no project yet": it is in no entry or total (see list_unassigned), and only the user gives it a project. \
        set_invoiced, record_payment, update_settings and the project tools do what the Reports and Settings \
        screens do; preview with dry_run and confirm with the user before changing many entries, rates or \
        settings. An agent cannot widen its own access or what Worklog records: those switches stay with the user.
        """,
    capabilities: .init(tools: .init(listChanged: false))
)

await server.withMethodHandler(ListTools.self) { _ in
    ListTools.Result(tools: AgentAPI.tools.map { tool in
        // Hints for the client (MCP tool annotations). destructiveHint is true for a write that can
        // change or hide what is there: every such change can still be reverted with undo.
        Tool(name: tool.name, title: tool.title, description: tool.description,
             inputSchema: convert(tool.schema, to: Value.self) ?? .object([:]),
             annotations: .init(title: tool.title, readOnlyHint: !tool.write,
                                destructiveHint: tool.write ? !tool.additive : nil,
                                idempotentHint: tool.write ? tool.idempotent : nil, openWorldHint: false))
    })
}

await server.withMethodHandler(CallTool.self) { params in
    let args = convert(params.arguments ?? [:], to: JSONValue.self) ?? .object([:])
    let reply = AgentAPI.call(params.name, args)
    var content: [Tool.Content] = [.text(reply.text)]
    if let image = reply.image, let type = reply.imageType {
        content.append(.image(data: image.base64EncodedString(), mimeType: type))
    }
    return CallTool.Result(content: content, isError: reply.isError)
}

try await server.start(transport: StdioTransport())
await server.waitUntilCompleted()
