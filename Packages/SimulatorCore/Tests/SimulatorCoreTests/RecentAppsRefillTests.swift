import Combine
import Foundation
@testable import SimulatorCore
import SimulatorCoreTestSupport
import Testing

/// Recent Apps holds the most recent twenty of what can be many more installed apps, so entries that
/// go away leave places the remaining apps have to take.
@Suite("Recent Apps after removals")
@MainActor
struct RecentAppsRefillTests {
    private static let busyUdid = "11111111-1111-1111-1111-111111111111"
    private static let otherUdid = "22222222-2222-2222-2222-222222222222"

    @Test("Uninstalling apps brings back the most recent ones that did not fit")
    func uninstallingRefills() async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        try fixture.writeDevice(udid: Self.busyUdid, name: "iPhone 16 Pro")
        let apps = try Self.writeApps(count: 25, in: fixture, udid: Self.busyUdid, startingAt: 0)
        let manager = DeviceManager(devicesDirectoryURL: fixture.url)
        await manager.waitForInitialLoad()
        try #require(Self.identifiers(manager) == (5 ..< 25).reversed().map { "com.example.app\($0)" })

        for app in apps[22 ..< 25] {
            try Self.uninstall(app)
        }
        let device = try #require(manager.getDevice(withUdid: Self.busyUdid))
        await manager.refreshDevice(device)

        #expect(Self.identifiers(manager) == (2 ..< 22).reversed().map { "com.example.app\($0)" })
    }

    @Test("Deleting a simulator hands its places to the apps on the others")
    func deletingASimulatorRefills() async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        try fixture.writeDevice(udid: Self.otherUdid, name: "iPad")
        try Self.writeApps(count: 5, in: fixture, udid: Self.otherUdid, startingAt: 0)
        try fixture.writeDevice(udid: Self.busyUdid, name: "iPhone 16 Pro")
        try Self.writeApps(count: 20, in: fixture, udid: Self.busyUdid, startingAt: 5)
        let manager = DeviceManager(devicesDirectoryURL: fixture.url)
        await manager.waitForInitialLoad()

        fixture.removeDevice(udid: Self.busyUdid)
        await manager.refreshDeviceList()

        #expect(Self.identifiers(manager) == (0 ..< 5).reversed().map { "com.example.app\($0)" })
    }

    @Test("Refilling keeps what an existing entry says about its app")
    func keepsUpdatedEntries() async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        try fixture.writeDevice(udid: Self.busyUdid, name: "iPhone 16 Pro")
        let apps = try Self.writeApps(count: 2, in: fixture, udid: Self.busyUdid, startingAt: 0)
        let manager = DeviceManager(devicesDirectoryURL: fixture.url)
        await manager.waitForInitialLoad()
        let device = try #require(manager.getDevice(withUdid: Self.busyUdid))
        let app = try #require(device.apps.first { $0.bundleIdentifier == "com.example.app0" })

        manager.updateRecentApps([AppChange(app: app, device: device, changeType: .updated, timestamp: Date())])
        try Self.uninstall(apps[1])
        await manager.refreshDevice(device)

        let recentApps = Self.recentApps(manager)
        #expect(recentApps.map(\.app.bundleIdentifier) == ["com.example.app0"])
        #expect(recentApps.map(\.changeType) == [.updated])
    }

    @Test("Apps removed one after the other stay away while the device list still has them")
    func removalsAheadOfTheDeviceList() async throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        try fixture.writeDevice(udid: Self.busyUdid, name: "iPhone 16 Pro")
        try Self.writeApps(count: 3, in: fixture, udid: Self.busyUdid, startingAt: 0)
        let manager = DeviceManager(devicesDirectoryURL: fixture.url)
        await manager.waitForInitialLoad()
        let device = try #require(manager.getDevice(withUdid: Self.busyUdid))

        for identifier in ["com.example.app0", "com.example.app1"] {
            let app = try #require(device.apps.first { $0.bundleIdentifier == identifier })
            manager.updateRecentApps([AppChange(app: app, device: device, changeType: .removed, timestamp: Date())])
        }

        #expect(Self.identifiers(manager) == ["com.example.app2"])
    }
}

private extension RecentAppsRefillTests {
    /// Apps numbered from `startingAt`, each installed a minute after the one before.
    @discardableResult
    static func writeApps(
        count: Int,
        in fixture: DeviceFixtureDirectory,
        udid: String,
        startingAt start: Int
    ) throws -> [DeviceFixtureDirectory.InstalledApp] {
        try (start ..< start + count).map { index in
            try fixture.writeApp(bundleIdentifier: "com.example.app\(index)",
                                 name: "App \(index)",
                                 onDeviceWithUdid: udid,
                                 modifiedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 60))
        }
    }

    static func uninstall(_ app: DeviceFixtureDirectory.InstalledApp) throws {
        try FileManager.default.removeItem(at: app.dataContainerURL)
        try FileManager.default.removeItem(at: app.bundleURL.deletingLastPathComponent())
    }

    /// The published list; the publisher replays its current value on subscription.
    static func recentApps(_ manager: DeviceManager) -> [AppChange] {
        var latest: [AppChange] = []
        _ = manager.recentInstalledApps.sink { latest = $0 }
        return latest
    }

    static func identifiers(_ manager: DeviceManager) -> [String] {
        recentApps(manager).map(\.app.bundleIdentifier)
    }
}
