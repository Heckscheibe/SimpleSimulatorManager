//
//  MenuTreeBuilder.swift
//  SimulatorManager
//
//  Created by Nicolas Hiller on 04.09.26.
//

import Foundation
import SimulatorCore

/// Describes the menu bar menu as a ``MenuNode`` tree.
///
/// A pure function of its inputs: given the same view-model state it produces the same tree, it
/// touches no files, and it subscribes to nothing. Whoever renders the tree is responsible for
/// rebuilding it when observed state changes.
@MainActor
struct MenuTreeBuilder {
    let simulatorManagerViewModel: SimulatorManagerViewModel
    let settingsViewModel: SettingsViewModel
    let cleanupViewModel: CleanupSimulatorsViewModel
    let cleanupRuntimesViewModel: CleanupRuntimesViewModel
    let resetViewModel: ResetSimulatorsViewModel
    let settings: Settings
    let githubService: GithubService
    let updater: any AppUpdating
    /// Defaults to the running bundle's version, and stays injectable so the version section can
    /// be exercised without depending on whichever bundle the tests happen to run in.
    var appVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    /// The instant ages are measured against. A parameter so the tree stays a pure function of its
    /// inputs; the panel advances it while open so the ages do not freeze.
    var now: Date = .init()
    var ageFormatter: AppInstallAgeFormatter = MenuTreeBuilder.sharedAgeFormatter
    /// Offers Save Snapshot to Folder on every app when set. Optional so a test that is not about
    /// snapshots does not have to build one.
    var snapshotSaveViewModel: SnapshotSaveViewModel?
    let openPreferences: @MainActor () -> Void
    let quit: @MainActor () -> Void

    func makeNodes() -> [MenuNode] {
        var nodes = simulatorManagerViewModel.isLoadingInitialDevices ? loadingNodes() : recentAppsNodes()

        nodes.append(.divider(id: "divider.afterRecentApps"))
        nodes.append(contentsOf: deviceTypeNodes())
        nodes.append(.divider(id: "divider.afterDeviceTypes"))
        nodes.append(contentsOf: settingsNodes())
        nodes.append(preferencesNode())
        nodes.append(.divider(id: "divider.afterSettings"))
        nodes.append(cleanupNode())
        nodes.append(cleanupRuntimesNode())
        nodes.append(.divider(id: "divider.afterCleanup"))
        nodes.append(resetNode())
        nodes.append(.divider(id: "divider.afterReset"))
        nodes.append(contentsOf: gitHubNodes())
        nodes.append(.divider(id: "divider.afterGitHub"))
        nodes.append(quitNode())

        return nodes
    }
}

// MARK: - Recent apps

extension MenuTreeBuilder {
    /// Stands in for Recent Apps until the first device load has published, whether or not Recent
    /// Apps is shown, so a panel opened right after launch says it is still loading rather than
    /// "No Recent Apps" over a menu without devices. An informational row like the other status
    /// rows: never selectable, and VoiceOver reads its title as static text.
    func loadingNodes() -> [MenuNode] {
        [.informational(id: "devices.loading", title: "Loading simulators…")]
    }

    func recentAppsNodes() -> [MenuNode] {
        guard settings.showRecentApps else {
            return []
        }

        // Filtered like the device-type sections, so hiding a platform hides it everywhere. Note
        // the list was already capped by `DeviceManager` before this runs, so entries on hidden
        // platforms have already consumed slots — the section can be shorter than the cap.
        let recentApps = simulatorManagerViewModel.recentInstalledApps
            .filter { settings.visiblePlatforms.contains($0.device.simulatorPlatform) }

        guard !recentApps.isEmpty else {
            return [.informational(id: "recentApps.empty", title: "No Recent Apps")]
        }

        let header = MenuNode.sectionHeader(id: "recentApps.header", title: "Recent Apps")

        return [header] + recentApps.map { recentAppNode(for: $0) }
    }

    private func recentAppNode(for appChange: AppChange) -> MenuNode {
        // The identity leaves out everything a rebuild changes, so the open submenu and the selection
        // survive one. The revision carries it instead, because a reinstall moves the app's folders
        // and the rows on screen have to open the new ones.
        let identifier = "recentApp.\(appChange.id)"
        let age = installAge(for: appChange.app,
                             changeType: appChange.replacedBundle ? appChange.changeType : nil)

        return .submenu(id: identifier,
                        title: appChange.app.displayName,
                        subtitle: "\(appChange.device.name) \(appChange.device.osVersion)",
                        actions: openActions(for: appChange.app, handler: simulatorManagerViewModel),
                        age: age,
                        children: shortcutNodes(for: appChange.app,
                                                handler: simulatorManagerViewModel,
                                                identifierPrefix: identifier)
                            + snapshotNodes(for: appChange.app, on: appChange.device, identifierPrefix: identifier)
                            + ageNodes(for: appChange.app, age: age, identifierPrefix: identifier))
            .withRevision("\(appChange.app.installIdentifier)-\(appChange.app.appDocumentsFolderURL?.path ?? "")")
    }
}

// MARK: - Devices

extension MenuTreeBuilder {
    func deviceTypeNodes() -> [MenuNode] {
        simulatorManagerViewModel.deviceTypes
            .filter { settings.visiblePlatforms.contains($0.simulatorPlatform) }
            .map { deviceType in
                let devices = simulatorManagerViewModel.devices.filter { $0.name == deviceType.name }

                return .submenu(id: "deviceType.\(deviceType.id)",
                                title: deviceType.name,
                                children: devices.flatMap { deviceNodes(for: $0) })
            }
    }

    private func deviceNodes(for device: Device) -> [MenuNode] {
        let viewModel = simulatorManagerViewModel.makeDeviceViewModel(for: device)
        let prefix = "device.\(device.udid)"
        var nodes: [MenuNode] = [.informational(id: "\(prefix).state", title: viewModel.stateDescription)]

        if let actionErrorMessage = viewModel.actionErrorMessage {
            nodes.append(.informational(id: "\(prefix).error", title: actionErrorMessage))
        }

        if viewModel.hasAppsInstalled {
            nodes.append(.submenu(id: "\(prefix).contents",
                                  title: viewModel.osVersion,
                                  children: deviceContentNodes(for: viewModel, prefix: prefix)))
        } else {
            nodes.append(.informational(id: "\(prefix).osVersion", title: viewModel.osVersion))
            nodes.append(.informational(id: "\(prefix).noApps", title: "No apps installed"))
        }

        // Each is a filesystem stat, so asked once per device rather than once per row that
        // depends on it.
        let folders = DeviceFolders(hasApps: viewModel.hasAppsFolder, hasAppPackages: viewModel.hasAppPackagesFolder)

        nodes.append(contentsOf: deviceFolderNodes(for: viewModel, prefix: prefix, folders: folders))

        if viewModel.isPerformingAction {
            nodes.append(.informational(id: "\(prefix).actionProgress", title: viewModel.currentActionTitle))
        } else {
            nodes.append(.action(id: "\(prefix).erase",
                                 title: "Erase Simulator",
                                 isDestructive: true,
                                 actions: [MenuActionItem(title: "Erase Simulator") { viewModel.eraseDevice() }]))
        }

        nodes.append(.divider(id: "\(prefix).divider"))

        return nodes
    }

    private func deviceFolderNodes(for viewModel: DeviceViewModel, prefix: String, folders: DeviceFolders) -> [MenuNode] {
        let device = viewModel.device
        var nodes: [MenuNode] = [
            .action(id: "\(prefix).simulatorFolder",
                    title: "Simulator Folder",
                    actions: [MenuActionItem(title: "Simulator Folder") { viewModel.didSelectSimulatorFolder(for: device) }])
        ]

        if folders.hasApps {
            nodes.append(.action(id: "\(prefix).appFolder",
                                 title: "App Folder",
                                 actions: [MenuActionItem(title: "App Folder") { viewModel.didSelectAppsFolder(for: device) }]))
        }

        if folders.hasAppPackages {
            nodes.append(.action(id: "\(prefix).appPackageFolder",
                                 title: "App Package Folder",
                                 actions: [MenuActionItem(title: "App Package Folder") { viewModel.didSelectAppPackagesFolder(for: device) }]))
        }

        nodes.append(deviceCopyPathNode(for: viewModel, prefix: prefix, folders: folders))

        return nodes
    }

    /// Mirrors the folder rows above: whatever can be opened can also have its path copied.
    private func deviceCopyPathNode(for viewModel: DeviceViewModel, prefix: String, folders: DeviceFolders) -> MenuNode {
        let device = viewModel.device
        var children: [MenuNode] = [
            .action(id: "\(prefix).copyPath.simulatorFolder", title: "Simulator Folder") {
                viewModel.didSelectCopyPath(of: device.url)
            }
        ]

        if folders.hasApps {
            children.append(.action(id: "\(prefix).copyPath.appFolder", title: "App Folder") {
                viewModel.didSelectCopyPath(of: device.appDataFolder)
            })
        }

        if folders.hasAppPackages {
            children.append(.action(id: "\(prefix).copyPath.appPackageFolder", title: "App Package Folder") {
                viewModel.didSelectCopyPath(of: device.appPackagesFolder)
            })
        }

        return .submenu(id: "\(prefix).copyPath", title: "Copy Path", children: children)
    }

    /// The contents of a device's OS-version submenu: apps, then app groups, fenced by the same
    /// dividers the menu draws today.
    private func deviceContentNodes(for viewModel: DeviceViewModel, prefix: String) -> [MenuNode] {
        [.divider(id: "\(prefix).contents.dividerTop")]
            + appNodes(for: viewModel, prefix: prefix)
            + [.divider(id: "\(prefix).contents.dividerMiddle")]
            + appGroupNodes(for: viewModel, prefix: prefix)
            + [.divider(id: "\(prefix).contents.dividerBottom")]
    }

    private func appNodes(for viewModel: DeviceViewModel, prefix: String) -> [MenuNode] {
        var nodes: [MenuNode] = []

        // The "Apps" header is drawn only when the device has *no* apps installed. That cannot
        // happen, because the header is reached only from inside the apps submenu, which is itself
        // conditional on apps existing — so the header never appears today.
        if !viewModel.hasAppsInstalled {
            nodes.append(.sectionHeader(id: "\(prefix).apps.header", title: "Apps"))
        }

        nodes.append(contentsOf: viewModel.apps.map { app in
            // Keyed by install rather than by bundle identifier: two containers can share one, and
            // duplicate row identifiers make `ForEach` misbehave and highlight both rows at once.
            let identifier = "\(prefix).app.\(app.installIdentifier)"
            let age = installAge(for: app, changeType: nil)

            return .submenu(id: identifier,
                            title: app.displayName,
                            actions: openActions(for: app, handler: viewModel),
                            age: age,
                            children: shortcutNodes(for: app,
                                                    handler: viewModel,
                                                    identifierPrefix: identifier)
                                + snapshotNodes(for: app, on: viewModel.device, identifierPrefix: identifier)
                                + ageNodes(for: app, age: age, identifierPrefix: identifier))
        })

        return nodes
    }

    private func appGroupNodes(for viewModel: DeviceViewModel, prefix: String) -> [MenuNode] {
        var nodes: [MenuNode] = []

        if !viewModel.appGroups.isEmpty {
            nodes.append(.sectionHeader(id: "\(prefix).appGroups.header", title: "AppGroups"))
        }

        nodes.append(contentsOf: viewModel.device.appGroups.map { appGroup in
            let identifier = "\(prefix).appGroup.\(appGroup.identifier)"

            return .submenu(id: identifier,
                            title: "Group \(appGroup.name)",
                            actions: openActions(for: appGroup, handler: viewModel),
                            children: shortcutNodes(for: appGroup,
                                                    handler: viewModel,
                                                    identifierPrefix: identifier))
        })

        return nodes
    }
}

// MARK: - Settings

extension MenuTreeBuilder {
    func settingsNodes() -> [MenuNode] {
        var nodes: [MenuNode] = [
            toggleNode(identifier: "settings.recentApps", title: settingsViewModel.showRecentAppsText) {
                settingsViewModel.toggleRecentAppsVisibility()
            },
            .divider(id: "settings.divider")
        ]

        if settingsViewModel.hasAppleTVDevices {
            nodes.append(toggleNode(identifier: "settings.tvOS", title: settingsViewModel.showAppleTVText) {
                settingsViewModel.toggleTVOSVisibility()
            })
        }

        if settingsViewModel.hasVisionProDevices {
            nodes.append(toggleNode(identifier: "settings.visionOS", title: settingsViewModel.showVisionText) {
                settingsViewModel.toggleVisionOSVisibility()
            })
        }

        if settingsViewModel.hasWatchDevices {
            nodes.append(toggleNode(identifier: "settings.watchOS", title: settingsViewModel.showWatchText) {
                settingsViewModel.toggleWatchOSVisibility()
            })
        }

        if settingsViewModel.hasIPadDevices {
            nodes.append(toggleNode(identifier: "settings.iPadOS", title: settingsViewModel.showIPadText) {
                settingsViewModel.toggleIPadOSVisibility()
            })
        }

        if settingsViewModel.hasIPhoneDevices {
            nodes.append(toggleNode(identifier: "settings.iOS", title: settingsViewModel.showIPhoneText) {
                settingsViewModel.toggleIOSVisibility()
            })
        }

        if settingsViewModel.hasTestRunnerApps {
            nodes.append(toggleNode(identifier: "settings.testRunners", title: settingsViewModel.showTestRunnersText) {
                settingsViewModel.toggleTestRunnersVisibility()
            })
        }

        return nodes
    }

    func preferencesNode() -> MenuNode {
        .action(id: "settings.open",
                title: "Settings…",
                actions: [MenuActionItem(title: "Settings…", perform: openPreferences)])
    }

    private func toggleNode(
        identifier: String,
        title: String,
        perform: @escaping @MainActor () -> Void
    ) -> MenuNode {
        .action(id: identifier, title: title, actions: [MenuActionItem(title: title, perform: perform)])
    }
}

// MARK: - Reset, GitHub and Quit

extension MenuTreeBuilder {
    func resetNode() -> MenuNode {
        let confirmTitle = "Confirm Reset All Simulators"
        let confirmAction = MenuActionItem(title: confirmTitle) { resetViewModel.resetAllSimulators() }
        let confirmNode = MenuNode.action(id: "reset.confirm",
                                          title: confirmTitle,
                                          isDestructive: true,
                                          actions: [confirmAction])

        // Progress is the row's own title ("Resetting..."). The submenu is disabled while a reset
        // runs, so it can never be opened to show anything of its own.
        return .submenu(id: "reset",
                        title: resetViewModel.resetButtonText,
                        iconName: resetViewModel.resetButtonIcon,
                        isEnabled: !resetViewModel.isResettingSimulators,
                        children: [confirmNode])
    }

    func gitHubNodes() -> [MenuNode] {
        var nodes: [MenuNode] = [
            .action(id: "github.project",
                    title: "GitHub Project",
                    actions: [MenuActionItem(title: "GitHub Project") { githubService.openGithubProject() }]),
            .divider(id: "github.divider")
        ]

        if let appVersion {
            nodes.append(.informational(id: "github.version", title: "Version \(appVersion)"))
        }

        // Both rows run the same Sparkle call: with an update waiting, it brings that update's
        // window forward instead of starting a new check. The reminder stays enabled whatever
        // `canCheckForUpdates` says: the session that holds the pending update is itself in
        // progress, and it is the only way back to that update.
        if let pendingUpdateVersion = updater.pendingUpdateVersion {
            nodes.append(.action(id: "github.update",
                                 title: "Update Available",
                                 subtitle: "Version \(pendingUpdateVersion)",
                                 iconName: "info.circle.fill",
                                 actions: [MenuActionItem(title: "Update Available") { updater.checkForUpdates() }]))
        } else {
            nodes.append(.action(id: "github.checkForUpdates",
                                 title: "Check for Updates…",
                                 isEnabled: updater.canCheckForUpdates) { updater.checkForUpdates() })
        }

        return nodes
    }

    func quitNode() -> MenuNode {
        .action(id: "quit", title: "Quit", actions: [MenuActionItem(title: "Quit", perform: quit)])
    }
}

// MARK: - Shared helpers

extension MenuTreeBuilder {
    /// Renders an action list as the rows of a drill-down level.
    func actionNodes(identifierPrefix: String, actions: [MenuActionItem]) -> [MenuNode] {
        actions.map { action in
            .action(id: "\(identifierPrefix).\(MenuNode.identifierComponent(from: action.title))",
                    title: action.title,
                    actions: [action])
        }
    }
}

/// Which of a device's folders exist, read once so the rows that depend on them agree and the
/// filesystem is asked once per device rather than once per row.
private struct DeviceFolders {
    let hasApps: Bool
    let hasAppPackages: Bool
}
