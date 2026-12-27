//
//  AppSnapshotService.swift
//  SimulatorManager
//
//  Created by Nicolas Hiller on 05.09.26.
//

import Foundation
import os

/// Capturing, restoring and comparing an app's container state.
///
/// The missing primitive this fills is resetting *one* app: `simctl erase` wipes the whole device
/// and forces every app to be reinstalled, which is far too blunt for putting a single app back the
/// way it was ten minutes ago.
public protocol AppSnapshotting: AnyObject, Sendable {
    func snapshots(forBundleIdentifier bundleIdentifier: String) async -> [AppSnapshot]
    func allSnapshots() async -> [AppSnapshot]
    /// Looks a snapshot up by its id alone, so a caller holding only the id — an agent, say —
    /// does not also have to know which app it belongs to.
    func snapshot(withID id: String) async -> AppSnapshot?
    func totalSnapshotByteSize() async -> Int64
    func deleteSnapshot(_ snapshot: AppSnapshot) async throws

    /// - Parameter contents: What to capture. A narrower set that finds nothing throws
    ///   ``AppSnapshotError/nothingInContents(_:)`` rather than producing an empty snapshot.
    /// - Parameter terminatingApp: Stops the app before copying. Apps on SQLite keep recent writes
    ///   in the `-wal` until a checkpoint, and a copy taken while the app writes can pair a store
    ///   with a log that does not match it. A failed terminate is reported, not fatal.
    func captureSnapshot(
        of target: AppSnapshotTarget,
        label: String,
        contents: SnapshotContents,
        includeCaches: Bool,
        terminatingApp: Bool,
        progress: (@Sendable (SnapshotProgress) -> Void)?
    ) async throws -> SnapshotCapture

    /// Validates a restore without performing it, so a restore that was never going to be legal
    /// fails before anything is overwritten.
    /// - Returns: The plan, carrying any mismatches for the caller to confirm.
    /// - Throws: When the snapshot cannot be restored onto this target at all.
    func prepareRestore(of snapshot: AppSnapshot, to target: AppSnapshotTarget) async throws -> SnapshotRestorePlan

    /// Touches only the files in the snapshot's contents, so a databases-only restore puts the
    /// databases back and leaves the documents beside them alone.
    /// - Returns: The safety snapshot taken of the live container before it was overwritten, with the
    ///   same contents, which is all it takes to undo the restore — and whether the app was stopped
    ///   first, since a restore under a running app can be overwritten by it.
    func restore(
        _ plan: SnapshotRestorePlan,
        progress: (@Sendable (SnapshotProgress) -> Void)?
    ) async throws -> SnapshotRestore

    func diff(_ snapshot: AppSnapshot, against other: AppSnapshot) async throws -> AppSnapshotDiff
    func diff(_ snapshot: AppSnapshot, againstLiveContainersOf target: AppSnapshotTarget) async throws -> AppSnapshotDiff

    /// Moves a snapshot out of the store into `directoryURL`, as `folderName` or, when that is
    /// taken, the first free variant of it (see ``SnapshotExportNaming/uniqueDestinationURL(in:folderName:fileExists:)``).
    /// - Returns: Where the snapshot now is.
    func moveSnapshot(_ snapshot: AppSnapshot, into directoryURL: URL, folderName: String) async throws -> URL
}

extension AppSnapshotting {
    /// A capture that leaves the app running.
    func captureSnapshot(
        of target: AppSnapshotTarget,
        label: String,
        contents: SnapshotContents,
        includeCaches: Bool,
        progress: (@Sendable (SnapshotProgress) -> Void)?
    ) async throws -> AppSnapshot {
        try await captureSnapshot(of: target,
                                  label: label,
                                  contents: contents,
                                  includeCaches: includeCaches,
                                  terminatingApp: false,
                                  progress: progress).snapshot
    }

    func captureSnapshot(
        of target: AppSnapshotTarget,
        label: String,
        contents: SnapshotContents = .everything,
        includeCaches: Bool
    ) async throws -> AppSnapshot {
        try await captureSnapshot(of: target, label: label, contents: contents, includeCaches: includeCaches, progress: nil)
    }

    /// - Returns: The safety snapshot.
    func restore(_ plan: SnapshotRestorePlan) async throws -> AppSnapshot {
        try await restore(plan, progress: nil).safetySnapshot
    }
}

public final class AppSnapshotService: AppSnapshotting {
    static let safetySnapshotLabelPrefix = "Before restoring"
    /// How many safety snapshots of one app are kept. Every restore takes one, so a migration test
    /// that restores in a loop would otherwise fill the disk with undo points nobody goes back to.
    static let retainedSafetySnapshotCount = 5

    /// Copying and hashing a container are blocking work, and `Task.detached` shares the Swift
    /// concurrency cooperative pool — a multi-second directory walk there occupies a cooperative
    /// thread with no suspension point and starves unrelated async work. Hop to a dedicated queue
    /// instead, as ``SimulatorCleanupService`` and ``DeviceManager`` do. Concurrent, so two
    /// containers of one snapshot are not serialised behind each other.
    private static let workQueue = DispatchQueue(
        label: "AppSnapshotService.workQueue",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private let store: AppSnapshotStoring
    private let appActionService: SimulatorAppActionServing

    /// Snapshots in Application Support, apps stopped through `simctl`.
    public convenience init() {
        self.init(store: AppSnapshotStore(), appActionService: SimulatorAppActionService())
    }

    init(store: AppSnapshotStoring, appActionService: SimulatorAppActionServing) {
        self.store = store
        self.appActionService = appActionService
    }

    // MARK: - Listing

    public func snapshots(forBundleIdentifier bundleIdentifier: String) async -> [AppSnapshot] {
        let store = store

        return (try? await Self.workQueue.perform { store.snapshots(forBundleIdentifier: bundleIdentifier) }) ?? []
    }

    public func allSnapshots() async -> [AppSnapshot] {
        let store = store

        return (try? await Self.workQueue.perform { store.allSnapshots() }) ?? []
    }

    public func snapshot(withID id: String) async -> AppSnapshot? {
        await allSnapshots().first { $0.id == id }
    }

    public func totalSnapshotByteSize() async -> Int64 {
        let store = store

        return (try? await Self.workQueue.perform { store.totalByteSize() }) ?? 0
    }

    public func deleteSnapshot(_ snapshot: AppSnapshot) async throws {
        let store = store

        try await Self.workQueue.perform { try store.delete(snapshot) }
        os_log("Deleted snapshot %{public}@ of %{public}@", snapshot.id, snapshot.manifest.bundleIdentifier)
    }

    // MARK: - Moving

    public func moveSnapshot(_ snapshot: AppSnapshot, into directoryURL: URL, folderName: String) async throws -> URL {
        let store = store

        let destinationURL = try await Self.workQueue.perform {
            try store.moveToUniqueFolder(snapshot, in: directoryURL, named: folderName)
        }
        os_log("Moved snapshot %{public}@ of %{public}@ to %{public}@",
               snapshot.id,
               snapshot.manifest.bundleIdentifier,
               destinationURL.path)

        return destinationURL
    }

    // MARK: - Capture

    public func captureSnapshot(
        of target: AppSnapshotTarget,
        label: String,
        contents: SnapshotContents,
        includeCaches: Bool,
        terminatingApp: Bool,
        progress: (@Sendable (SnapshotProgress) -> Void)?
    ) async throws -> SnapshotCapture {
        let scope = SnapshotScope(contents: contents, includeCaches: includeCaches)

        // Checked before the app is stopped, so a capture that was going to find nothing does not
        // kill the user's running session on the way to failing.
        if terminatingApp {
            try await Self.workQueue.perform { try Self.checkCapturable(target, scope: scope) }
        }

        let preparation = terminatingApp
            ? await stopApp(target, contents: contents)
            : Preparation(termination: .notRequested)
        let snapshot = try await capture(target,
                                         label: label,
                                         scope: scope,
                                         isSafetySnapshot: false,
                                         progress: progress)

        return SnapshotCapture(snapshot: snapshot,
                               termination: preparation.termination,
                               preferencesFailure: preparation.preferencesFailure)
    }

    // MARK: - Restore

    public func prepareRestore(of snapshot: AppSnapshot, to target: AppSnapshotTarget) async throws -> SnapshotRestorePlan {
        let manifest = snapshot.manifest

        // Restoring across bundle identifiers is not a mismatch to warn about; the containers hold
        // different apps' state and nothing sensible comes of mixing them.
        guard manifest.bundleIdentifier == target.bundleIdentifier else {
            throw AppSnapshotError.bundleIdentifierMismatch(snapshot: manifest.bundleIdentifier,
                                                            target: target.bundleIdentifier)
        }

        // Every payload is checked before a single byte is written. A restore that fails halfway
        // leaves a container that is neither the old state nor the new one. A payload reached
        // through a symlink counts as missing: it is not the snapshot's data.
        try await Self.workQueue.perform {
            for container in manifest.containers {
                guard snapshot.hasPayloadDirectory(for: container) else {
                    throw AppSnapshotError.missingPayload(containerName: container.kind.displayName)
                }
            }
        }

        return SnapshotRestorePlan(snapshot: snapshot,
                                   target: target,
                                   warnings: Self.warnings(restoring: manifest, onto: target))
    }

    public func restore(
        _ plan: SnapshotRestorePlan,
        progress: (@Sendable (SnapshotProgress) -> Void)?
    ) async throws -> SnapshotRestore {
        let target = plan.target
        let manifest = plan.snapshot.manifest

        // Restoring underneath a running app leaves it holding stale, possibly WAL-inconsistent
        // state, and it may write its in-memory copy back over the restored files on exit.
        let preparation = await stopApp(target, contents: manifest.contents)

        // Taken after the terminate, so the undo point is the same settled state the restore
        // overwrites rather than one captured from under a live app.
        let safetySnapshot = try await capture(
            target,
            label: "\(Self.safetySnapshotLabelPrefix) \(Self.describe(manifest))",
            scope: manifest.scope,
            isSafetySnapshot: true,
            progress: nil
        )

        let containersByKind = Self.destinationURLsByKind(for: target)
        var copiedByteCount: Int64 = 0
        // Every container a replace was started on, the failed one included: it may be half
        // emptied, so a rollback has to put it back too.
        var touchedKinds: [SnapshotContainerKind] = []

        do {
            for container in manifest.containers {
                guard let destinationURL = containersByKind[container.kind] else {
                    // Reported as a warning by `prepareRestore` and skipped here: recreating an app
                    // group container the simulator no longer knows about would not register it.
                    os_log("Skipping %{public}@ during restore; it is not present on the target",
                           container.kind.displayName)

                    continue
                }

                touchedKinds.append(container.kind)
                try await replaceContents(of: destinationURL,
                                          with: plan.snapshot,
                                          container: container)

                copiedByteCount += container.byteSize
                progress?(SnapshotProgress(copiedByteCount: copiedByteCount,
                                           totalByteCount: manifest.totalByteSize,
                                           currentRelativePath: container.kind.displayName))
            }
        } catch {
            // A restore that stops halfway leaves containers that are neither the old state nor the
            // new one, so the safety snapshot is put back before the failure is reported.
            let rolledBack = await rollBack(touchedKinds, of: target, to: safetySnapshot)

            os_log("Restoring snapshot %{public}@ failed: %{public}@ (rolled back: %{public}@)",
                   plan.snapshot.id,
                   error.localizedDescription,
                   String(rolledBack))

            throw AppSnapshotError.restoreFailed(reason: error.localizedDescription,
                                                 safetySnapshotID: safetySnapshot.id,
                                                 rolledBack: rolledBack)
        }

        os_log("Restored snapshot %{public}@ onto %{public}@ (%{public}@)",
               plan.snapshot.id,
               target.bundleIdentifier,
               target.deviceUDID)

        await pruneSafetySnapshots(of: target.bundleIdentifier, keeping: [safetySnapshot.id, plan.snapshot.id])

        return SnapshotRestore(safetySnapshot: safetySnapshot,
                               termination: preparation.termination,
                               preferencesFailure: preparation.preferencesFailure)
    }

    // MARK: - Diff

    public func diff(_ snapshot: AppSnapshot, against other: AppSnapshot) async throws -> AppSnapshotDiff {
        let oldContainers = try Self.payloadURLsByKind(of: snapshot)
        let newContainers = try Self.payloadURLsByKind(of: other)
        // A payload only ever holds what its snapshot captured, so only what both hold is compared:
        // otherwise a database-only snapshot would report every document of a full one as removed,
        // and every cache file one side captured would show up as a change.
        let comparedContents = snapshot.manifest.contents.intersection(other.manifest.contents)

        guard !comparedContents.isEmpty else {
            throw AppSnapshotError.nothingToCompare(snapshot.manifest.contents, other.manifest.contents)
        }

        let scope = SnapshotScope(contents: comparedContents,
                                  includeCaches: snapshot.manifest.includesCaches && other.manifest.includesCaches)
        let diffs = try await containerDiffs(oldContainers: oldContainers,
                                             newContainers: newContainers,
                                             scope: scope)

        return AppSnapshotDiff(oldDescription: Self.describe(snapshot.manifest),
                               newDescription: Self.describe(other.manifest),
                               comparedContents: comparedContents,
                               containerDiffs: diffs)
    }

    public func diff(_ snapshot: AppSnapshot, againstLiveContainersOf target: AppSnapshotTarget) async throws -> AppSnapshotDiff {
        let oldContainers = try Self.payloadURLsByKind(of: snapshot)
        let newContainers = Self.destinationURLsByKind(for: target)
        // The live container still holds whatever the snapshot left out, so the same scope is
        // applied to it. Otherwise every cache file the app has written since would be reported as
        // added — and, for a narrower snapshot, every document as well.
        let diffs = try await containerDiffs(oldContainers: oldContainers,
                                             newContainers: newContainers,
                                             scope: snapshot.manifest.scope)

        return AppSnapshotDiff(oldDescription: Self.describe(snapshot.manifest),
                               newDescription: "\(target.appDisplayName) on \(target.deviceName), as installed",
                               comparedContents: snapshot.manifest.contents,
                               containerDiffs: diffs)
    }
}

// MARK: - Capture

private extension AppSnapshotService {
    /// What was done before an app's files are read or replaced.
    struct Preparation {
        let termination: AppTermination
        var preferencesFailure: String?
    }

    /// Stops the app, then has the simulator write the preferences it still holds in memory to disk
    /// and forget them. In that order, because a running app would fill that memory again.
    ///
    /// Without the second step a capture misses what the app set last, and restored preferences are
    /// ignored and then overwritten. See ``SimulatorAppActionServing/flushPreferences(deviceUdid:)``.
    func stopApp(_ target: AppSnapshotTarget, contents: SnapshotContents) async -> Preparation {
        let termination = await terminate(target)

        guard contents.includes(.userDefaults), !target.isDeviceShutDown else {
            return Preparation(termination: termination)
        }

        do {
            try await appActionService.flushPreferences(deviceUdid: target.deviceUDID)

            return Preparation(termination: termination)
        } catch {
            os_log("Could not flush the preferences of %{public}@: %{public}@", target.deviceUDID, error.localizedDescription)

            return Preparation(termination: termination, preferencesFailure: error.localizedDescription)
        }
    }

    /// Reported rather than fatal: refusing to capture or restore because the app could not be
    /// stopped would block the common case where the device is not even booted.
    func terminate(_ target: AppSnapshotTarget) async -> AppTermination {
        do {
            switch try await appActionService.terminateApp(bundleIdentifier: target.bundleIdentifier,
                                                           deviceUdid: target.deviceUDID) {
            case .terminated:
                return .terminated
            case .notRunning:
                return .notRunning
            }
        } catch {
            // `simctl` words this differently from one Xcode to the next, so the text cannot decide it.
            guard !target.isDeviceShutDown else {
                return .notRunning
            }

            os_log("Could not terminate %{public}@: %{public}@", target.bundleIdentifier, error.localizedDescription)

            return .failed(message: error.localizedDescription)
        }
    }

    func capture(
        _ target: AppSnapshotTarget,
        label: String,
        scope: SnapshotScope,
        isSafetySnapshot: Bool,
        progress: (@Sendable (SnapshotProgress) -> Void)?
    ) async throws -> AppSnapshot {
        let identifier = UUID().uuidString
        let store = store
        let directoryURL = try await Self.workQueue.perform {
            try store.makeSnapshotDirectory(bundleIdentifier: target.bundleIdentifier, id: identifier)
        }

        do {
            let (containers, fileCount) = try await Self.workQueue.perform {
                try Self.captureContainers(of: target,
                                           into: directoryURL,
                                           scope: scope,
                                           progress: progress)
            }

            guard !containers.isEmpty else {
                throw AppSnapshotError.nothingToCapture
            }

            // An empty narrower snapshot is a mistake the user should hear about, not a folder that
            // restores to nothing. A safety snapshot is exempt: an app whose databases were all
            // deleted since still has to be restorable, and the undo for that is an empty one.
            if scope.contents != .everything, fileCount == 0, !isSafetySnapshot {
                throw AppSnapshotError.nothingInContents(scope.contents)
            }

            let manifest = AppSnapshotManifest(
                id: identifier,
                label: label,
                bundleIdentifier: target.bundleIdentifier,
                appDisplayName: target.appDisplayName,
                appShortVersion: target.appShortVersion,
                appBuildVersion: target.appBuildVersion,
                deviceUDID: target.deviceUDID,
                deviceName: target.deviceName,
                osVersion: target.osVersion,
                createdAt: AppSnapshotManifest.persistableTimestamp(),
                includesCaches: scope.includeCaches,
                contents: scope.contents,
                totalByteSize: containers.reduce(0) { $0 + $1.byteSize },
                containers: containers,
                isSafetySnapshot: isSafetySnapshot
            )

            try await Self.workQueue.perform { try store.write(manifest, to: directoryURL) }
            os_log("Captured snapshot %{public}@ of %{public}@ (%{public}ld bytes)",
                   identifier,
                   target.bundleIdentifier,
                   manifest.totalByteSize)

            return AppSnapshot(manifest: manifest, directoryURL: directoryURL)
        } catch {
            // A payload with no manifest is unlistable and unrestorable, so a failed capture takes
            // its own directory with it rather than leaving dead bytes in Application Support.
            _ = try? await Self.workQueue.perform { store.discardSnapshotDirectory(at: directoryURL) }

            throw error
        }
    }

    /// What ``capture(_:label:scope:isSafetySnapshot:progress:)`` would refuse, found without copying:
    /// no container at all, or a narrower scope with nothing in it.
    ///
    /// Runs before the app is stopped, so its walk is only an existence check; the capture lists
    /// the containers again afterwards.
    static func checkCapturable(_ target: AppSnapshotTarget, scope: SnapshotScope) throws {
        let containerURLs = ([target.dataContainerURL] + target.appGroupContainers.map(\.url))
            .filter { FileManager.default.directoryExistsAtURL($0) }

        guard !containerURLs.isEmpty else {
            throw AppSnapshotError.nothingToCapture
        }

        if scope.contents != .everything,
           try containerURLs.allSatisfy({ try SnapshotContainerFiles.fileSizesByRelativePath(in: $0, scope: scope).isEmpty }) {
            throw AppSnapshotError.nothingInContents(scope.contents)
        }
    }

    static func captureContainers(
        of target: AppSnapshotTarget,
        into directoryURL: URL,
        scope: SnapshotScope,
        progress: (@Sendable (SnapshotProgress) -> Void)?
    ) throws -> (containers: [CapturedContainer], fileCount: Int) {
        let containersDirectoryURL = directoryURL
            .appendingPathComponent(AppSnapshotManifest.containersDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: containersDirectoryURL, withIntermediateDirectories: true)

        var sources: [(kind: SnapshotContainerKind, url: URL, payloadDirectoryName: String)] = []

        if FileManager.default.directoryExistsAtURL(target.dataContainerURL) {
            sources.append((.appData,
                            target.dataContainerURL,
                            AppSnapshotManifest.appDataPayloadDirectoryName))
        }

        for (index, group) in target.appGroupContainers.enumerated()
            where FileManager.default.directoryExistsAtURL(group.url) {
            sources.append((.appGroup(identifier: group.identifier), group.url, "app-group-\(index)"))
        }

        // Every container is listed before anything is copied, which is what makes progress a
        // fraction rather than a spinner. The copy then works through that same list, so a scoped
        // capture reads each file's header once. The listing also counts the files, which is how a
        // narrower snapshot that found nothing is caught before a manifest is written for it.
        //
        // Listed here, after any terminate, and never reused from ``checkCapturable(_:scope:)``:
        // stopping the app changes the very files being captured — a SQLite `-wal` or `-shm`
        // appearing or going, Realm's auxiliary files.
        let listings = try sources.map { try SnapshotContainerFiles.listContainer(at: $0.url, scope: scope) }
        let totalByteCount = listings.reduce(Int64(0)) { $0 + $1.fileByteCount }

        let containers = try zip(sources, listings).map { source, listing in
            let byteSize = try SnapshotContainerFiles.copyContainer(
                listing,
                to: containersDirectoryURL.appendingPathComponent(source.payloadDirectoryName, isDirectory: true),
                totalByteCount: totalByteCount,
                progress: progress
            )

            return CapturedContainer(kind: source.kind,
                                     payloadDirectoryName: source.payloadDirectoryName,
                                     byteSize: byteSize)
        }

        return (containers, listings.reduce(0) { $0 + $1.fileCount })
    }
}

// MARK: - Restore support

private extension AppSnapshotService {
    static func warnings(restoring manifest: AppSnapshotManifest, onto target: AppSnapshotTarget) -> [SnapshotRestoreWarning] {
        var warnings: [SnapshotRestoreWarning] = []

        if manifest.appShortVersion != target.appShortVersion {
            warnings.append(.appShortVersionMismatch(snapshot: manifest.appShortVersion,
                                                     target: target.appShortVersion))
        }
        if manifest.appBuildVersion != target.appBuildVersion {
            warnings.append(.appBuildVersionMismatch(snapshot: manifest.appBuildVersion,
                                                     target: target.appBuildVersion))
        }
        if manifest.osVersion != target.osVersion {
            warnings.append(.osVersionMismatch(snapshot: manifest.osVersion, target: target.osVersion))
        }

        let available = Set(destinationURLsByKind(for: target).keys)
        let captured = Set(manifest.containers.map(\.kind))
        warnings.append(contentsOf: manifest.containers
            .map(\.kind)
            .filter { !available.contains($0) }
            .map(SnapshotRestoreWarning.containerMissingOnTarget))
        // An app group adopted since the snapshot keeps today's state through the restore, so the
        // app would start from a mix of old and new data.
        warnings.append(contentsOf: target.appGroupContainers
            .filter { FileManager.default.directoryExistsAtURL($0.url) }
            .map { SnapshotContainerKind.appGroup(identifier: $0.identifier) }
            .filter { !captured.contains($0) }
            .map(SnapshotRestoreWarning.containerNotInSnapshot))

        return warnings
    }

    /// What a restore must not delete.
    ///
    /// The container metadata plist always, because it identifies the container rather than holding
    /// app state. `Library/Caches` and `tmp` only when the snapshot left them out: there is no
    /// payload to put back, and wiping regenerable data the user deliberately did not capture is
    /// destruction with nothing to show for it.
    static func preservedRelativePaths(includesCaches: Bool) -> Set<String> {
        var preserved: Set<String> = [SnapshotContainerFiles.containerMetadataFileName]

        if !includesCaches {
            preserved.formUnion([SimulatorPaths.cachesPath, SimulatorPaths.temporaryPath])
        }

        return preserved
    }

    static func destinationURLsByKind(for target: AppSnapshotTarget) -> [SnapshotContainerKind: URL] {
        var urlsByKind: [SnapshotContainerKind: URL] = [.appData: target.dataContainerURL]

        for group in target.appGroupContainers {
            urlsByKind[.appGroup(identifier: group.identifier)] = group.url
        }

        return urlsByKind
    }

    /// The same payload check a restore makes: a diff lists file names and sizes, so a payload that
    /// is missing or symlinked out of the snapshot is refused rather than walked.
    static func payloadURLsByKind(of snapshot: AppSnapshot) throws -> [SnapshotContainerKind: URL] {
        var urlsByKind: [SnapshotContainerKind: URL] = [:]

        for container in snapshot.manifest.containers {
            guard snapshot.hasPayloadDirectory(for: container) else {
                throw AppSnapshotError.missingPayload(containerName: container.kind.displayName)
            }

            urlsByKind[container.kind] = snapshot.payloadURL(for: container)
        }

        return urlsByKind
    }

    static func describe(_ manifest: AppSnapshotManifest) -> String {
        let date = manifest.createdAt.formatted(date: .abbreviated, time: .shortened)

        return manifest.label.isEmpty ? date : "\(manifest.label) (\(date))"
    }
}

// MARK: - Restore steps

private extension AppSnapshotService {
    func replaceContents(of destinationURL: URL, with snapshot: AppSnapshot, container: CapturedContainer) async throws {
        let payloadURL = snapshot.payloadURL(for: container)
        let scope = snapshot.manifest.scope
        let preserved = Self.preservedRelativePaths(includesCaches: snapshot.manifest.includesCaches)

        try await Self.workQueue.perform {
            // A narrower snapshot replacing the whole container would wipe the app's documents.
            if scope.contents == .everything {
                try SnapshotContainerFiles.replaceContents(of: destinationURL,
                                                           withContentsOf: payloadURL,
                                                           preservedRelativePaths: preserved)
            } else {
                try SnapshotContainerFiles.replaceScopedContents(of: destinationURL,
                                                                 withContentsOf: payloadURL,
                                                                 scope: scope)
            }
        }
    }

    /// Puts the safety snapshot back onto the containers a failed restore touched.
    /// - Returns: Whether every one of them was put back.
    func rollBack(_ kinds: [SnapshotContainerKind], of target: AppSnapshotTarget, to safetySnapshot: AppSnapshot) async -> Bool {
        let containersByKind = Self.destinationURLsByKind(for: target)
        var rolledBack = true

        for kind in kinds {
            guard let destinationURL = containersByKind[kind],
                  let container = safetySnapshot.manifest.containers.first(where: { $0.kind == kind }) else {
                rolledBack = false

                continue
            }

            do {
                try await replaceContents(of: destinationURL, with: safetySnapshot, container: container)
            } catch {
                os_log("Could not roll %{public}@ back: %{public}@", kind.displayName, error.localizedDescription)
                rolledBack = false
            }
        }

        return rolledBack
    }

    /// Deletes all but the newest ``retainedSafetySnapshotCount`` safety snapshots of an app.
    /// `keeping` are never deleted: the undo point just taken, and a safety snapshot that was itself
    /// just restored, which a caller may well restore again.
    func pruneSafetySnapshots(of bundleIdentifier: String, keeping kept: Set<String>) async {
        let store = store
        let retainedCount = Self.retainedSafetySnapshotCount

        _ = try? await Self.workQueue.perform {
            let expired = store.snapshots(forBundleIdentifier: bundleIdentifier)
                .filter(\.manifest.isSafetySnapshot)
                .dropFirst(retainedCount)
                .filter { !kept.contains($0.id) }

            for snapshot in expired {
                do {
                    try store.delete(snapshot)
                } catch {
                    os_log("Could not delete expired safety snapshot %{public}@: %{public}@",
                           snapshot.id,
                           error.localizedDescription)
                }
            }
        }
    }
}

// MARK: - Diffing

private extension AppSnapshotService {
    func containerDiffs(
        oldContainers: [SnapshotContainerKind: URL],
        newContainers: [SnapshotContainerKind: URL],
        scope: SnapshotScope
    ) async throws -> [SnapshotContainerDiff] {
        let kinds = Set(oldContainers.keys).union(newContainers.keys).sorted { $0.displayName < $1.displayName }

        return try await Self.workQueue.perform {
            try kinds.map { kind in
                try SnapshotComparison.compare(oldContainerURL: oldContainers[kind],
                                               newContainerURL: newContainers[kind],
                                               kind: kind,
                                               scope: scope)
            }
        }
    }
}
