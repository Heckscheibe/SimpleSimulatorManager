import Combine
import Foundation
import Testing
@testable import SimulatorCore
import SimulatorCoreTestSupport

/// Simulators are mostly created, deleted and booted by Xcode or `simctl`, not by this app.
@Suite("Device list refresh")
@MainActor
struct DeviceListRefreshTests {
    private let udid = "55555555-5555-5555-5555-555555555555"
    private let otherUdid = "66666666-6666-6666-6666-666666666666"

    @Test("A simulator created outside the app appears with its apps")
    func createdDeviceAppears() async throws {
        try await withRecorder { fixture, recorder in
            let existing = try #require(recorder.manager.getDevice(withUdid: udid))
            try fixture.writeDevice(udid: otherUdid, name: "iPhone 17")
            try fixture.writeApp(bundleIdentifier: "com.example.new", name: "New", onDeviceWithUdid: otherUdid)

            await recorder.manager.refreshDeviceList()

            #expect(recorder.manager.getDevice(withUdid: otherUdid)?.apps.map(\.bundleIdentifier) == ["com.example.new"])
            #expect(recorder.recentBundleIdentifiers == ["com.example.first", "com.example.new"])
            #expect(recorder.manager.getDevice(withUdid: udid) === existing)
        }
    }

    @Test("A simulator deleted outside the app disappears, and so do its recent apps")
    func deletedDeviceDisappears() async throws {
        try await withRecorder { fixture, recorder in
            fixture.removeDevice(udid: udid)

            await recorder.manager.refreshDeviceList()

            #expect(recorder.manager.getDevice(withUdid: udid) == nil)
            #expect(recorder.recentApps.isEmpty)
        }
    }

    @Test("A renamed and booted simulator is updated and keeps its apps")
    func changedDeviceIsUpdated() async throws {
        try await withRecorder { fixture, recorder in
            try fixture.writeDevice(udid: udid, name: "Renamed", state: .running)

            await recorder.manager.refreshDeviceList()

            let device = try #require(recorder.manager.getDevice(withUdid: udid))
            #expect(device.name == "Renamed")
            #expect(device.state == .running)
            #expect(device.apps.map(\.bundleIdentifier) == ["com.example.first"])
            #expect(recorder.recentApps.map(\.device.name) == ["Renamed"])
        }
    }

    @Test("Nothing is published when nothing changed")
    func unchangedListIsNotPublished() async throws {
        try await withRecorder { _, recorder in
            let emissions = (recorder.deviceEmissions, recorder.recentAppsEmissions)

            await recorder.manager.refreshDeviceList()

            #expect(recorder.deviceEmissions == emissions.0)
            #expect(recorder.recentAppsEmissions == emissions.1)
        }
    }

    @Test("The monitoring service notices a created and a booted simulator, but not writes inside one")
    func monitoringServiceFollowsDevicesDirectory() async throws {
        try await withRecorder { fixture, recorder in
            let spy = DeviceListRefreshSpy(manager: recorder.manager)
            let service = DeviceAppMonitoringService(deviceManager: spy, devicesDirectoryURL: fixture.url)
            // FSEvents may still deliver the fixture's own creation; let that pass first.
            try await Task.sleep(for: .seconds(2))
            let refreshesBefore = spy.refreshCount

            let caches = fixture.deviceURL(udid: udid).appendingPathComponent("data/Library/Caches")
            try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: caches.appendingPathComponent("blob"))
            try await Task.sleep(for: .seconds(2))
            #expect(spy.refreshCount == refreshesBefore)

            try fixture.writeDevice(udid: udid, name: "iPhone 16 Pro", state: .running)
            try fixture.writeDevice(udid: otherUdid, name: "iPhone 17")
            let deadline = ContinuousClock.now + .seconds(10)
            while recorder.manager.getDevice(withUdid: otherUdid) == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }

            #expect(recorder.manager.getDevice(withUdid: otherUdid) != nil)
            #expect(recorder.manager.getDevice(withUdid: udid)?.state == .running)
            withExtendedLifetime(service) {}
        }
    }

    /// The new simulator's apps are read before its folder watch can start, and the watch on the
    /// device list ignores anything that deep, so the watch has to be followed by another look.
    @Test("An app installed between a new simulator's first scan and its folder watch is not missed")
    func installBeforeWatchStartsIsFound() async throws {
        try await withRecorder { fixture, recorder in
            var installed = false
            // Runs while the list is being published, before the service hears about the simulator.
            let installer = recorder.manager.devices.sink { [otherUdid] devices in
                guard !installed, devices.contains(where: { $0.udid == otherUdid }) else {
                    return
                }

                installed = true
                #expect(throws: Never.self) {
                    try fixture.writeApp(bundleIdentifier: "com.example.gap", name: "Gap", onDeviceWithUdid: otherUdid)
                }
            }
            let service = DeviceAppMonitoringService(deviceManager: recorder.manager, devicesDirectoryURL: fixture.url)
            try fixture.writeDevice(udid: otherUdid, name: "iPhone 17")

            let deadline = ContinuousClock.now + .seconds(10)
            while !recorder.recentBundleIdentifiers.contains("com.example.gap"), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }

            #expect(installed)
            #expect(recorder.manager.getDevice(withUdid: otherUdid)?.apps.map(\.bundleIdentifier) == ["com.example.gap"])
            #expect(recorder.recentBundleIdentifiers == ["com.example.first", "com.example.gap"])
            withExtendedLifetime((service, installer)) {}
        }
    }

    @Test("Recent Apps agree on a simulator's name when its own refresh sees the rename first")
    func renameSeenBySingleDeviceRefresh() async throws {
        try await withRecorder { fixture, recorder in
            try fixture.writeApp(bundleIdentifier: "com.example.second", name: "Second", onDeviceWithUdid: udid)
            try fixture.writeDevice(udid: udid, name: "Renamed")

            let device = try #require(recorder.manager.getDevice(withUdid: udid))
            try #require(await recorder.manager.refreshDevice(device) != nil)
            await recorder.manager.refreshDeviceList()

            #expect(recorder.recentBundleIdentifiers == ["com.example.first", "com.example.second"])
            #expect(recorder.recentApps.map(\.device.name) == ["Renamed", "Renamed"])
        }
    }

    /// Starts from one simulator with one app, already loaded.
    private func withRecorder(_ body: @MainActor (DeviceFixtureDirectory, Recorder) async throws -> Void) async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }
        try fixture.writeDevice(udid: udid, name: "iPhone 16 Pro")
        try fixture.writeApp(bundleIdentifier: "com.example.first", name: "First", onDeviceWithUdid: udid)

        try await body(fixture, Recorder(fixture: fixture))
    }
}

// MARK: - Helpers

@MainActor
private final class Recorder {
    let manager: DeviceManager

    private(set) var recentApps: [AppChange] = []
    private(set) var recentAppsEmissions = 0
    private(set) var deviceEmissions = 0
    private var cancellables: Set<AnyCancellable> = []

    var recentBundleIdentifiers: Set<String> {
        Set(recentApps.map(\.app.bundleIdentifier))
    }

    init(fixture: DeviceFixtureDirectory) async {
        manager = DeviceManager(devicesDirectoryURL: fixture.url)
        await manager.waitForInitialLoad()
        manager.recentInstalledApps
            .sink { [weak self] changes in
                self?.recentApps = changes
                self?.recentAppsEmissions += 1
            }
            .store(in: &cancellables)
        manager.devices
            .sink { [weak self] _ in self?.deviceEmissions += 1 }
            .store(in: &cancellables)
    }
}

/// Forwards to a real manager and counts how often the device list is asked for.
private final class DeviceListRefreshSpy: DeviceManaging, @unchecked Sendable {
    private let manager: DeviceManager
    @MainActor private(set) var refreshCount = 0

    init(manager: DeviceManager) {
        self.manager = manager
    }

    var deviceTypes: AnyPublisher<[DeviceType], Never> {
        manager.deviceTypes
    }

    var devices: AnyPublisher<[Device], Never> {
        manager.devices
    }

    var recentInstalledApps: AnyPublisher<[AppChange], Never> {
        manager.recentInstalledApps
    }

    var isLoadingInitialDevices: AnyPublisher<Bool, Never> {
        manager.isLoadingInitialDevices
    }

    func resetAndLoadDevices() async {
        await manager.resetAndLoadDevices()
    }

    func refreshDevice(_ device: Device) async -> Device? {
        await manager.refreshDevice(device)
    }

    func refreshDeviceList() async {
        await MainActor.run { refreshCount += 1 }
        await manager.refreshDeviceList()
    }

    func getDevice(withUdid udid: String) -> Device? {
        manager.getDevice(withUdid: udid)
    }

    func updateRecentApps(_ changes: [AppChange]) {
        manager.updateRecentApps(changes)
    }

    func setHidesTestRunnerApps(_ hides: Bool) {
        manager.setHidesTestRunnerApps(hides)
    }
}
