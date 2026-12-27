//
//  DomainSelection.swift
//  SimulatorMCPServer
//

import Foundation

/// Which of a container's defaults domains a result lists. An app whose tests create a suite per
/// run collects thousands of them, far more than an MCP client accepts in one result.
public struct DomainSelection: Sendable, Equatable {
    public static let defaultLimit = 10

    /// The most domains listed per app or app group.
    public let limit: Int
    /// Only domains containing this, ignoring case.
    public let filter: String?

    public init(limit: Int = DomainSelection.defaultLimit, filter: String? = nil) {
        self.limit = max(limit, 0)
        self.filter = filter
    }

    /// The container's own domain first, then the names someone chose, then the ones carrying a
    /// UUID, so that a short list still says something.
    func domains(from all: [String], ownDomain: String) -> [String] {
        let matching = filter.map { filter in all.filter { $0.localizedCaseInsensitiveContains(filter) } } ?? all
        let own = matching.filter { $0 == ownDomain }
        let others = matching.filter { $0 != ownDomain }
        let generated = others.filter(Self.containsUUID)
        let named = others.filter { !Self.containsUUID($0) }

        return Array((own + named + generated).prefix(limit))
    }

    private static func containsUUID(_ domain: String) -> Bool {
        domain.range(of: "[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", options: .regularExpression) != nil
    }
}
