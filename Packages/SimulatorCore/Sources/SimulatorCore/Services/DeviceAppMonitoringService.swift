//
//  DeviceAppMonitoringService.swift
//  SimulatorManager
//
//  Created by Nicolas Hiller on 11.07.25.
//

import Combine
import Foundation
import os

// MARK: - Protocol

/// The seam that lets a view model take a monitoring service without starting real FSEvents
/// watches in tests. The service needs no calls from its owner — it follows
/// `DeviceManaging.devices` on its own — so the protocol has no requirements.
@MainActor
public protocol DeviceAppMonitoring: AnyObject {}

/// Service that monitors simulator app changes, and simulators coming, going and changing state, and
/// integrates with DeviceManager.
/// All monitor callbacks are delivered on the main queue, so the whole service is main-actor-isolated.
@MainActor
public class DeviceAppMonitoringService: ObservableObject, DeviceAppMonitoring {
    // MARK: - Types

    /// Bundles a monitor with its change subscription so both share one lifetime.
    private struct MonitoredDevice {
        let monitor: AppFolderMonitor
        let subscription: AnyCancellable
    }

    // MARK: - Properties

    private let deviceManager: DeviceManaging
    private var monitoredDevices: [String: MonitoredDevice] = [:] // UDID -> Monitor
    private var devicesSubscription: AnyCancellable?
    private var initialLoadSubscription: AnyCancellable?
    /// Whether the first device list has arrived; see `updateMonitorForDevice`.
    private var hasInitialDevices = false
    private var deviceListMonitor: FolderMonitor?
    private var deviceListSubscription: AnyCancellable?

    // MARK: - Initialization

    /// - Parameter devicesDirectoryURL: The directory `deviceManager` loads its devices from.
    public init(
        deviceManager: DeviceManaging,
        devicesDirectoryURL: URL? = SimulatorPaths.coreSimulatorDevicesDirectoryURL()
    ) {
        self.deviceManager = deviceManager
        setupDeviceMonitoring()
        if let devicesDirectoryURL {
            setupDeviceListMonitoring(at: devicesDirectoryURL)
        }
    }

    // MARK: - Change Detection

    /// Diffs two app snapshots of a device into installed/updated/removed changes.
    /// An app only counts as updated when its content modification date moved forward,
    /// so unrelated apps on the same device don't flood the recent-apps list.
    ///
    /// `DeviceManager.refreshDevice` applies it to every single-device refresh; this service only
    /// triggers those refreshes and must not diff a second time.
    nonisolated static func computeAppChanges(
        previousApps: [any SimulatorApp],
        currentApps: [any SimulatorApp],
        device: Device,
        now: Date = Date()
    ) -> [AppChange] {
        // Two containers can share a bundle identifier (a stale install plus a fresh one),
        // so keep the most-recently-modified entry rather than trapping on duplicate keys.
        let previousAppsById = Dictionary(previousApps.map { ($0.bundleIdentifier, $0) },
                                          uniquingKeysWith: Self.mostRecentlyModified)
        let currentAppsById = Dictionary(currentApps.map { ($0.bundleIdentifier, $0) },
                                         uniquingKeysWith: Self.mostRecentlyModified)

        var changes: [AppChange] = []

        for (bundleIdentifier, currentApp) in currentAppsById {
            guard let previousApp = previousAppsById[bundleIdentifier] else {
                changes.append(AppChange(app: currentApp,
                                         device: device,
                                         changeType: .installed,
                                         timestamp: currentApp.contentModifiedAt ?? now))
                continue
            }

            if let previousDate = previousApp.contentModifiedAt,
               let currentDate = currentApp.contentModifiedAt,
               currentDate > previousDate {
                changes.append(AppChange(app: currentApp,
                                         device: device,
                                         changeType: .updated,
                                         timestamp: currentDate,
                                         replacedBundle: (currentApp.bundleModifiedAt ?? .distantPast)
                                             > (previousApp.bundleModifiedAt ?? .distantPast)))
            }
        }

        for (bundleIdentifier, previousApp) in previousAppsById where currentAppsById[bundleIdentifier] == nil {
            changes.append(AppChange(app: previousApp,
                                     device: device,
                                     changeType: .removed,
                                     timestamp: now))
        }

        return changes
    }

    /// Tie-breaker for two apps sharing a bundle identifier: prefer the newer container.
    private nonisolated static func mostRecentlyModified(_ lhs: any SimulatorApp, _ rhs: any SimulatorApp) -> any SimulatorApp {
        (rhs.contentModifiedAt ?? .distantPast) > (lhs.contentModifiedAt ?? .distantPast) ? rhs : lhs
    }

    // MARK: - Private Methods

    private func setupDeviceMonitoring() {
        // Monitor device changes to update folder monitors
        devicesSubscription = deviceManager.devices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] devices in
                self?.updateMonitorsForDevices(devices)
            }

        // Subscribed second and published last, so the initial devices are always handled before.
        initialLoadSubscription = deviceManager.isLoadingInitialDevices
            .first { !$0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.hasInitialDevices = true
            }
    }

    /// Follows simulators created, deleted or changed by Xcode or `simctl`.
    ///
    /// A simulator is a folder in the devices directory, and its state is the `device.plist` directly
    /// inside it, so only events that high up matter. Everything deeper is the simulators' own
    /// activity, which a booted one produces constantly.
    private func setupDeviceListMonitoring(at devicesDirectoryURL: URL) {
        let monitor = FolderMonitor(url: devicesDirectoryURL,
                                    latency: 0.1,
                                    eventFilter: FolderEventPathFilter(watchedRoot: devicesDirectoryURL, maximumDepth: 1))

        // Creating or booting a simulator writes several times in a row; one refresh covers them.
        deviceListSubscription = monitor.folderDidChange
            .debounce(for: 1.0, scheduler: DispatchQueue.main)
            .sink { [weak self] in
                Task { @MainActor in
                    await self?.deviceManager.refreshDeviceList()
                }
            }

        do {
            try monitor.startMonitoring()
            deviceListMonitor = monitor
        } catch {
            os_log("Failed to start monitoring the device list: %@", String(describing: error))
        }
    }

    private func updateMonitorsForDevices(_ devices: [Device]) {
        // Remove monitors for devices that no longer exist
        let currentDeviceUDIDs = Set(devices.map(\.udid))
        let monitorsToRemove = monitoredDevices.keys.filter { !currentDeviceUDIDs.contains($0) }

        for udid in monitorsToRemove {
            monitoredDevices.removeValue(forKey: udid)
        }

        // Add monitors for new devices, and re-point existing monitors at the freshly published
        // `Device`. A full reload (`resetAndLoadDevices`) replaces every instance in place of the
        // old clear-then-refill, so nothing else would rebuild them: a monitor left holding the
        // pre-reload snapshot diffs the next folder change against a stale app list and
        // re-reports apps the reload already recorded as installed.
        //
        // Only advance the snapshot here — never recreate the watch. Swapping a fallback watch for
        // the narrower packages-folder one belongs to `refreshMonitor` on the post-event path,
        // which runs after the debounce has already fired; doing it on an arbitrary publish would
        // cancel an in-flight debounce and lose the very install that created that folder.
        for device in devices {
            if let monitored = monitoredDevices[device.udid] {
                monitored.monitor.update(device: device)
            } else {
                updateMonitorForDevice(device)
            }
        }
    }

    private func updateMonitorForDevice(_ device: Device) {
        // Only create monitor if device has app container folder and we don't already have one
        guard device.appDataFolder != nil,
              monitoredDevices[device.udid] == nil else {
            return
        }

        let monitor = AppFolderMonitor(device: device)

        // Don't cache a monitor that failed to start (or had no folder to watch): the guard
        // above would then block any retry forever. Leaving it uncached lets the next
        // device-list publish attempt monitoring again.
        guard monitor.isMonitoring else {
            os_log("Monitoring did not start for device %@; will retry on next update", device.udid)
            return
        }

        let subscription = monitor.appfolderDidChange
            .sink { [weak self] changedDevice in
                self?.handleDeviceAppFolderChange(changedDevice)
            }

        monitoredDevices[device.udid] = MonitoredDevice(monitor: monitor, subscription: subscription)

        // The apps were read before this watch started, and nothing else reports an install made in
        // between, so read them once more. Not for the initial list: that would scan every simulator
        // twice at launch.
        if hasInitialDevices {
            handleDeviceAppFolderChange(device)
        }
    }

    private func handleDeviceAppFolderChange(_ device: Device) {
        // The monitor stays alive across the refresh (FSEvents survives folder changes), so there
        // is no unmonitored window.
        Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            // Refresh only the specific device's apps when its app container folder changes. The
            // refresh itself diffs against the published device and updates Recent Apps, so this
            // service does not compute the changes again.
            guard let updatedDevice = await self.deviceManager.refreshDevice(device) else {
                // Device was removed or could not be reloaded; leave the existing monitor as-is.
                // A genuinely removed device's monitor is torn down on the next device-list publish.
                return
            }

            self.refreshMonitor(for: updatedDevice)
        }
    }

    /// Advance the monitor's device snapshot in place, recreating it only when the watch target
    /// must change — i.e. the fallback data-folder watch is upgraded to a packages-folder watch
    /// once the first app is installed.
    private func refreshMonitor(for device: Device) {
        guard let monitored = monitoredDevices[device.udid] else {
            // No monitor (e.g. device briefly dropped out); create one from scratch.
            updateMonitorForDevice(device)
            return
        }

        if monitored.monitor.isWatchingFallback,
           let packagesFolder = device.appPackagesFolder,
           FileManager.default.directoryExistsAtURL(packagesFolder) {
            monitoredDevices.removeValue(forKey: device.udid)
            updateMonitorForDevice(device)

            // `updateMonitorForDevice` deliberately does not cache a monitor that failed to start.
            // Going blind here would be worse than staying on the broader watch: this device's own
            // events are what drive the next publish, so nothing would trigger the retry. Put the
            // working fallback back instead.
            if monitoredDevices[device.udid] == nil {
                os_log("Monitoring upgrade did not start for device %@; keeping the fallback watch", device.udid)
                monitored.monitor.update(device: device)
                monitoredDevices[device.udid] = monitored
            }
        } else {
            monitored.monitor.update(device: device)
        }
    }
}
