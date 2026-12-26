import Foundation
@testable import SimulatorCore
@testable import SimulatorManager
import Testing

/// Pressing Run in Xcode reinstalls the app a few seconds later, which is just when its entry is open.
@Suite("Recent app rows across a rebuild")
@MainActor
struct MenuTreeBuilderRecentAppUpdateTests {
    private let device = TestDataHelpers.createMockDevice(udid: "device-1", name: "iPhone 17", osVersion: "27.0")

    @Test("The open submenu and the selection survive the app being installed again")
    func openSubmenuSurvives() async throws {
        let fixture = MenuTreeFixture()
        defer { fixture.tearDown() }

        await fixture.setRecentApps([change(install: "first", .installed, at: 1000)])
        let before = fixture.makeBuilder().recentAppsNodes()
        let row = try #require(before.last)
        let panel = MenuPanelViewModel()
        panel.openFlyout(for: row, atDepth: 0)
        try #require(panel.levels(in: before).count == 2)

        await fixture.setRecentApps([change(install: "second", .updated, at: 2000)])
        let after = fixture.makeBuilder().recentAppsNodes()

        #expect(after.last?.id == row.id)
        #expect(panel.levels(in: after).count == 2)
    }

    @Test("The open submenu is redrawn, so its rows open the folders of the new installation")
    func openSubmenuIsRedrawn() async throws {
        let fixture = MenuTreeFixture()
        defer { fixture.tearDown() }

        await fixture.setRecentApps([change(install: "first", .updated, at: 1000)])
        let before = try #require(fixture.makeBuilder().recentAppsNodes().last)
        await fixture.setRecentApps([change(install: "second", .updated, at: 1000)])
        let after = try #require(fixture.makeBuilder().recentAppsNodes().last)

        #expect(before.children.map(\.id) == after.children.map(\.id))
        #expect(signature(before.children) != signature(after.children))
        #expect(signature(after.children) == signature(after.children))
        #expect(before.children.first?.revision != after.children.first?.revision)
    }

    @Test("The same app on two simulators has two rows")
    func twoSimulatorsTwoRows() async {
        let fixture = MenuTreeFixture()
        defer { fixture.tearDown() }

        let other = TestDataHelpers.createMockDevice(udid: "device-2", name: "iPad", osVersion: "27.0")
        await fixture.setRecentApps([
            change(install: "first", .installed, at: 1000),
            change(install: "second", .installed, at: 1000, on: other)
        ])

        #expect(Set(fixture.makeBuilder().recentAppsNodes().filter(\.isSubmenu).map(\.id)).count == 2)
    }
}

private extension MenuTreeBuilderRecentAppUpdateTests {
    func change(install: String, _ changeType: ChangeType, at seconds: TimeInterval, on device: Device? = nil) -> AppChange {
        let bundles = URL(fileURLWithPath: "/tmp/Bundle").appendingPathComponent(install)
        let app = TestDataHelpers.createMockApp(bundleIdentifier: "com.test.weather",
                                                displayName: "Weather",
                                                appDocumentsFolderURL: URL(fileURLWithPath: "/tmp/Data/Documents"),
                                                appPackageURL: bundles.appendingPathComponent("Weather.app"))

        return AppChange(app: app,
                         device: device ?? self.device,
                         changeType: changeType,
                         timestamp: Date(timeIntervalSince1970: seconds))
    }

    func signature(_ nodes: [MenuNode]) -> Int {
        let frame = CGRect(x: 0, y: 0, width: 300, height: 22)

        return MenuFlyoutController.signature(of: MenuPanelLevel(title: nil, nodes: nodes, depth: 1),
                                              anchoredTo: frame,
                                              hangingOffFrame: frame)
    }
}
