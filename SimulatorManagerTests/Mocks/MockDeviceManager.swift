//
//  MockDeviceManager.swift
//  SimulatorManagerTests
//
//  Created by Nicolas Hiller on 26.07.25.
//

import Foundation
import Combine
@testable import SimulatorManager
@testable import SimulatorCore

class MockDeviceManager: DeviceManaging {
    // MARK: - Publishers
    
    private let deviceTypesSubject = CurrentValueSubject<[DeviceType], Never>([])
    private let devicesSubject = CurrentValueSubject<[Device], Never>([])
    private let recentInstalledAppsSubject = CurrentValueSubject<[AppChange], Never>([])
    /// `false` by default: a mock has nothing to load, and tests that build the menu straight away
    /// expect the loaded state.
    private let isLoadingInitialDevicesSubject = CurrentValueSubject<Bool, Never>(false)
    
    var deviceTypes: AnyPublisher<[DeviceType], Never> {
        deviceTypesSubject.eraseToAnyPublisher()
    }
    
    var devices: AnyPublisher<[Device], Never> {
        devicesSubject.eraseToAnyPublisher()
    }
    
    var recentInstalledApps: AnyPublisher<[AppChange], Never> {
        recentInstalledAppsSubject.eraseToAnyPublisher()
    }

    var isLoadingInitialDevices: AnyPublisher<Bool, Never> {
        isLoadingInitialDevicesSubject.eraseToAnyPublisher()
    }
    
    // MARK: - Mock Data
    
    private var mockDevices: [Device] = []
    private var mockDeviceTypes: [DeviceType] = []
    private var mockRecentInstalledApps: [AppChange] = []
    
    // MARK: - Call Tracking
    
    var resetAndLoadDevicesCalled = false
    var refreshDeviceCalled = false
    var getDeviceCalled = false
    var updateRecentAppsCalled = false
    
    private(set) var lastHidesTestRunnerApps: Bool?

    var lastUpdatedDevice: Device?
    private(set) var refreshedUdids: [String] = []
    var lastQueriedUdid: String?
    var lastAddedChanges: [AppChange] = []
    
    // MARK: - Mock Setup Methods
    
    func setMockDevices(_ devices: [Device]) {
        mockDevices = devices
        devicesSubject.send(devices)
    }
    
    func setMockDeviceTypes(_ deviceTypes: [DeviceType]) {
        mockDeviceTypes = deviceTypes
        deviceTypesSubject.send(deviceTypes)
    }
    
    func setMockIsLoadingInitialDevices(_ isLoading: Bool) {
        isLoadingInitialDevicesSubject.send(isLoading)
    }

    func setMockRecentInstalledApps(_ apps: [AppChange]) {
        mockRecentInstalledApps = apps
        recentInstalledAppsSubject.send(apps)
    }
    
    func simulateAppChanges(_ changes: [AppChange]) {
        // Simulate the lifecycle management for installed apps
        var currentInstalled = mockRecentInstalledApps
        for change in changes {
            let appKey = "\(change.app.bundleIdentifier)-\(change.device.udid)"
            switch change.changeType {
            case .installed:
                currentInstalled.removeAll { existing in
                    let existingKey = "\(existing.app.bundleIdentifier)-\(existing.device.udid)"
                    return existingKey == appKey
                }
                currentInstalled.append(change)
            case .updated:
                currentInstalled.removeAll { existing in
                    let existingKey = "\(existing.app.bundleIdentifier)-\(existing.device.udid)"
                    return existingKey == appKey
                }
                currentInstalled.append(change)
            case .removed:
                currentInstalled.removeAll { existing in
                    let existingKey = "\(existing.app.bundleIdentifier)-\(existing.device.udid)"
                    return existingKey == appKey
                }
            }
        }
        mockRecentInstalledApps = currentInstalled
        recentInstalledAppsSubject.send(currentInstalled)
    }
    
    // MARK: - DeviceManagerProtocol Implementation
    
    func resetAndLoadDevices() async {
        // Nonisolated async, so this would otherwise run on a generic executor: mutate state and
        // publish on the main queue, matching what the real DeviceManager does and keeping the
        // call-tracking flags safe to read from @MainActor tests.
        await MainActor.run {
            resetAndLoadDevicesCalled = true
            mockDevices = []
            mockDeviceTypes = []
            mockRecentInstalledApps = []
            devicesSubject.send([])
            deviceTypesSubject.send([])
            recentInstalledAppsSubject.send([])
        }
    }
    
    @discardableResult
    func refreshDevice(_ device: Device) async -> Device? {
        refreshDeviceCalled = true
        lastUpdatedDevice = device
        refreshedUdids.append(device.udid)

        // Update the device in mock data
        if let index = mockDevices.firstIndex(where: { $0.udid == device.udid }) {
            mockDevices[index] = device
            devicesSubject.send(mockDevices)
            return device
        }

        return nil
    }
    
    func refreshDeviceList() {}

    func getDevice(withUdid udid: String) -> Device? {
        getDeviceCalled = true
        lastQueriedUdid = udid
        return mockDevices.first { $0.udid == udid }
    }
    
    func updateRecentApps(_ changes: [AppChange]) {
        updateRecentAppsCalled = true
        lastAddedChanges = changes
    }

    func setHidesTestRunnerApps(_ hides: Bool) {
        lastHidesTestRunnerApps = hides
    }

    func setMockRecentAppChanges(_ changes: [AppChange]) {
        recentInstalledAppsSubject.send(changes)
    }
}
