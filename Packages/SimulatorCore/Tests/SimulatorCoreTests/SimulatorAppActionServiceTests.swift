import Foundation
@testable import SimulatorCore
import Testing

@Suite("Simulator app actions")
struct SimulatorAppActionServiceTests {
    private static let udid = "11111111-1111-1111-1111-111111111111"
    private static let iOSCommand = "spawn \(udid) launchctl kickstart -k user/foreground/com.apple.cfprefsd.xpc.daemon"
    private static let watchOSCommand = "spawn \(udid) launchctl kickstart -k system/com.apple.cfprefsd.xpc.daemon"

    @Test("Flushing preferences restarts the simulator's preferences service once")
    func flushesOnce() async throws {
        let simctl = try FakeSimctl()
        defer { simctl.remove() }

        try await SimulatorAppActionService(launcherPath: simctl.launcherPath).flushPreferences(deviceUdid: Self.udid)

        #expect(simctl.recordedCommands == [Self.iOSCommand])
    }

    @Test("watchOS refuses the user's domain, so the system one is tried next")
    func fallsBackToTheSystemDomain() async throws {
        let simctl = try FakeSimctl()
        defer { simctl.remove() }

        try simctl.refuseCommands(containing: "user/foreground")
        try await SimulatorAppActionService(launcherPath: simctl.launcherPath).flushPreferences(deviceUdid: Self.udid)

        #expect(simctl.recordedCommands == [Self.iOSCommand, Self.watchOSCommand])
    }

    @Test("A simulator that refuses both reports the failure")
    func reportsFailure() async throws {
        let simctl = try FakeSimctl()
        defer { simctl.remove() }

        try simctl.refuseCommands(containing: "kickstart")

        await #expect(throws: (any Error).self) {
            try await SimulatorAppActionService(launcherPath: simctl.launcherPath).flushPreferences(deviceUdid: Self.udid)
        }
    }
}
