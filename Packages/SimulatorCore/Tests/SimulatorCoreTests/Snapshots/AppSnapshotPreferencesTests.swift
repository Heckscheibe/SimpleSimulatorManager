import Foundation
@testable import SimulatorCore
import Testing

/// A running simulator keeps UserDefaults in memory: the file is behind what the app set, and
/// replacing it changes nothing until that memory is dropped.
@Suite("App snapshot preferences")
struct AppSnapshotPreferencesTests {
    private static let domain = SnapshotTestEnvironment.bundleIdentifier

    @Test("A restore flushes the old preferences before it takes the safety snapshot and replaces the file")
    func restoreFlushesFirst() async throws {
        let environment = try SnapshotTestEnvironment()
        defer { environment.remove() }

        let container = environment.container
        let snapshot = try await environment.service.captureSnapshot(of: environment.target, label: "Old", includeCaches: false)

        // What the simulator does when it is told to flush: the value the app set last reaches the
        // disk. Flushed any later, it would land on top of the restored file.
        environment.appActions.onFlushPreferences {
            try container.writeDefaults(["theme": "latest"], domain: Self.domain)
        }
        let plan = try await environment.service.prepareRestore(of: snapshot, to: environment.target)
        let restore = try await environment.service.restore(plan, progress: nil)

        #expect(environment.appActions.terminateCallCount == 1)
        #expect(environment.appActions.flushedDeviceUdids == ["UDID-1"])
        #expect(restore.preferencesFailure == nil)
        #expect(container.defaults(domain: Self.domain)?["theme"] as? String == "dark")
        #expect(try Self.theme(in: restore.safetySnapshot) == "latest")
    }

    @Test("A capture that stops the app includes the value the app set last")
    func captureIncludesUnsavedValues() async throws {
        let environment = try SnapshotTestEnvironment()
        defer { environment.remove() }

        let container = environment.container
        environment.appActions.onFlushPreferences {
            try container.writeDefaults(["theme": "latest"], domain: Self.domain)
        }

        let capture = try await Self.capture(environment, contents: .everything)

        #expect(try Self.theme(in: capture.snapshot) == "latest")
    }

    @Test("A snapshot without UserDefaults leaves the preferences service alone")
    func databasesOnlyDoesNotFlush() async throws {
        let environment = try SnapshotTestEnvironment()
        defer { environment.remove() }

        try environment.container.writeSQLiteDatabase(at: "Documents/app.sqlite")

        let capture = try await Self.capture(environment, contents: .databases)
        let plan = try await environment.service.prepareRestore(of: capture.snapshot, to: environment.target)
        _ = try await environment.service.restore(plan, progress: nil)

        #expect(environment.appActions.terminateCallCount == 2)
        #expect(environment.appActions.flushedDeviceUdids.isEmpty)
    }

    @Test("A flush that fails is reported and does not stop the restore")
    func survivesFlushFailure() async throws {
        let environment = try SnapshotTestEnvironment()
        defer { environment.remove() }

        environment.appActions.setFlushError(NSError(domain: "ShellCommand", code: 1, userInfo: [NSLocalizedDescriptionKey: "boom"]))

        let capture = try await Self.capture(environment, contents: .userDefaults)
        try environment.container.writeDefaults(["theme": "light"], domain: Self.domain)
        let plan = try await environment.service.prepareRestore(of: capture.snapshot, to: environment.target)
        let restore = try await environment.service.restore(plan, progress: nil)

        #expect(capture.preferencesFailure == "boom")
        #expect(restore.preferencesFailure == "boom")
        #expect(environment.container.defaults(domain: Self.domain)?["theme"] as? String == "dark")
    }

    @Test("On a simulator that is off nothing was running, whatever simctl fails with")
    func shutDownSimulator() async throws {
        let environment = try SnapshotTestEnvironment()
        defer { environment.remove() }

        // What Xcode 27.3 says when asked to terminate an app on a simulator that is not booted.
        environment.appActions.setError(NSError(domain: "ShellCommand", code: 53, userInfo: [
            NSLocalizedDescriptionKey: "Error returned in reply from CoreSimulatorService: Connection interrupted"
        ]))
        let target = environment.target(isDeviceShutDown: true)
        let snapshot = try await environment.service.captureSnapshot(of: target, label: "Old", includeCaches: false)
        let restore = try await environment.service.restore(await environment.service.prepareRestore(of: snapshot, to: target),
                                                            progress: nil)

        #expect(restore.termination == .notRunning)
        #expect(restore.preferencesFailure == nil)
        #expect(environment.appActions.flushedDeviceUdids.isEmpty)
    }

    private static func capture(_ environment: SnapshotTestEnvironment, contents: SnapshotContents) async throws -> SnapshotCapture {
        try await environment.service.captureSnapshot(of: environment.target,
                                                      label: "Baseline",
                                                      contents: contents,
                                                      includeCaches: false,
                                                      terminatingApp: true,
                                                      progress: nil)
    }

    private static func theme(in snapshot: AppSnapshot) throws -> String? {
        let container = try #require(snapshot.manifest.containers.first { $0.kind == .appData })
        let url = snapshot.payloadURL(for: container)
            .appendingPathComponent(SimulatorPaths.userDefaultsPath)
            .appendingPathComponent("\(domain).plist")
        let values = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]

        return values?["theme"] as? String
    }
}
