import Foundation
import MCP
import SimulatorCore
import SimulatorCoreTestSupport
@testable import SimulatorMCPServer
import Testing

@Suite("Results stay small enough for an agent")
struct ResultSizeTests {
    private static let bundleId = "com.example.hoarder"
    private static let namedSuite = "com.example.hoarder.widgets"

    private let simulators: SampleSimulators

    /// An app whose tests left a defaults suite behind on every run, next to its own domain and one
    /// named suite.
    init() throws {
        simulators = try SampleSimulators()

        var domains: [String: [String: Any]] = [
            Self.bundleId: ["launchCount": 1],
            Self.namedSuite: ["enabled": true]
        ]
        for index in 0 ..< 40 {
            domains["Tests.\(UUID().uuidString)"] = ["payload": String(repeating: "x", count: 3000), "index": index]
        }

        try simulators.fixture.writeApp(bundleIdentifier: Self.bundleId,
                                        name: "Hoarder",
                                        onDeviceWithUdid: Sample.iPhoneUdid,
                                        userDefaults: domains,
                                        modifiedAt: Sample.newerChange)
    }

    @Test("An app lists ten domains, its own and the named ones first, and counts all of them")
    func domainsAreCapped() async throws {
        defer { simulators.remove() }

        let app = try await hoarder([:])
        let domains = try #require(app["userDefaultsDomains"] as? [String])

        #expect(domains.count == DomainSelection.defaultLimit)
        #expect(Array(domains.prefix(2)) == [Self.bundleId, Self.namedSuite])
        #expect(app["userDefaultsDomainCount"] as? Int == 42)
    }

    @Test("max_domains and domain_filter choose what is listed")
    func domainsCanBeSelected() async throws {
        defer { simulators.remove() }

        let filtered = try await hoarder(["domain_filter": "WIDGETS"])
        #expect(filtered["userDefaultsDomains"] as? [String] == [Self.namedSuite])
        #expect(filtered["userDefaultsDomainCount"] as? Int == 42)

        let all = try await hoarder(["max_domains": 100])
        #expect((all["userDefaultsDomains"] as? [String])?.count == 42)

        let none = try await hoarder(["max_domains": 0])
        #expect((none["userDefaultsDomains"] as? [String])?.isEmpty == true)
    }

    @Test("A negative max_domains is an error, zero is not", arguments: ["list_apps", "list_app_groups"])
    func negativeMaxDomainsIsRefused(tool: String) async {
        defer { simulators.remove() }

        let registry = simulators.registry(.allFlags)
        var arguments: [String: Value] = ["udid": .string(Sample.iPhoneUdid), "max_domains": -1]

        let negative = await registry.call(tool, arguments: arguments)
        #expect(negative.failed)
        #expect(negative.text.contains("max_domains"))

        arguments["max_domains"] = 0
        let zero = await registry.call(tool, arguments: arguments)
        #expect(!zero.failed)
    }

    @Test("Every domain together is refused when too large, one domain is not")
    func largeExportIsRefused() async {
        defer { simulators.remove() }

        let registry = simulators.registry(.allFlags)
        var arguments: [String: Value] = ["udid": .string(Sample.iPhoneUdid), "bundle_id": .string(Self.bundleId)]

        let everything = await registry.call("read_user_defaults", arguments: arguments)
        #expect(everything.failed)
        #expect(everything.text.contains("across 42 domains"))
        #expect(everything.text.contains(Self.bundleId))
        #expect(everything.text.count < 1000)

        arguments["domain"] = .string(Self.namedSuite)
        let single = await registry.call("read_user_defaults", arguments: arguments)
        #expect(!single.failed)
    }

    @Test("An unknown domain names a few of the domains, not all")
    func unknownDomainErrorIsShort() async {
        defer { simulators.remove() }

        let result = await simulators.registry(.allFlags).call("read_user_defaults", arguments: [
            "udid": .string(Sample.iPhoneUdid),
            "bundle_id": .string(Self.bundleId),
            "domain": "nope"
        ])

        #expect(result.failed)
        #expect(result.text.contains("and 32 more"))
    }

    @Test("Results are not pretty-printed")
    func resultsAreCompact() async {
        defer { simulators.remove() }

        let result = await simulators.registry().call("list_devices", arguments: nil)

        #expect(!result.text.contains("\n"))
    }

    @Test("list_devices filters by part of the name, ignoring case")
    func devicesFilterByName() async throws {
        defer { simulators.remove() }

        let json = try await simulators.registry().call("list_devices", arguments: ["name": "ipad"]).json()
        let devices = try #require(json["devices"] as? [[String: Any]])

        #expect(devices.compactMap { $0["udid"] as? String } == [Sample.iPadUdid])
    }

    @Test("The instructions name the switched-off tools and their flags, and only those")
    func instructionsNameDisabledTools() {
        defer { simulators.remove() }

        let none = SimulatorMCPServer.instructions(for: ServerOptions())
        #expect(none.contains("read_user_defaults (--allow-user-defaults)"))
        #expect(none.contains("(--allow-snapshots)"))
        #expect(none.contains("(--allow-destructive)"))

        let snapshotsOnly = SimulatorMCPServer.instructions(for: ServerOptions(allowSnapshots: true))
        #expect(!snapshotsOnly.contains("capture_snapshot, diff_snapshot, restore_snapshot, delete_snapshot (--allow-snapshots)"))
        #expect(snapshotsOnly.contains("(--allow-destructive)"))

        #expect(SimulatorMCPServer.instructions(for: .allFlags) == SimulatorMCPServer.instructions)
    }

    private func hoarder(_ extra: [String: Value]) async throws -> [String: Any] {
        let arguments = extra.merging(["udid": .string(Sample.iPhoneUdid)]) { first, _ in first }
        let json = try await simulators.registry().call("list_apps", arguments: arguments).json()
        let apps = try #require(json["apps"] as? [[String: Any]])

        return try #require(apps.first { $0["bundleIdentifier"] as? String == Self.bundleId })
    }
}
