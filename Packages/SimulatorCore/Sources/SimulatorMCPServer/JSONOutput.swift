//
//  JSONOutput.swift
//  SimulatorMCPServer
//

import Foundation
import MCP

/// Encodes tool results the same way everywhere: ISO 8601 dates, stable key order, unescaped paths,
/// and no pretty printing, which would only add to what an agent has to read.
enum JSONOutput {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func data(_ value: some Encodable) throws -> Data {
        try encoder().encode(value)
    }

    static func string(_ value: some Encodable) throws -> String {
        try String(decoding: data(value), as: UTF8.self)
    }

    /// A successful tool result carrying `value` both as JSON text, for clients that only read
    /// `content`, and as `structuredContent`. `value` must encode to a JSON object, as the MCP
    /// spec requires of structured content.
    static func result(_ value: some Encodable) throws -> CallTool.Result {
        try result(json: data(value))
    }

    /// A successful tool result whose text content is `json` verbatim and whose structured content
    /// holds the same document.
    static func result(json: Data) throws -> CallTool.Result {
        // Typed as optional so the non-generic initializer is chosen over the `Codable` one.
        let structuredContent: Value? = try JSONDecoder().decode(Value.self, from: json)

        return CallTool.Result(
            content: [.text(String(decoding: json, as: UTF8.self))],
            structuredContent: structuredContent,
            isError: false
        )
    }

    static func error(_ message: String) -> CallTool.Result {
        CallTool.Result(content: [.text(message)], isError: true)
    }
}
