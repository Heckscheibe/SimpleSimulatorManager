//
//  SimulatorMCPServer.swift
//  SimulatorMCPServer
//

import Foundation
import MCP
import SimulatorCore

/// Builds the MCP server agents talk to. Transport-agnostic: the executable runs it on
/// `StdioTransport`, tests on `InMemoryTransport`.
public enum SimulatorMCPServer {
    public static let name = "simple-simulator-manager"
    public static let executableName = MCPServerLaunch.executableName
    /// The app's `MARKETING_VERSION`. fastlane's `release` lane rewrites this line when it bumps the
    /// version; `LaunchCommandTests` fails if the two ever drift.
    public static let version = "1.6.0"

    static let instructions = """
    Answers questions about the apps installed in local Apple simulators: where their data, \
    bundle and app-group containers are, what they wrote to UserDefaults, which apps were \
    installed recently and which simulators can be cleaned up. Tools take simulator UDIDs, \
    bundle identifiers, app group identifiers and cleanup candidate ids — call list_devices or \
    find_app first to look them up.
    
    With --allow-snapshots it is also a database migration test harness. Testing how a new build \
    migrates (Core Data, SwiftData, GRDB, SQLite or Realm) the data an older build left behind is \
    what the snapshot tools are for: capture_snapshot the old build's data with contents \
    "databases", install and launch the new build, diff_snapshot against_live to see what the \
    migration changed, and restore_snapshot (accept_warnings: true) to run it again from exactly \
    the same old data. The same works for downgrades (an old build launched on migrated data) and \
    for relaunching the new build on data it already migrated. Building, installing and launching \
    builds is not part of this server: use xcodebuild and simctl.
    """

    /// The instructions for this run. A gated tool is not listed, so without naming it here an agent
    /// could not tell the user that it exists or how to enable it.
    static func instructions(for options: ServerOptions) -> String {
        let disabled = SimulatorTool.allCases.filter { !$0.gate.isOpen(for: options) }

        guard !disabled.isEmpty else {
            return instructions
        }

        let flags = [ServerOptions.allowUserDefaultsFlag, ServerOptions.allowSnapshotsFlag, ServerOptions.allowDestructiveFlag]
        let notes = flags.compactMap { flag -> String? in
            let names = disabled.filter { $0.gate.flag == flag }.map(\.rawValue)
            return names.isEmpty ? nil : "\(names.joined(separator: ", ")) (\(flag))"
        }

        return instructions + "\n\nSwitched off in this run, with the launch argument that enables each: "
            + notes.joined(separator: "; ") + ". The user can add it to this server's entry in the MCP client's "
            + "configuration; Simple Simulator Manager's settings show that configuration."
    }

    /// A server with the tool handlers registered, ready for `start(transport:)`.
    public static func makeServer(registry: ToolRegistry) async -> Server {
        let server = Server(
            info: Implementation(name: name, version: version, title: "Simple Simulator Manager"),
            instructions: instructions(for: registry.options),
            capabilities: .init(tools: .init(listChanged: false))
        )

        await server.setHandler(for: ListTools.self) { _, _ in
            ListTools.Result(tools: registry.tools)
        }

        await server.setHandler(for: CallTool.self) { parameters, _ in
            await registry.call(parameters.name, arguments: parameters.arguments)
        }

        return server
    }

    public static func makeServer(options: ServerOptions) async -> Server {
        await makeServer(registry: ToolRegistry(options: options))
    }
}
