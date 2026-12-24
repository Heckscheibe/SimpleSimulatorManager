import Foundation
import Testing
@testable import SimulatorCore
import SimulatorCoreTestSupport

@Suite("App discovery by platform")
struct AppPlatformDiscoveryTests {
    private let udid = "11111111-1111-1111-1111-111111111111"
    private let bundleIdentifier = "com.example.app"

    @Test("An Apple TV app is discovered as one")
    func discoversTVOSApp() throws {
        let app = try #require(try discover(["DTPlatformName": "appletvsimulator"],
                                            deviceType: DeviceFixtureDirectory.DeviceTypeIdentifier.appleTV,
                                            runtime: "com.apple.CoreSimulator.SimRuntime.tvOS-26-1"))

        #expect(app is SimulatorTVOSApp)
        #expect(app.displayName == "Example")
        #expect(app.iconName == "appletv")
        #expect(app.appDocumentsFolderURL != nil)
        #expect(app.appPackageURL != nil)
    }

    @Test("An app without a platform key is still discovered, as an iOS app")
    func discoversAppWithoutPlatform() throws {
        #expect(try discover(removing: ["DTPlatformName"]) is SimulatoriOSApp)
    }

    @Test("An app without a bundle name is called by its display name, else by its file name")
    func namesAppWithoutBundleName() throws {
        #expect(try discover(["CFBundleDisplayName": "Shown"], removing: ["CFBundleName"])?.displayName == "Shown")
        #expect(try discover(removing: ["CFBundleName"])?.displayName == "Example")
    }

    @Test("An app of an unsupported platform stays out of the list")
    func skipsVisionOSApp() throws {
        #expect(try discover(["DTPlatformName": "xrsimulator"]) == nil)
    }

    /// Installs one app whose `Info.plist` is the fixture's usual one with these changes, and
    /// returns what discovery makes of it.
    private func discover(
        _ entries: [String: Any] = [:],
        removing removedKeys: [String] = [],
        deviceType: String = DeviceFixtureDirectory.DeviceTypeIdentifier.iPhone,
        runtime: String = "com.apple.CoreSimulator.SimRuntime.iOS-26-1"
    ) throws -> (any SimulatorApp)? {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }
        try fixture.writeDevice(udid: udid, name: "Simulator", deviceTypeIdentifier: deviceType, runtime: runtime)
        let installed = try fixture.writeApp(bundleIdentifier: bundleIdentifier, name: "Example",
                                             onDeviceWithUdid: udid, additionalInfoPlistEntries: entries)

        let infoPlistURL = installed.bundleURL.appendingPathComponent(AppInfoPlist.infoPlistFileName)
        var infoPlist = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: infoPlistURL),
                                                                                format: nil) as? [String: Any])
        removedKeys.forEach { infoPlist[$0] = nil }
        try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0).write(to: infoPlistURL)

        return try #require(DeviceLoader(devicesDirectoryURL: fixture.url).loadDevices()?.devices.first).apps.first
    }
}
