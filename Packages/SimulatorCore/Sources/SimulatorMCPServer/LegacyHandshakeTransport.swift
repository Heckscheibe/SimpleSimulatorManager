import Foundation
import Logging
import MCP

/// Bridges the pinned SDK's string-only experimental client capabilities. The server
/// does not use experimental client capabilities, so it can ignore values the SDK
/// cannot decode. Remove this adapter once the SDK supports arbitrary JSON values.
actor LegacyHandshakeTransport: Transport {
    let logger: Logger
    private let transport: any Transport

    init(_ transport: any Transport) async {
        self.transport = transport
        logger = await transport.logger
    }

    func connect() async throws {
        try await transport.connect()
    }

    func disconnect() async {
        await transport.disconnect()
    }

    func send(_ data: Data) async throws {
        try await transport.send(data)
    }

    func receive() -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let forward = Task {
                do {
                    for try await data in await transport.receive() {
                        continuation.yield(Self.normalize(data))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in forward.cancel() }
        }
    }

    private static func normalize(_ data: Data) -> Data {
        guard let message = try? JSONSerialization.jsonObject(with: data) else { return data }

        if let batch = message as? [Any] {
            var changed = false
            let normalized = batch.map { entry in
                guard let request = normalizedInitialize(entry) else { return entry }
                changed = true
                return request
            }
            guard changed else { return data }
            return (try? JSONSerialization.data(withJSONObject: normalized)) ?? data
        }

        guard let request = normalizedInitialize(message) else { return data }
        return (try? JSONSerialization.data(withJSONObject: request)) ?? data
    }

    private static func normalizedInitialize(_ message: Any) -> [String: Any]? {
        guard var request = message as? [String: Any],
              request["method"] as? String == "initialize",
              var params = request["params"] as? [String: Any],
              var capabilities = params["capabilities"] as? [String: Any],
              let experimental = capabilities["experimental"] as? [String: Any]
        else { return nil }

        let supported = experimental.filter { $0.value is String }
        guard supported.count != experimental.count else { return nil }

        capabilities["experimental"] = supported
        params["capabilities"] = capabilities
        request["params"] = params
        return request
    }
}
