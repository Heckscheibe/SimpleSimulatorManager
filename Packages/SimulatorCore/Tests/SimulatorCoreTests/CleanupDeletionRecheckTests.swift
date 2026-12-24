import Foundation
import Testing
@testable import SimulatorCore
import SimulatorCoreTestSupport

/// The menu keeps the result of one scan for as long as the app runs, so what it asks to delete may
/// long since work again. Both services therefore look once more right before deleting.
@Suite("Cleanup rechecks before deleting")
struct CleanupDeletionRecheckTests {
    private let udid = "11111111-1111-1111-1111-111111111111"
    private let imageID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
    private let runtime = "com.apple.CoreSimulator.SimRuntime.iOS-26-1"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Simulators

    @Test("A simulator that still qualifies is deleted")
    func qualifyingSimulatorIsDeleted() async throws {
        try await withSimulatorService { service, simctl, _ in
            try simctl.setDevices([runtime: [device(isAvailable: false)]])
            let candidate = try #require(await service.loadCleanupCandidates().first)

            try await service.deleteCleanupCandidate(candidate)

            #expect(simctl.recordedCommands == ["delete \(udid)"])
        }
    }

    @Test("A simulator whose runtime was installed again after the scan is kept")
    func recoveredSimulatorIsKept() async throws {
        try await withSimulatorService { service, simctl, _ in
            try simctl.setDevices([runtime: [device(isAvailable: false)]])
            let candidate = try #require(await service.loadCleanupCandidates().first)
            try simctl.setAvailableRuntimes([runtime])
            try simctl.setDevices([runtime: [device(isAvailable: true)]])

            await #expect(throws: CleanupDeletionError.noLongerQualifies) {
                try await service.deleteCleanupCandidate(candidate)
            }
            #expect(simctl.recordedCommands.isEmpty)
        }
    }

    @Test("Nothing is deleted when the recheck fails")
    func failedRecheckDeletesNothing() async throws {
        try await withSimulatorService { service, simctl, _ in
            try simctl.setDevices([runtime: [device(isAvailable: false)]])
            let candidate = try #require(await service.loadCleanupCandidates().first)
            try simctl.breakDeviceListing()

            await #expect(throws: (any Error).self) {
                try await service.deleteCleanupCandidate(candidate)
            }
            #expect(simctl.recordedCommands.isEmpty)
        }
    }

    @Test("A directory that was registered after the scan is not moved to the Trash")
    func registeredDirectoryIsKept() async throws {
        try await withSimulatorService { service, simctl, fixture in
            try fixture.writeDevice(udid: udid, name: "iPhone 16 Pro", runtime: runtime)
            try simctl.setAvailableRuntimes([runtime])
            try simctl.setDevices([:])
            let candidate = try #require(await service.loadCleanupCandidates().first)
            #expect(candidate.reasons == [.orphanedDirectory])
            try simctl.setDevices([runtime: [device(isAvailable: true)]])

            await #expect(throws: CleanupDeletionError.noLongerQualifies) {
                try await service.deleteCleanupCandidate(candidate)
            }
            #expect(FileManager.default.fileExists(atPath: fixture.deviceURL(udid: udid).path))
        }
    }

    // MARK: - Runtimes

    @Test("A runtime that still qualifies is deleted")
    func qualifyingRuntimeIsDeleted() async throws {
        try await withRuntimeService { service, simctl in
            let candidate = try #require(await service.loadRuntimeCleanupScan().candidates.first)

            try await service.deleteRuntimeCandidate(candidate)

            #expect(simctl.recordedCommands == ["runtime delete \(imageID)"])
        }
    }

    @Test("A runtime used again after the scan is kept")
    func recentlyUsedRuntimeIsKept() async throws {
        try await withRuntimeService { service, simctl in
            let candidate = try #require(await service.loadRuntimeCleanupScan().candidates.first)
            try simctl.setRuntimeImages([imageID: image(lastUsedDaysAgo: 0)])

            await #expect(throws: CleanupDeletionError.noLongerQualifies) {
                try await service.deleteRuntimeCandidate(candidate)
            }
            #expect(simctl.recordedCommands.isEmpty)
        }
    }

    @Test("A runtime more simulators depend on than the user was told is kept")
    func runtimeWithMoreSimulatorsIsKept() async throws {
        try await withRuntimeService { service, simctl in
            let candidate = try #require(await service.loadRuntimeCleanupScan().candidates.first)
            #expect(candidate.affectedSimulatorCount == 1)
            try simctl.setDevices([runtime: [device(isAvailable: true), device(isAvailable: true)]])

            await #expect(throws: CleanupDeletionError.affectsMoreSimulators) {
                try await service.deleteRuntimeCandidate(candidate)
            }
            #expect(simctl.recordedCommands.isEmpty)
        }
    }

    @Test("A runtime with more running simulators than the user was told is kept")
    func runtimeWithMoreRunningSimulatorsIsKept() async throws {
        try await withRuntimeService { service, simctl in
            let candidate = try #require(await service.loadRuntimeCleanupScan().candidates.first)
            #expect(candidate.bootedSimulatorCount == 0)
            try simctl.setDevices([runtime: [device(isAvailable: true, state: "Booted")]])

            await #expect(throws: CleanupDeletionError.shutsDownMoreSimulators) {
                try await service.deleteRuntimeCandidate(candidate)
            }
            #expect(simctl.recordedCommands.isEmpty)
        }
    }

    // MARK: - Helpers

    private func device(isAvailable: Bool, state: String = "Shutdown") -> [String: Any] {
        var device: [String: Any] = [
            "udid": udid,
            "name": "iPhone 16 Pro",
            "state": state,
            "deviceTypeIdentifier": DeviceFixtureDirectory.DeviceTypeIdentifier.iPhone,
            "isAvailable": isAvailable
        ]
        if !isAvailable {
            device["availabilityError"] = "runtime profile not found using \"System\" match policy"
        }
        return device
    }

    private func image(lastUsedDaysAgo days: Int) -> [String: Any] {
        [
            "identifier": imageID,
            "runtimeIdentifier": runtime,
            "version": "26.1",
            "build": "23B80",
            "state": "Ready",
            "deletable": true,
            "lastUsedAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(-TimeInterval(days) * 86400))
        ]
    }

    private func withSimulatorService(
        _ body: (SimulatorCleanupService, FakeSimctl, DeviceFixtureDirectory) async throws -> Void
    ) async throws {
        let simctl = try FakeSimctl()
        defer { simctl.remove() }
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }
        try simctl.setAvailableRuntimes([])

        try await body(SimulatorCleanupService(simctlLauncherPath: simctl.launcherPath, devicesDirectoryURL: fixture.url),
                       simctl,
                       fixture)
    }

    /// Starts from one unused runtime with one simulator on it.
    private func withRuntimeService(
        _ body: (SimulatorRuntimeCleanupService, FakeSimctl) async throws -> Void
    ) async throws {
        let simctl = try FakeSimctl()
        defer { simctl.remove() }
        try simctl.setDevices([runtime: [device(isAvailable: true)]])
        try simctl.setRuntimeImages([imageID: image(lastUsedDaysAgo: 200)])

        try await body(SimulatorRuntimeCleanupService(unusedThresholdDays: 90,
                                                      now: { [now] in now },
                                                      simctlLauncherPath: simctl.launcherPath),
                       simctl)
    }
}
