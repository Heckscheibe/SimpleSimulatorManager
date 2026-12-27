//
//  SimulatorQueryService.swift
//  SimulatorMCPServer
//

import Foundation
import os
import SimulatorCore

/// Which container's preferences `read_user_defaults` exports.
public enum UserDefaultsSubject: Sendable, Equatable {
    case app(bundleIdentifier: String)
    case appGroup(identifier: String)
}

/// A request named something that does not exist. Tools report these as `isError`, never as an
/// empty success, so an agent can tell a typo from an empty simulator.
public enum SimulatorQueryError: LocalizedError, Equatable {
    case devicesDirectoryUnavailable
    case unknownDevice(udid: String)
    case unknownApp(bundleIdentifier: String, udid: String?)
    case unknownAppGroup(identifier: String, udid: String)
    case unknownUserDefaultsDomain(domain: String, available: [String])
    case userDefaultsTooLarge(subject: String, characters: Int, domainCount: Int, examples: [String])
    case noUserDefaults(subject: String)
    case unknownCleanupCandidate(id: String)
    case unknownSnapshot(id: String)
    case appHasNoDataContainer(bundleIdentifier: String, udid: String)

    public var errorDescription: String? {
        switch self {
        case .devicesDirectoryUnavailable:
            "The CoreSimulator devices directory could not be located."
        case let .unknownDevice(udid):
            "No simulator with UDID \(udid) exists. Call list_devices for valid UDIDs."
        case let .unknownApp(bundleIdentifier, udid?):
            "No app with bundle identifier \(bundleIdentifier) is installed on simulator \(udid). Call list_apps for valid bundle identifiers."
        case let .unknownApp(bundleIdentifier, nil):
            "No app with bundle identifier \(bundleIdentifier) is installed on any simulator."
        case let .unknownAppGroup(identifier, udid):
            "No app group \(identifier) exists on simulator \(udid). Call list_app_groups for valid identifiers."
        case let .unknownUserDefaultsDomain(domain, available):
            "No UserDefaults domain \(domain) exists in this container. Available domains: \(Self.preview(available))."
        case let .userDefaultsTooLarge(subject, characters, domainCount, examples):
            "The UserDefaults of \(subject) come to \(characters) characters across \(domainCount) domains, more than one result "
                + "can carry. Pass domain to read one, for example \(examples.joined(separator: ", ")). "
                + "list_apps and list_app_groups find others with domain_filter."
        case let .noUserDefaults(subject):
            "\(subject) has not written any UserDefaults yet."
        case let .unknownCleanupCandidate(id):
            "No cleanup candidate with id \(id) exists. Call list_cleanup_candidates for current ids."
        case let .unknownSnapshot(id):
            "No snapshot with id \(id) exists. Call list_snapshots for current ids."
        case let .appHasNoDataContainer(bundleIdentifier, udid):
            "\(bundleIdentifier) on simulator \(udid) has no data container to snapshot. Launch it once so the simulator creates one."
        }
    }

    private static func preview(_ domains: [String]) -> String {
        let shown = domains.prefix(DomainSelection.defaultLimit)
        let rest = domains.count - shown.count

        return shown.joined(separator: ", ") + (rest > 0 ? ", and \(rest) more" : "")
    }
}

/// Everything the tools need, as one async façade. A protocol so the tool layer can be tested
/// without simulators on disk.
public protocol SimulatorQuerying: Sendable {
    func devices() async throws -> [DeviceDTO]
    func apps(onDeviceWithUdid udid: String, domains: DomainSelection) async throws -> [AppDTO]
    func installations(ofBundleIdentifier bundleIdentifier: String) async throws -> [AppInstallationDTO]
    func containers(ofBundleIdentifier bundleIdentifier: String, onDeviceWithUdid udid: String) async throws -> AppContainersDTO
    func appGroups(onDeviceWithUdid udid: String, domains: DomainSelection) async throws -> [AppGroupDTO]
    func recentApps(limit: Int) async throws -> [RecentAppDTO]
    func cleanupCandidates() async throws -> [CleanupCandidateDTO]
    func userDefaultsJSON(of subject: UserDefaultsSubject, onDeviceWithUdid udid: String, domain: String?) async throws -> String
    func shutDownAllSimulators() async throws
    func eraseDevice(withUdid udid: String) async throws
    func eraseAllSimulators() async throws
    func deleteCleanupCandidate(withId id: String) async throws -> CleanupCandidateDTO

    func snapshots(ofBundleIdentifier bundleIdentifier: String?) async throws -> [SnapshotDTO]
    func captureSnapshot(_ request: SnapshotCaptureRequest) async throws -> SnapshotCaptureDTO
    func diffSnapshot(_ request: SnapshotDiffRequest) async throws -> SnapshotDiffDTO
    func restoreSnapshot(withId id: String, ontoDeviceWithUdid udid: String?, acceptingWarnings: Bool) async throws -> SnapshotRestoreDTO
    func deleteSnapshot(withId id: String) async throws -> SnapshotDTO
}

/// Answers tool calls from the same services the menu bar app uses, so both always agree.
///
/// It loads from disk on every call instead of keeping state: the server is short-lived, the
/// simulators change underneath it, and `DeviceManager`'s publishers belong to the app.
public struct SimulatorQueryService: SimulatorQuerying {
    /// The longest export of every domain `read_user_defaults` returns. A single domain asked for
    /// by name is returned whatever its size.
    static let maxUserDefaultsExportCharacters = 100_000

    private let deviceLoader: DeviceLoader
    private let appDiscoveryService: AppDiscoveryService
    private let userDefaultsExporter: any UserDefaultsExporting
    private let resetService: any SimulatorResetServing
    private let cleanupService: any SimulatorCleanupServing
    let snapshotService: any AppSnapshotting

    /// Disk scans block for as long as the simulators take to enumerate, so — as in
    /// `SimulatorCleanupService.workQueue` — they run here rather than on a cooperative thread.
    static let workQueue = DispatchQueue(
        label: "SimulatorQueryService.workQueue",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public init(
        deviceLoader: DeviceLoader = DeviceLoader(),
        appDiscoveryService: AppDiscoveryService = AppDiscoveryService(),
        userDefaultsExporter: any UserDefaultsExporting = UserDefaultsExportService(),
        resetService: any SimulatorResetServing = SimulatorResetService(),
        cleanupService: any SimulatorCleanupServing = SimulatorCleanupService(),
        snapshotService: any AppSnapshotting = AppSnapshotService()
    ) {
        self.deviceLoader = deviceLoader
        self.appDiscoveryService = appDiscoveryService
        self.userDefaultsExporter = userDefaultsExporter
        self.resetService = resetService
        self.cleanupService = cleanupService
        self.snapshotService = snapshotService
    }

    // MARK: - Reading

    public func devices() async throws -> [DeviceDTO] {
        try await Self.workQueue.perform { [deviceLoader] in
            try Self.deviceList(from: deviceLoader)
                .sorted { ($0.name, $0.osVersion, $0.udid) < ($1.name, $1.osVersion, $1.udid) }
                .map(DeviceDTO.init(device:))
        }
    }

    public func apps(onDeviceWithUdid udid: String, domains: DomainSelection) async throws -> [AppDTO] {
        try await Self.workQueue.perform { [self] in
            try loadDevice(withUdid: udid, includingAppGroups: false)
                .apps
                .sorted(by: Self.appOrder)
                .map { AppDTO(app: $0, domains: domains) }
        }
    }

    public func installations(ofBundleIdentifier bundleIdentifier: String) async throws -> [AppInstallationDTO] {
        try await Self.workQueue.perform { [self] in
            let installations = try loadAllDevicesWithoutAppGroups()
                .devices
                .sorted { ($0.name, $0.udid) < ($1.name, $1.udid) }
                .flatMap { device in
                    device.apps
                        .filter { $0.bundleIdentifier == bundleIdentifier }
                        .map { AppInstallationDTO(device: DeviceDTO(device: device), app: AppDTO(app: $0)) }
                }

            guard !installations.isEmpty else {
                throw SimulatorQueryError.unknownApp(bundleIdentifier: bundleIdentifier, udid: nil)
            }

            return installations
        }
    }

    public func containers(ofBundleIdentifier bundleIdentifier: String, onDeviceWithUdid udid: String) async throws -> AppContainersDTO {
        try await Self.workQueue.perform { [self] in
            let device = try loadDevice(withUdid: udid)
            let app = try Self.app(withBundleIdentifier: bundleIdentifier, on: device)
            let appGroups = device.appGroups
                .filter { $0.belongs(to: app) }
                .sorted { $0.identifier < $1.identifier }

            return AppContainersDTO(udid: device.udid, app: app, appGroups: appGroups)
        }
    }

    public func appGroups(onDeviceWithUdid udid: String, domains: DomainSelection) async throws -> [AppGroupDTO] {
        try await Self.workQueue.perform { [self] in
            try loadDevice(withUdid: udid)
                .appGroups
                .sorted { $0.identifier < $1.identifier }
                .map { AppGroupDTO(appGroup: $0, domains: domains) }
        }
    }

    public func recentApps(limit: Int) async throws -> [RecentAppDTO] {
        try await Self.workQueue.perform { [self] in
            // The menu's list first, then its head, so a limit never reorders or re-dedupes it. Every
            // UI test run installs its runner again, which would put it above the app it tested.
            try RecentApps.initial(from: loadAllDevicesWithoutAppGroups().initialAppChanges, hidingTestRunners: true)
                .prefix(limit)
                .map(RecentAppDTO.init(appChange:))
        }
    }

    public func cleanupCandidates() async throws -> [CleanupCandidateDTO] {
        try await cleanupService.loadCleanupCandidates().map(CleanupCandidateDTO.init(candidate:))
    }

    public func userDefaultsJSON(of subject: UserDefaultsSubject, onDeviceWithUdid udid: String, domain: String?) async throws -> String {
        try await Self.workQueue.perform { [self] in
            let isAppGroup =
                if case .appGroup = subject {
                    true
                } else {
                    false
                }
            let device = try loadDevice(withUdid: udid, includingAppGroups: isAppGroup)

            // `ownDomain` is the bundle / group identifier, exactly as `ContainerShortcutHandling` passes it.
            let preferencesURL: URL?
            let ownDomain: String
            let domains: [String]
            let subjectName: String

            switch subject {
            case let .app(bundleIdentifier):
                let app = try Self.app(withBundleIdentifier: bundleIdentifier, on: device)
                preferencesURL = AppContainerShortcut.userDefaults.url(for: app)
                ownDomain = app.bundleIdentifier
                domains = app.userDefaultsDomains
                subjectName = "App \(bundleIdentifier)"
            case let .appGroup(identifier):
                guard let appGroup = device.appGroups.first(where: { $0.identifier == identifier }) else {
                    throw SimulatorQueryError.unknownAppGroup(identifier: identifier, udid: device.udid)
                }

                preferencesURL = AppGroupShortcut.userDefaults.url(for: appGroup)
                ownDomain = appGroup.identifier
                domains = appGroup.userDefaultsDomains
                subjectName = "App group \(identifier)"
            }

            guard let preferencesURL, !domains.isEmpty else {
                throw SimulatorQueryError.noUserDefaults(subject: subjectName)
            }

            if let domain, !domains.contains(domain) {
                throw SimulatorQueryError.unknownUserDefaultsDomain(domain: domain, available: domains)
            }

            let json = try userDefaultsExporter.exportJSON(fromPreferencesDirectoryAt: preferencesURL,
                                                           ownDomain: ownDomain,
                                                           domain: domain)

            if domain == nil, json.count > Self.maxUserDefaultsExportCharacters {
                let exported = UserDefaultsDomain.appDomains(in: domains, ownDomain: ownDomain)
                throw SimulatorQueryError.userDefaultsTooLarge(
                    subject: subjectName,
                    characters: json.count,
                    domainCount: exported.count,
                    examples: DomainSelection(limit: 3).domains(from: exported, ownDomain: ownDomain)
                )
            }

            return json
        }
    }

    // MARK: - Acting

    public func shutDownAllSimulators() async throws {
        try await resetService.shutDownAllSimulators()
    }

    public func eraseDevice(withUdid udid: String) async throws {
        // Validated against the device list first, so simctl never sees an arbitrary string.
        let knownUdids = try await Self.workQueue.perform { [deviceLoader] in
            try Self.deviceList(from: deviceLoader).map(\.udid)
        }

        guard let knownUdid = knownUdids.first(where: { Self.isSameUdid($0, udid) }) else {
            throw SimulatorQueryError.unknownDevice(udid: udid)
        }

        try await resetService.shutDownAndEraseSimulator(deviceUdid: knownUdid)
    }

    public func eraseAllSimulators() async throws {
        try await resetService.shutDownAndResetAllSimulators()
    }

    public func deleteCleanupCandidate(withId id: String) async throws -> CleanupCandidateDTO {
        // Reloaded rather than trusted from an earlier listing: only a candidate that still
        // qualifies right now is deleted, and the caller never supplies a path. Sizing every
        // candidate's folder isn't needed to tell whether it still qualifies.
        guard let candidate = try await cleanupService.loadCleanupCandidates(includingDiskUsage: false)
            .first(where: { $0.id == id }) else {
            throw SimulatorQueryError.unknownCleanupCandidate(id: id)
        }

        try await cleanupService.deleteCleanupCandidate(candidate)
        os_log("MCP server deleted cleanup candidate %{public}@", id)

        return CleanupCandidateDTO(candidate: candidate)
    }
}

// MARK: - Helpers

extension SimulatorQueryService {
    static func appOrder(_ lhs: any SimulatorApp, _ rhs: any SimulatorApp) -> Bool {
        (lhs.displayName.localizedLowercase, lhs.bundleIdentifier) < (rhs.displayName.localizedLowercase, rhs.bundleIdentifier)
    }

    static func deviceList(from deviceLoader: DeviceLoader) throws -> [Device] {
        guard deviceLoader.devicesDirectoryURL != nil else {
            throw SimulatorQueryError.devicesDirectoryUnavailable
        }

        return deviceLoader.loadDeviceList()
    }

    static func app(withBundleIdentifier bundleIdentifier: String, on device: Device) throws -> any SimulatorApp {
        guard let app = device.apps.first(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            throw SimulatorQueryError.unknownApp(bundleIdentifier: bundleIdentifier, udid: device.udid)
        }

        return app
    }

    /// Every device with its apps. App groups are skipped: no caller of this needs them.
    func loadAllDevicesWithoutAppGroups() throws -> DeviceLoader.LoadedDevices {
        guard let loadedDevices = deviceLoader.loadDevices(includingAppGroups: false) else {
            throw SimulatorQueryError.devicesDirectoryUnavailable
        }

        return loadedDevices
    }

    /// Loads the device whose folder is named `udid`. The UDID must be a single path component and
    /// the folder's `device.plist` must carry the same UDID, so a value such as `../..` can never
    /// resolve to a folder outside the devices directory — without decoding every other device.
    func loadDevice(withUdid udid: String, includingAppGroups: Bool = true) throws -> Device {
        guard deviceLoader.devicesDirectoryURL != nil else {
            throw SimulatorQueryError.devicesDirectoryUnavailable
        }
        guard SimulatorPaths.isSinglePathComponent(udid),
              let device = deviceLoader.loadDevice(withUdid: udid, includingAppGroups: includingAppGroups),
              Self.isSameUdid(device.udid, udid) else {
            throw SimulatorQueryError.unknownDevice(udid: udid)
        }

        return device
    }

    /// UDIDs are hex, and the devices directory sits on a case-insensitive volume, so an agent's
    /// lowercased UDID names the same simulator.
    static func isSameUdid(_ lhs: String, _ rhs: String) -> Bool {
        lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }
}
