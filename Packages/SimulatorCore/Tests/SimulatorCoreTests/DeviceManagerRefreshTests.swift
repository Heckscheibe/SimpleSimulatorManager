import Combine
import Foundation
import Testing
@testable import SimulatorCore
import SimulatorCoreTestSupport

/// `refreshDevice` is the one place a single device's apps change, so it derives the recent-apps
/// changes itself. Before, only the folder monitor diffed, and a caller that refreshed the device
/// first (Erase Simulator) advanced the monitor's baseline, so the erased apps were never removed.
@Suite("DeviceManager single-device refresh")
@MainActor
struct DeviceManagerRefreshTests {
    private let udid = "55555555-5555-5555-5555-555555555555"
    private let otherUdid = "66666666-6666-6666-6666-666666666666"

    @Test("Refreshing an erased device drops its apps from Recent Apps")
    func erasedDeviceLeavesRecentApps() async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        try fixture.writeDevice(udid: udid, name: "iPhone 16 Pro")
        try fixture.writeDevice(udid: otherUdid, name: "iPhone 16")
        try fixture.writeApp(bundleIdentifier: "com.example.first", name: "First", onDeviceWithUdid: udid)
        try fixture.writeApp(bundleIdentifier: "com.example.second", name: "Second", onDeviceWithUdid: udid)
        try fixture.writeApp(bundleIdentifier: "com.example.other", name: "Other", onDeviceWithUdid: otherUdid)

        let recorder = await Recorder(fixture: fixture)
        #expect(recorder.recentUdids.contains(udid))

        // What `simctl erase` leaves behind: the device folder without any app containers.
        try FileManager.default.removeItem(at: fixture.deviceURL(udid: udid)
            .appendingPathComponent(SimulatorPaths.dataFolderName)
            .appendingPathComponent("Containers"))

        let device = try #require(recorder.manager.getDevice(withUdid: udid))
        let refreshed = try #require(await recorder.manager.refreshDevice(device))

        #expect(refreshed.apps.isEmpty)
        #expect(!recorder.recentUdids.contains(udid))
        #expect(recorder.latestRecentApps.map(\.app.bundleIdentifier) == ["com.example.other"])
    }

    @Test("An app installed between refreshes is added once")
    func installAppearsOnce() async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        try fixture.writeDevice(udid: udid, name: "iPhone 16 Pro")
        try fixture.writeApp(bundleIdentifier: "com.example.first", name: "First", onDeviceWithUdid: udid)

        let recorder = await Recorder(fixture: fixture)
        try fixture.writeApp(bundleIdentifier: "com.example.new", name: "New", onDeviceWithUdid: udid)

        let device = try #require(recorder.manager.getDevice(withUdid: udid))
        try #require(await recorder.manager.refreshDevice(device) != nil)

        let identifiers = recorder.latestRecentApps.map(\.app.bundleIdentifier)
        #expect(identifiers.filter { $0 == "com.example.new" }.count == 1)
        #expect(Set(identifiers) == ["com.example.first", "com.example.new"])
    }

    @Test("A refresh that changes nothing leaves Recent Apps untouched")
    func unchangedRefreshDoesNotPublishRecentApps() async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        try fixture.writeDevice(udid: udid, name: "iPhone 16 Pro")
        try fixture.writeApp(bundleIdentifier: "com.example.first",
                             name: "First",
                             onDeviceWithUdid: udid,
                             modifiedAt: Date(timeIntervalSince1970: 1_700_000_000))

        let recorder = await Recorder(fixture: fixture)
        let emissionsBefore = recorder.recentAppsEmissions

        let device = try #require(recorder.manager.getDevice(withUdid: udid))
        try #require(await recorder.manager.refreshDevice(device) != nil)

        #expect(recorder.recentAppsEmissions == emissionsBefore)
        #expect(recorder.latestRecentApps.map(\.changeType) == [.installed])
    }

    @Test("A refresh that changes nothing keeps the published device")
    func unchangedRefreshDoesNotPublishDevices() async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        try fixture.writeDevice(udid: udid, name: "iPhone 16 Pro")
        try fixture.writeApp(bundleIdentifier: "com.example.first", name: "First", onDeviceWithUdid: udid)
        try fixture.writeAppGroup(identifier: "group.com.example.first", onDeviceWithUdid: udid)

        let recorder = await Recorder(fixture: fixture)
        let device = try #require(recorder.manager.getDevice(withUdid: udid))
        let emissionsBefore = recorder.deviceEmissions

        #expect(await recorder.manager.refreshDevice(device) === device)
        #expect(recorder.deviceEmissions == emissionsBefore)
    }

    @Test("Preferences an app writes after it was listed are offered everywhere, without counting as an update")
    func preferencesWrittenLaterAreFound() async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        let app = try Self.writeAppWithoutPreferences(in: fixture, udid: udid)
        let recorder = await Recorder(fixture: fixture)
        try #require(recorder.latestRecentApps.first?.app.hasUserDefaults == false)

        try Self.writePreferences(domain: "com.example.first", inContainerAt: app.dataContainerURL)
        let device = try #require(recorder.manager.getDevice(withUdid: udid))
        let refreshed = try #require(await recorder.manager.refreshDevice(device))

        #expect(refreshed.apps.map(\.hasUserDefaults) == [true])
        #expect(recorder.latestRecentApps.map(\.app.hasUserDefaults) == [true])
        #expect(recorder.latestRecentApps.map(\.changeType) == [.installed])
        #expect(recorder.latestRecentApps.map(\.timestamp) == [Self.installedAt])
    }

    @Test("Preferences written to an app group later are found as well")
    func appGroupPreferencesWrittenLaterAreFound() async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        _ = try Self.writeAppWithoutPreferences(in: fixture, udid: udid)
        let groupURL = try fixture.writeAppGroup(identifier: "group.com.example.first", onDeviceWithUdid: udid)
        let recorder = await Recorder(fixture: fixture)

        try Self.writePreferences(domain: "group.com.example.first", inContainerAt: groupURL)
        let device = try #require(recorder.manager.getDevice(withUdid: udid))

        #expect(await recorder.manager.refreshDevice(device)?.appGroups.map(\.hasUserDefaults) == [true])
    }

    @Test("A simulator that is shut down is scanned once more for what its apps wrote")
    func shutdownPicksUpPreferences() async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        let app = try Self.writeAppWithoutPreferences(in: fixture, udid: udid, state: .running)
        let recorder = await Recorder(fixture: fixture)

        try Self.writePreferences(domain: "com.example.first", inContainerAt: app.dataContainerURL)
        try fixture.writeDevice(udid: udid, name: "iPhone 16 Pro", state: .off)
        await recorder.manager.refreshDeviceList()

        let device = try #require(recorder.manager.getDevice(withUdid: udid))
        #expect(device.state == .off)
        #expect(device.apps.map(\.hasUserDefaults) == [true])
        #expect(recorder.latestRecentApps.map(\.app.hasUserDefaults) == [true])
    }
}

private extension DeviceManagerRefreshTests {
    static let installedAt = Date(timeIntervalSince1970: 1_700_000_000)

    /// An app as it is right after an install: the preferences folder is there, and empty.
    static func writeAppWithoutPreferences(
        in fixture: DeviceFixtureDirectory,
        udid: String,
        state: DeviceState = .running
    ) throws -> DeviceFixtureDirectory.InstalledApp {
        try fixture.writeDevice(udid: udid, name: "iPhone 16 Pro", state: state)
        let app = try fixture.writeApp(bundleIdentifier: "com.example.first", name: "First", onDeviceWithUdid: udid)
        try FileManager.default.createDirectory(at: app.dataContainerURL.appendingPathComponent(SimulatorPaths.userDefaultsPath),
                                                withIntermediateDirectories: true)
        for url in [app.dataContainerURL, app.bundleURL] {
            try FileManager.default.setAttributes([.modificationDate: installedAt], ofItemAtPath: url.path)
        }

        return app
    }

    static func writePreferences(domain: String, inContainerAt containerURL: URL) throws {
        let folderURL = containerURL.appendingPathComponent(SimulatorPaths.userDefaultsPath)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["key": "value"], format: .binary, options: 0)
            .write(to: folderURL.appendingPathComponent("\(domain).plist"))
    }
}

// MARK: - Helpers

@MainActor
private final class Recorder {
    let manager: DeviceManager

    private(set) var latestRecentApps: [AppChange] = []
    private(set) var recentAppsEmissions = 0
    private(set) var deviceEmissions = 0
    private var cancellables: Set<AnyCancellable> = []

    init(fixture: DeviceFixtureDirectory) async {
        manager = DeviceManager(devicesDirectoryURL: fixture.url)
        await manager.waitForInitialLoad()
        manager.recentInstalledApps
            .sink { [weak self] changes in
                self?.latestRecentApps = changes
                self?.recentAppsEmissions += 1
            }
            .store(in: &cancellables)
        manager.devices
            .sink { [weak self] _ in self?.deviceEmissions += 1 }
            .store(in: &cancellables)
    }

    var recentUdids: Set<String> {
        Set(latestRecentApps.map(\.device.udid))
    }
}
