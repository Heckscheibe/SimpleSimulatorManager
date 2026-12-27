//
//  SimulatorAppActionService.swift
//  SimulatorManager
//
//  Created by Nicolas Hiller on 05.09.26.
//

import Foundation
import os

/// What stopping an app found.
public enum AppTerminationOutcome: Sendable, Equatable {
    case terminated
    /// The app was not running, or the device was not booted — already what the caller wanted.
    case notRunning
}

/// App-scoped `simctl` actions, addressed by device UDID plus bundle identifier.
///
/// It exists with a single member because a restore has to stop the app before overwriting what it
/// is holding open. The rest of the per-app actions belong to that feature and extend this seam
/// rather than opening a second place that shells out to `simctl`.
public protocol SimulatorAppActionServing: AnyObject, Sendable {
    /// Stops `bundleIdentifier` on `deviceUdid`.
    ///
    /// Throws only for a real failure. An app that is not running, and a device that is not booted,
    /// both already satisfy what the caller wanted and are reported as ``AppTerminationOutcome/notRunning``.
    @discardableResult
    func terminateApp(bundleIdentifier: String, deviceUdid: String) async throws -> AppTerminationOutcome

    /// Makes the preferences service of a running simulator write what it holds to disk and forget it.
    ///
    /// `cfprefsd` keeps every app's UserDefaults in memory. It writes changes to disk seconds later,
    /// and never notices when a preferences file is replaced underneath it: the app keeps reading the
    /// old values, and the next write puts them back over the new file. Call it after stopping the
    /// app, and before reading or replacing its preferences.
    ///
    /// Takes up to ten seconds when it was already called within the last ten, because the simulator
    /// holds off restarting a service that often.
    func flushPreferences(deviceUdid: String) async throws
}

public final class SimulatorAppActionService: SimulatorAppActionServing, Sendable {
    /// Blocking work stays off the Swift concurrency cooperative pool — same reasoning as
    /// ``SimulatorCleanupService``'s work queue.
    private static let workQueue = DispatchQueue(
        label: "SimulatorAppActionService.workQueue",
        qos: .userInitiated
    )

    /// `simctl` reports both "nothing was running" cases as a failure. Neither is one: the caller
    /// asked for the app not to be running, and it is not running.
    private static let benignFailureFragments = [
        "found nothing to terminate",
        "unable to terminate",
        "no devices are booted",
        "current state: shutdown",
        "invalid device state"
    ]

    /// The preferences service of a simulator, by where its `launchctl` finds it: iOS runs it in the
    /// user's domain, watchOS in the system one and refuses the other.
    private static let preferencesServices = [
        "user/foreground/com.apple.cfprefsd.xpc.daemon",
        "system/com.apple.cfprefsd.xpc.daemon"
    ]

    private let launcherPath: String

    public convenience init() {
        self.init(launcherPath: "/usr/bin/xcrun")
    }

    init(launcherPath: String) {
        self.launcherPath = launcherPath
    }

    @discardableResult
    public func terminateApp(bundleIdentifier: String, deviceUdid: String) async throws -> AppTerminationOutcome {
        let launcherPath = launcherPath

        do {
            let output = try await Self.workQueue.perform {
                try Process.execute(command: launcherPath,
                                    arguments: ["simctl", "terminate", deviceUdid, bundleIdentifier],
                                    timeout: SimctlTimeout.terminate)
            }

            os_log("Terminated %{public}@ on %{public}@: %{public}@", bundleIdentifier, deviceUdid, output)

            return .terminated
        } catch {
            guard Self.isBenignTerminationFailure(error) else {
                throw error
            }

            os_log("Nothing to terminate for %{public}@ on %{public}@", bundleIdentifier, deviceUdid)

            return .notRunning
        }
    }

    public func flushPreferences(deviceUdid: String) async throws {
        let launcherPath = launcherPath

        try await Self.workQueue.perform {
            var failure: Error?

            for service in Self.preferencesServices {
                do {
                    // `-k` ends the running service with a signal it handles by saving first.
                    try Process.execute(command: launcherPath,
                                        arguments: ["simctl", "spawn", deviceUdid, "launchctl", "kickstart", "-k", service],
                                        timeout: SimctlTimeout.flushPreferences)
                    return
                } catch {
                    failure = error
                }
            }

            if let failure {
                throw failure
            }
        }

        os_log("Saved and cleared the preferences cache of %{public}@", deviceUdid)
    }

    static func isBenignTerminationFailure(_ error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()

        return benignFailureFragments.contains { message.contains($0) }
    }
}
