import Foundation
@testable import SimulatorCore
import SimulatorCoreTestSupport
import Testing

@Suite("OS version names")
struct OSVersionNameTests {
    @Test("A runtime identifier is read as the platform's name and version", arguments: [
        ("com.apple.CoreSimulator.SimRuntime.xrOS-26-0", "visionOS 26.0"),
        ("com.apple.CoreSimulator.SimRuntime.xrOS", "visionOS"),
        ("com.apple.CoreSimulator.SimRuntime.iOS-26-4", "iOS 26.4"),
        ("com.apple.CoreSimulator.SimRuntime.watchOS-26-5", "watchOS 26.5"),
        ("com.apple.CoreSimulator.SimRuntime.tvOS-18-2", "tvOS 18.2")
    ])
    func formatsRuntimeIdentifiers(runtime: String, expected: String) {
        #expect(SimulatorPaths.formattedOSVersion(from: runtime) == expected)
    }

    @Test("A visionOS simulator is loaded as visionOS")
    func loadsVisionOSSimulator() throws {
        let fixture = try DeviceFixtureDirectory()
        defer { fixture.remove() }

        let udid = "11111111-1111-1111-1111-111111111111"
        try fixture.writeDevice(udid: udid, name: "Apple Vision Pro", runtime: "com.apple.CoreSimulator.SimRuntime.xrOS-26-0")

        #expect(DeviceLoader(devicesDirectoryURL: fixture.url).loadDevice(withUdid: udid)?.osVersion == "visionOS 26.0")
    }

    @Test("A snapshot recorded as xrOS restores onto the same simulator without an OS warning")
    func olderSnapshotHasTheSameOS() async throws {
        let environment = try SnapshotTestEnvironment()
        defer { environment.remove() }

        let snapshot = try await environment.service.captureSnapshot(of: environment.target(osVersion: "xrOS 26.0"),
                                                                     label: "Old",
                                                                     includeCaches: false)
        let stored = try #require(await environment.service.snapshot(withID: snapshot.id))
        let plan = try await environment.service.prepareRestore(of: stored, to: environment.target(osVersion: "visionOS 26.0"))

        #expect(stored.manifest.osVersion == "visionOS 26.0")
        #expect(plan.warnings.isEmpty)
    }
}
