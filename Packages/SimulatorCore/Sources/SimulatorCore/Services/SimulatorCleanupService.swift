import Foundation
import os

public protocol SimulatorCleanupServing: AnyObject, Sendable {
    func loadCleanupCandidates() async throws -> [SimulatorCleanupCandidate]
    /// - Parameter includingDiskUsage: Pass `false` when only the candidates themselves matter, for
    ///   example to check one still qualifies; walking every directory to size it is skipped and
    ///   `diskUsageBytes` is only what `simctl` reports.
    func loadCleanupCandidates(includingDiskUsage: Bool) async throws -> [SimulatorCleanupCandidate]
    /// Like ``loadCleanupCandidates()``, but also reports how many simulators were examined.
    func loadCleanupScan() async throws -> SimulatorCleanupScan
    /// Deletes `candidate` if it still qualifies right now, and throws
    /// ``CleanupDeletionError/noLongerQualifies`` without deleting anything if it does not:
    /// the list it came from can be days old.
    func deleteCleanupCandidate(_ candidate: SimulatorCleanupCandidate) async throws
}

public extension SimulatorCleanupServing {
    func loadCleanupCandidates(includingDiskUsage: Bool) async throws -> [SimulatorCleanupCandidate] {
        try await loadCleanupCandidates()
    }

    func loadCleanupScan() async throws -> SimulatorCleanupScan {
        try SimulatorCleanupScan(candidates: await loadCleanupCandidates(), checkedSimulatorCount: nil)
    }
}

struct SimctlDeviceRecord: Sendable, Equatable {
    let udid: String
    let name: String
    let state: String
    let runtimeIdentifier: String
    let deviceTypeIdentifier: String
    let dataPath: String?
    let dataPathSize: Int64?
    let isAvailable: Bool
    let availabilityError: String?
}

struct SimctlRuntimeRecord: Decodable, Sendable, Equatable {
    let identifier: String
    let isAvailable: Bool
}

struct SimulatorDirectoryMetadata: Sendable, Equatable {
    let udid: String
    let name: String
    let runtimeIdentifier: String
    let deviceTypeIdentifier: String
    let lastBootedAt: Date?

    var simulatorPlatform: SimulatorPlatform {
        SimulatorPlatform(from: deviceTypeIdentifier)
    }

    var osVersion: String {
        SimulatorPaths.formattedOSVersion(from: runtimeIdentifier)
    }
}

struct SimulatorDirectoryRecord: Sendable, Equatable {
    enum MetadataStatus: Sendable, Equatable {
        case decoded(SimulatorDirectoryMetadata)
        case missingDevicePlist
        case unreadableDevicePlist
    }

    let udid: String
    let directoryURL: URL
    let metadataStatus: MetadataStatus

    var metadata: SimulatorDirectoryMetadata? {
        guard case let .decoded(metadata) = metadataStatus else {
            return nil
        }

        return metadata
    }
}

public final class SimulatorCleanupService: SimulatorCleanupServing {
    /// `xcrun`, through which every command reaches `simctl`, and the directory that is scanned.
    /// Tests substitute both, so the real scan and delete path runs without touching a simulator.
    private let simctlLauncherPath: String
    private let devicesDirectoryURL: URL?

    public convenience init() {
        self.init(simctlLauncherPath: "/usr/bin/xcrun",
                  devicesDirectoryURL: SimulatorPaths.coreSimulatorDevicesDirectoryURL())
    }

    init(simctlLauncherPath: String, devicesDirectoryURL: URL?) {
        self.simctlLauncherPath = simctlLauncherPath
        self.devicesDirectoryURL = devicesDirectoryURL
    }

    /// Upper bound on filesystem entries visited while sizing a single simulator directory.
    /// A healthy simulator holds on the order of 40k files, so anything far past this is
    /// pathological and not worth stalling the whole scan for.
    static let directorySizeScanEntryLimit = 250_000

    /// Blocking work — process launches and recursive directory walks — must stay off the Swift
    /// concurrency cooperative pool. `Task.detached` shares that pool, so a multi-second directory
    /// scan there occupies a cooperative thread with no suspension point and starves unrelated
    /// async work. Hop to a dedicated queue instead, as `DeviceManager.refreshQueue` does.
    /// Concurrent, so the two `simctl` listings still load in parallel.
    private static let workQueue = DispatchQueue(
        label: "SimulatorCleanupService.workQueue",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public func loadCleanupCandidates() async throws -> [SimulatorCleanupCandidate] {
        try await loadCleanupCandidates(includingDiskUsage: true)
    }

    public func loadCleanupCandidates(includingDiskUsage: Bool) async throws -> [SimulatorCleanupCandidate] {
        try await loadCleanupScan(includingDiskUsage: includingDiskUsage).candidates
    }

    public func loadCleanupScan() async throws -> SimulatorCleanupScan {
        try await loadCleanupScan(includingDiskUsage: true)
    }

    private func loadCleanupScan(includingDiskUsage: Bool) async throws -> SimulatorCleanupScan {
        os_log("Cleanup service started loading candidates")
        // The directories first, not alongside: a directory is an orphan when `simctl` does not
        // know it, so a simulator created between a `simctl` listing and a later directory listing
        // would be taken for one.
        let loadedDirectoryRecords = try await loadDirectoryRecords()

        async let simctlDevices = loadSimctlDevices()
        async let availableRuntimeIdentifiers = loadAvailableRuntimeIdentifiers()

        let loadedSimctlDevices = try await simctlDevices
        let loadedRuntimeIdentifiers = try await availableRuntimeIdentifiers

        os_log(
            "Cleanup service inputs loaded. devices=%{public}ld runtimes=%{public}ld directories=%{public}ld",
            loadedSimctlDevices.count,
            loadedRuntimeIdentifiers.count,
            loadedDirectoryRecords.count
        )

        try Task.checkCancellation()

        // Building candidates walks simulator directories to size them, so it belongs on the
        // work queue too rather than on the cooperative thread running this function.
        let candidates = try await Self.workQueue.perform {
            Self.buildCleanupCandidates(
                simctlDevices: loadedSimctlDevices,
                availableRuntimeIdentifiers: loadedRuntimeIdentifiers,
                directoryRecords: loadedDirectoryRecords,
                directorySizeProvider: { includingDiskUsage ? Self.calculateDirectorySize(at: $0) : nil }
            )
        }

        os_log("Cleanup service built %{public}ld candidates", candidates.count)

        let registeredUDIDs = Set(loadedSimctlDevices.map(\.udid))
        let unregisteredDirectoryCount = Set(loadedDirectoryRecords.map(\.udid)).subtracting(registeredUDIDs).count

        return SimulatorCleanupScan(
            candidates: candidates,
            checkedSimulatorCount: registeredUDIDs.count + unregisteredDirectoryCount
        )
    }

    public func deleteCleanupCandidate(_ candidate: SimulatorCleanupCandidate) async throws {
        // The menu scans once and keeps the result, so by now a missing runtime may have been
        // installed again and the simulator be in use. `simctl delete` cannot be undone.
        guard try await loadCleanupCandidates(includingDiskUsage: false)
            .contains(where: { $0.id == candidate.id && $0.deletionMethod == candidate.deletionMethod }) else {
            os_log("Cleanup service kept %{public}@; it no longer qualifies", candidate.id)
            throw CleanupDeletionError.noLongerQualifies
        }

        os_log("Cleanup service deleting candidate %{public}@ using %{public}@", candidate.id, String(describing: candidate.deletionMethod))
        switch candidate.deletionMethod {
        case let .simctlDelete(udid):
            _ = try await runSimctlCommand(arguments: ["delete", udid])
            os_log("Cleanup service deleted simulator %{public}@ via simctl", udid)
        case let .trashDirectory(directoryURL):
            try await Self.workQueue.perform {
                var resultingItemURL: NSURL?
                try FileManager.default.trashItem(at: directoryURL, resultingItemURL: &resultingItemURL)
            }
            os_log("Cleanup service moved directory to trash: %{public}@", directoryURL.path)
        }
    }

    static func buildCleanupCandidates(
        simctlDevices: [SimctlDeviceRecord],
        availableRuntimeIdentifiers: Set<String>,
        directoryRecords: [SimulatorDirectoryRecord],
        directorySizeProvider: @Sendable (URL) -> Int64? = { calculateDirectorySize(at: $0) }
    ) -> [SimulatorCleanupCandidate] {
        var directoryRecordsByUDID: [String: SimulatorDirectoryRecord] = [:]
        // Keep the deduplicated records as a list too: the orphan pass below must iterate unique
        // records, otherwise two directories claiming the same UDID each yield an `orphan-<udid>`
        // candidate and collide as duplicate SwiftUI `ForEach` identities.
        var uniqueDirectoryRecords: [SimulatorDirectoryRecord] = []

        for record in directoryRecords {
            guard directoryRecordsByUDID[record.udid] == nil else {
                os_log(
                    "Cleanup service encountered duplicate simulator directory UDID %{public}@; ignoring subsequent entry",
                    record.udid
                )
                continue
            }

            directoryRecordsByUDID[record.udid] = record
            uniqueDirectoryRecords.append(record)
        }

        let simctlUDIDs = Set(simctlDevices.map(\.udid))

        var candidates = simctlDevices.compactMap { device in
            makeUnavailableDeviceCandidate(
                from: device,
                availableRuntimeIdentifiers: availableRuntimeIdentifiers,
                directoryRecord: directoryRecordsByUDID[device.udid],
                directorySizeProvider: directorySizeProvider
            )
        }

        candidates.append(contentsOf: uniqueDirectoryRecords.compactMap { directoryRecord in
            guard !simctlUDIDs.contains(directoryRecord.udid) else {
                return nil
            }

            return makeOrphanedDirectoryCandidate(
                from: directoryRecord,
                availableRuntimeIdentifiers: availableRuntimeIdentifiers,
                directorySizeProvider: directorySizeProvider
            )
        })

        return candidates.sorted(by: sortCandidates)
    }

    private func loadSimctlDevices() async throws -> [SimctlDeviceRecord] {
        os_log("Cleanup service loading simctl devices")
        let output = try await runSimctlCommand(arguments: ["list", "devices", "--json"], timeout: SimctlTimeout.listing)
        let data = Data(output.utf8)
        let response = try JSONDecoder().decode(SimctlDevicesResponse.self, from: data)

        let devices = response.devices.flatMap { runtimeIdentifier, devices in
            devices.map { device in
                SimctlDeviceRecord(
                    udid: device.udid,
                    name: device.name,
                    state: device.state,
                    runtimeIdentifier: runtimeIdentifier,
                    deviceTypeIdentifier: device.deviceTypeIdentifier,
                    dataPath: device.dataPath,
                    dataPathSize: device.dataPathSize,
                    isAvailable: device.isAvailable,
                    availabilityError: device.availabilityError
                )
            }
        }

        os_log("Cleanup service loaded %{public}ld simctl devices", devices.count)
        return devices
    }

    private func loadAvailableRuntimeIdentifiers() async throws -> Set<String> {
        os_log("Cleanup service loading available runtimes")
        let output = try await runSimctlCommand(arguments: ["list", "runtimes", "--json"], timeout: SimctlTimeout.listing)
        let data = Data(output.utf8)
        let response = try JSONDecoder().decode(SimctlRuntimesResponse.self, from: data)

        let availableRuntimeIdentifiers = Set(response.runtimes.filter(\.isAvailable).map(\.identifier))
        os_log("Cleanup service loaded %{public}ld available runtimes", availableRuntimeIdentifiers.count)
        return availableRuntimeIdentifiers
    }

    private func loadDirectoryRecords() async throws -> [SimulatorDirectoryRecord] {
        os_log("Cleanup service loading simulator directories")
        return try await Self.workQueue.perform { [devicesDirectoryURL] in
            guard let devicesDirectoryURL else {
                os_log("Cleanup service could not determine CoreSimulator devices directory URL")
                return [SimulatorDirectoryRecord]()
            }
            guard FileManager.default.fileExists(atPath: devicesDirectoryURL.path) else {
                os_log("Cleanup service found no CoreSimulator devices directory at %{public}@", devicesDirectoryURL.path)
                return [SimulatorDirectoryRecord]()
            }

            let directoryURLs = try FileManager.default.contentsOfDirectory(
                at: devicesDirectoryURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )

            let directoryRecords = directoryURLs.compactMap(Self.makeDirectoryRecord(for:))
            os_log("Cleanup service loaded %{public}ld simulator directories", directoryRecords.count)
            return directoryRecords
        }
    }

    /// `timeout` is `nil` for `delete`, which can take a while on a large simulator and must not
    /// be stopped halfway.
    private func runSimctlCommand(arguments: [String], timeout: TimeInterval? = nil) async throws -> String {
        os_log("Cleanup service running simctl command: %{public}@", arguments.joined(separator: " "))

        let output = try await Self.workQueue.perform { [simctlLauncherPath] in
            try Process.execute(command: simctlLauncherPath, arguments: ["simctl"] + arguments, timeout: timeout)
        }

        os_log(
            "Cleanup service completed simctl command: %{public}@ outputLength=%{public}ld",
            arguments.joined(separator: " "),
            output.count
        )

        return output
    }

    private static func makeUnavailableDeviceCandidate(
        from device: SimctlDeviceRecord,
        availableRuntimeIdentifiers: Set<String>,
        directoryRecord: SimulatorDirectoryRecord?,
        directorySizeProvider: (URL) -> Int64?
    ) -> SimulatorCleanupCandidate? {
        guard !device.isAvailable else {
            return nil
        }

        let availabilityError = device.availabilityError?.lowercased()
        var reasons: [SimulatorCleanupReason] = [.unavailable]

        // CoreSimulator only reports the profile as *not found* once the runtime is really gone.
        // A runtime that is merely still downloading, or waiting to be re-fetched after an Xcode
        // or macOS upgrade, is reported by `simctl list runtimes` as not available and therefore
        // missing from `availableRuntimeIdentifiers` too — so absence from that set is not by
        // itself evidence that anything is permanently broken.
        let runtimeProfileMissing = availabilityError?.contains("runtime profile not found") == true
        var hasUnrecoverableFailure = runtimeProfileMissing

        if !availableRuntimeIdentifiers.contains(device.runtimeIdentifier) || runtimeProfileMissing {
            reasons.append(.missingRuntime)
        }

        if availabilityError?.contains("device type profile not found") == true {
            reasons.append(.missingDeviceType)
            hasUnrecoverableFailure = true
        }

        switch directoryRecord?.metadataStatus {
        case .missingDevicePlist?:
            reasons.append(.missingDevicePlist)
            hasUnrecoverableFailure = true
        case .unreadableDevicePlist?:
            reasons.append(.unreadableDeviceMetadata)
            hasUnrecoverableFailure = true
        case .decoded, nil:
            break
        }

        // `isAvailable == false` on its own is not evidence that a simulator is disposable, and
        // neither is a runtime that simctl currently reports as unavailable — both are true while
        // a runtime is downloading, during an Xcode update, and after a macOS upgrade that needs
        // the runtime re-fetched, all states the simulator recovers from on its own. Deletion here
        // goes through `simctl delete`, which is irreversible (unlike the Trash used for orphaned
        // directories), so require a failure the simulator cannot recover from: a runtime or
        // device type profile CoreSimulator reports as *not found*, or broken directory metadata.
        guard hasUnrecoverableFailure else {
            os_log(
                "Cleanup service skipping unavailable simulator %{public}@; no corroborating failure, it may only be temporarily unavailable",
                device.udid
            )
            return nil
        }

        let metadata = directoryRecord?.metadata

        return SimulatorCleanupCandidate(
            id: "simctl-\(device.udid)",
            name: device.name,
            udid: device.udid,
            simulatorPlatform: metadata?.simulatorPlatform ?? SimulatorPlatform(from: device.deviceTypeIdentifier),
            osVersion: metadata?.osVersion ?? SimulatorPaths.formattedOSVersion(from: device.runtimeIdentifier),
            lastBootedAt: metadata?.lastBootedAt,
            diskUsageBytes: device.dataPathSize ?? directoryRecord.flatMap { directorySizeProvider($0.directoryURL) },
            reasons: reasons,
            detailMessage: device.availabilityError,
            deletionMethod: .simctlDelete(device.udid)
        )
    }

    private static func makeOrphanedDirectoryCandidate(
        from directoryRecord: SimulatorDirectoryRecord,
        availableRuntimeIdentifiers: Set<String>,
        directorySizeProvider: (URL) -> Int64?
    ) -> SimulatorCleanupCandidate {
        var reasons: [SimulatorCleanupReason] = [.orphanedDirectory]
        var name = directoryRecord.directoryURL.lastPathComponent
        var simulatorPlatform: SimulatorPlatform?
        var osVersion: String?
        var lastBootedAt: Date?
        var detailMessage = "Simulator directory exists on disk but is not registered with CoreSimulator."

        switch directoryRecord.metadataStatus {
        case let .decoded(metadata):
            name = metadata.name
            simulatorPlatform = metadata.simulatorPlatform
            osVersion = metadata.osVersion
            lastBootedAt = metadata.lastBootedAt

            if !availableRuntimeIdentifiers.contains(metadata.runtimeIdentifier) {
                reasons.append(.missingRuntime)
                detailMessage = "Simulator runtime \(metadata.runtimeIdentifier) is no longer installed"
                    + " and the directory is not registered with CoreSimulator."
            }
        case .missingDevicePlist:
            reasons.append(.missingDevicePlist)
            detailMessage = "Simulator directory is missing device.plist metadata."
        case .unreadableDevicePlist:
            reasons.append(.unreadableDeviceMetadata)
            detailMessage = "Simulator directory contains unreadable device metadata."
        }

        return SimulatorCleanupCandidate(
            id: "orphan-\(directoryRecord.udid)",
            name: name,
            udid: directoryRecord.udid,
            simulatorPlatform: simulatorPlatform,
            osVersion: osVersion,
            lastBootedAt: lastBootedAt,
            diskUsageBytes: directorySizeProvider(directoryRecord.directoryURL),
            reasons: reasons,
            detailMessage: detailMessage,
            deletionMethod: .trashDirectory(directoryRecord.directoryURL)
        )
    }

    static func makeDirectoryRecord(for directoryURL: URL) -> SimulatorDirectoryRecord? {
        guard UUID(uuidString: directoryURL.lastPathComponent) != nil else {
            return nil
        }

        let udid = directoryURL.lastPathComponent
        let metadataURL = directoryURL.appendingPathComponent(SimulatorPaths.devicePlistName)

        guard FileManager.default.fileExists(atPath: metadataURL.path) else {
            return SimulatorDirectoryRecord(
                udid: udid,
                directoryURL: directoryURL,
                metadataStatus: .missingDevicePlist
            )
        }

        do {
            let devicePlist = try CustomPropertyListDecoder().decode(CleanupDevicePlist.self, at: metadataURL)
            let metadata = SimulatorDirectoryMetadata(
                udid: devicePlist.udid ?? udid,
                name: devicePlist.name,
                runtimeIdentifier: devicePlist.runtime,
                deviceTypeIdentifier: devicePlist.deviceType,
                lastBootedAt: devicePlist.lastBootedAt
            )

            return SimulatorDirectoryRecord(
                udid: metadata.udid,
                directoryURL: directoryURL,
                metadataStatus: .decoded(metadata)
            )
        } catch {
            return SimulatorDirectoryRecord(
                udid: udid,
                directoryURL: directoryURL,
                metadataStatus: .unreadableDevicePlist
            )
        }
    }

    static func calculateDirectorySize(at directoryURL: URL) -> Int64? {
        calculateDirectorySize(at: directoryURL, entryLimit: directorySizeScanEntryLimit)
    }

    static func calculateDirectorySize(at directoryURL: URL, entryLimit: Int) -> Int64? {
        // Whether the walk skipped bytes it should have counted. Same rule as the entry cap below:
        // an incomplete total is worse than none, because this number drives a deletion decision.
        var enumerationFailed = false

        // No `.skipsHiddenFiles`: a simulator container is full of dotfiles and hidden caches, and
        // omitting them understates the total by a wide margin.
        guard let enumerator = FileManager.default.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey],
            options: [],
            errorHandler: { url, error in
                // A file disappearing mid-walk is routine for a booted simulator's caches and costs
                // nothing worth reporting, so keep going and still return a total. Anything else —
                // an unreadable directory, an I/O failure — means real bytes went uncounted.
                let nsError = error as NSError
                let isMissingFile = (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError)
                    || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT))

                if !isMissingFile {
                    os_log(
                        "Cleanup service could not enumerate %{public}@ while sizing: %{public}@",
                        url.path,
                        error.localizedDescription
                    )
                    enumerationFailed = true
                }

                // Carry on either way; the flag decides what gets reported at the end.
                return true
            }
        ) else {
            return nil
        }

        var totalSize: Int64 = 0
        var visitedEntries = 0

        while let fileURL = enumerator.nextObject() as? URL {
            visitedEntries += 1

            // Report an unknown size rather than a silently truncated one: the number is shown to
            // someone deciding what to delete, so a wrong total is worse than no total.
            guard visitedEntries <= entryLimit else {
                os_log(
                    "Cleanup service stopped sizing %{public}@ after %{public}ld entries; reporting unknown size",
                    directoryURL.path,
                    entryLimit
                )
                return nil
            }
            guard let resourceValues = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey]),
                  resourceValues.isRegularFile == true else {
                continue
            }

            if let totalFileAllocatedSize = resourceValues.totalFileAllocatedSize {
                totalSize += Int64(totalFileAllocatedSize)
            } else if let fileAllocatedSize = resourceValues.fileAllocatedSize {
                totalSize += Int64(fileAllocatedSize)
            }
        }

        guard !enumerationFailed else {
            os_log(
                "Cleanup service could not size %{public}@ completely; reporting unknown size",
                directoryURL.path
            )
            return nil
        }

        return totalSize == 0 ? nil : totalSize
    }

    private static func sortCandidates(lhs: SimulatorCleanupCandidate, rhs: SimulatorCleanupCandidate) -> Bool {
        let leftPriority = lhs.reasons.map(\.priority).max() ?? 0
        let rightPriority = rhs.reasons.map(\.priority).max() ?? 0

        if leftPriority != rightPriority {
            return leftPriority > rightPriority
        }

        if lhs.diskUsageBytes != rhs.diskUsageBytes {
            return (lhs.diskUsageBytes ?? 0) > (rhs.diskUsageBytes ?? 0)
        }

        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }
}

private struct SimctlDevicesResponse: Decodable {
    let devices: [String: [RawSimctlDevice]]
}

private struct RawSimctlDevice: Decodable {
    let udid: String
    let name: String
    let state: String
    let deviceTypeIdentifier: String
    let dataPath: String?
    let dataPathSize: Int64?
    let isAvailable: Bool
    let availabilityError: String?
}

private struct SimctlRuntimesResponse: Decodable {
    let runtimes: [SimctlRuntimeRecord]
}

private struct CleanupDevicePlist: DecodableURLContainer {
    /// `device.plist` spells the identifier `UDID`; without this mapping the lowercase default
    /// never matches and `udid` silently decodes as nil (compare `Device.CodingKeys`).
    enum CodingKeys: String, CodingKey {
        case udid = "UDID"
        case name
        case runtime
        case deviceType
        case lastBootedAt
        case lastUsedAt
    }

    let udid: String?
    let name: String
    let runtime: String
    let deviceType: String
    let lastBootedAt: Date?
    var url: URL?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        udid = try container.decodeIfPresent(String.self, forKey: .udid)
        name = try container.decode(String.self, forKey: .name)
        runtime = try container.decode(String.self, forKey: .runtime)
        deviceType = try container.decode(String.self, forKey: .deviceType)
        // Newer Xcodes write the time of the last boot as `lastUsedAt`.
        lastBootedAt = container.decodeDateIfUsable(forKey: .lastBootedAt)
            ?? container.decodeDateIfUsable(forKey: .lastUsedAt)
    }
}
