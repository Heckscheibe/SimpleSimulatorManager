//
//  SimulatorManagerViewModel.swift
//  SimulatorManager
//
//  Created by Nicolas Hiller on 20.10.23.
//

import Foundation
import AppKit
import Combine
import Observation
import os
import SimulatorCore

@MainActor
@Observable
class SimulatorManagerViewModel: ContainerShortcutHandling {
    var deviceTypes: [DeviceType] = []
    var devices: [Device] = []
    var recentInstalledApps: [AppChange] = []
    /// Whether the device manager's first load is still running, so the menu can say so instead of
    /// presenting the empty lists as the real state. Starts `false` and follows the manager a
    /// main-queue turn later, like every other value here: that turn passes before anything is
    /// drawn, and a manager that has nothing to load (a mock) never reports `true`.
    private(set) var isLoadingInitialDevices = false
    
    @ObservationIgnored let containerContent: ContainerContentCopying

    @ObservationIgnored private let deviceManager: DeviceManaging
    @ObservationIgnored private let simulatorResetService: SimulatorResetServing
    @ObservationIgnored private let deviceAppMonitoringService: DeviceAppMonitoring
    private(set) var hidesTestRunnerApps = false

    @ObservationIgnored private var cancellables: Set<AnyCancellable> = []
    @ObservationIgnored private var deviceViewModels: [String: DeviceViewModel] = [:]
    
    init(
        deviceManager: DeviceManaging,
        simulatorResetService: SimulatorResetServing = SimulatorResetService(),
        deviceAppMonitoringService: DeviceAppMonitoring? = nil,
        containerContent: ContainerContentCopying = ContainerContentService(),
        settings: Settings? = nil
    ) {
        self.deviceManager = deviceManager
        self.simulatorResetService = simulatorResetService
        self.containerContent = containerContent
        self.deviceAppMonitoringService = deviceAppMonitoringService ?? DeviceAppMonitoringService(deviceManager: deviceManager)
        bind()
        if let settings {
            bind(to: settings)
        }
    }

    /// Rescans the simulators that are not off, so what their apps wrote since the last scan is
    /// offered: the app folders are watched for installs only, and an app often writes its first
    /// preferences long after it was installed.
    func refreshRunningSimulators() async {
        for device in devices where device.state != .off {
            await deviceManager.refreshDevice(device)
        }
    }

    func makeDeviceViewModel(for device: Device) -> DeviceViewModel {
        if let existingViewModel = deviceViewModels[device.udid] {
            existingViewModel.device = device
            existingViewModel.hidesTestRunnerApps = hidesTestRunnerApps
            return existingViewModel
        }

        let deviceViewModel = DeviceViewModel(
            device: device,
            deviceManager: deviceManager,
            simulatorResetService: simulatorResetService,
            containerContent: containerContent,
            hidesTestRunnerApps: hidesTestRunnerApps
        )
        deviceViewModels[device.udid] = deviceViewModel
        return deviceViewModel
    }
}

private extension SimulatorManagerViewModel {
    /// Hands the test-runner preference to everything that has to apply it. `DeviceManager` needs
    /// it so runners are dropped before the recent-apps cap; the device view models filter their
    /// own lists. Nothing reloads, so a change shows up on the next render.
    func bind(to settings: Settings) {
        settings.$hideTestRunnerApps
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] hides in
                guard let self else {
                    return
                }

                hidesTestRunnerApps = hides
                deviceManager.setHidesTestRunnerApps(hides)
                deviceViewModels.values.forEach { $0.hidesTestRunnerApps = hides }
            }
            .store(in: &cancellables)
    }

    func bind() {
        deviceManager.devices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] devices in
                self?.devices = devices
                self?.syncDeviceViewModels(with: devices)
            }
            .store(in: &cancellables)
        
        deviceManager.deviceTypes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] deviceTypes in
                self?.deviceTypes = deviceTypes
            }
            .store(in: &cancellables)
        
        deviceManager.isLoadingInitialDevices
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isLoading in
                self?.isLoadingInitialDevices = isLoading
            }
            .store(in: &cancellables)

        deviceManager.recentInstalledApps
            .receive(on: DispatchQueue.main)
            .sink { [weak self] recentInstalledApps in
                self?.recentInstalledApps = recentInstalledApps
            }
            .store(in: &cancellables)
        
        simulatorResetService.didResetAllSimulators
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                // The reload belongs to the device manager, so capture it directly rather than
                // hanging the task off this view model's lifetime.
                guard let deviceManager = self?.deviceManager else {
                    return
                }

                Task {
                    await deviceManager.resetAndLoadDevices()
                }
            }
            .store(in: &cancellables)
    }

    func syncDeviceViewModels(with devices: [Device]) {
        let activeUdids = Set(devices.map(\.udid))
        deviceViewModels = deviceViewModels.filter { activeUdids.contains($0.key) }

        for device in devices {
            deviceViewModels[device.udid]?.device = device
        }
    }
}
