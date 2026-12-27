//
//  Device.swift
//  SimulatorManager
//
//  Created by Nicolas Hiller on 13.10.23.
//

import Foundation
import os

public class Device: ObservableObject, DecodableURLContainer {
    enum CodingKeys: String, CodingKey {
        case udid = "UDID"
        case name
        case lastBootedAt
        case lastUsedAt
        case runtime
        case state
        case deviceType
    }
    
    public let udid: String
    public let name: String
    public let lastBootedAt: Date?
    public let state: DeviceState
    public let simulatorPlatform: SimulatorPlatform
    public let osVersion: String
    
    /// not decoded properties
    public var dataFolder: URL? {
        url?.appendingPathComponent(SimulatorPaths.dataFolderName)
    }
    
    public var appDataFolder: URL? {
        dataFolder?.appendingPathComponent(SimulatorPaths.appDataApplicationsPath)
    }
    
    public var appPackagesFolder: URL? {
        dataFolder?.appendingPathComponent(SimulatorPaths.appBundleApplicationsPath)
    }
    
    public var appGroupsFolder: URL? {
        url?.appendingPathComponent(SimulatorPaths.appGroupsPath)
    }
    
    public var hasAppsInstalled: Bool {
        !apps.isEmpty
    }
    
    @Published public var apps: [any SimulatorApp] = []
    @Published public var appGroups: [AppGroup] = []
    
    public var url: URL?
    
    // MARK: - Custom Decoder
    
    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        udid = try container.decode(String.self, forKey: .udid)
        name = try container.decode(String.self, forKey: .name)
        // Newer Xcodes write the time of the last boot as `lastUsedAt`.
        lastBootedAt = try container.decodeIfPresent(Date.self, forKey: .lastBootedAt)
            ?? container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        let runtime = try container.decode(String.self, forKey: .runtime)
        let deviceType = try container.decode(String.self, forKey: .deviceType)
        state = try container.decode(DeviceState.self, forKey: .state)
        
        // Determine simulatorPlatform and osVersion based on decoded values
        simulatorPlatform = SimulatorPlatform(from: deviceType)
        osVersion = SimulatorPaths.formattedOSVersion(from: runtime)
    }
    
    // MARK: - Custom Initializer
    
    public init(udid: String, name: String, state: DeviceState, simulatorPlatform: SimulatorPlatform, osVersion: String) {
        self.udid = udid
        self.name = name
        self.lastBootedAt = nil
        self.osVersion = osVersion
        self.simulatorPlatform = simulatorPlatform
        self.state = state
    }
}

extension Device {
    /// Whether `other` was decoded from the same `device.plist` contents. Apps are not compared:
    /// they are scanned separately and change on their own.
    func hasSameMetadata(as other: Device) -> Bool {
        udid == other.udid
            && name == other.name
            && lastBootedAt == other.lastBootedAt
            && state == other.state
            && simulatorPlatform == other.simulatorPlatform
            && osVersion == other.osVersion
            && url == other.url
    }

    /// Whether `other` also holds the same apps and app groups, so replacing one with the other
    /// would change nothing anybody can see. Order is ignored, which directory enumeration does not
    /// guarantee.
    func hasSameContents(as other: Device) -> Bool {
        hasSameMetadata(as: other)
            && Set(apps.map(AppContents.init)) == Set(other.apps.map(AppContents.init))
            && Set(appGroups.map(AppGroupContents.init)) == Set(other.appGroups.map(AppGroupContents.init))
    }
}

/// Everything discovery reads about an app, comparable.
private struct AppContents: Hashable {
    let displayName: String
    let bundleIdentifier: String
    let appDocumentsFolderURL: URL?
    let appPackageURL: URL?
    let userDefaultsDomains: [String]
    let contentModifiedAt: Date?
    let bundleModifiedAt: Date?
    let shortVersion: String?
    let buildVersion: String?
    let isTestRunner: Bool
    let applicationGroupIdentifiers: Set<String>?

    init(app: any SimulatorApp) {
        displayName = app.displayName
        bundleIdentifier = app.bundleIdentifier
        appDocumentsFolderURL = app.appDocumentsFolderURL
        appPackageURL = app.appPackageURL
        userDefaultsDomains = app.userDefaultsDomains
        contentModifiedAt = app.contentModifiedAt
        bundleModifiedAt = app.bundleModifiedAt
        shortVersion = app.shortVersion
        buildVersion = app.buildVersion
        isTestRunner = app.isTestRunner
        applicationGroupIdentifiers = app.applicationGroupIdentifiers
    }
}

private struct AppGroupContents: Hashable {
    let identifier: String
    let uuid: String
    let userDefaultsDomains: [String]
    let url: URL?

    init(appGroup: AppGroup) {
        identifier = appGroup.identifier
        uuid = appGroup.uuid
        userDefaultsDomains = appGroup.userDefaultsDomains
        url = appGroup.url
    }
}

extension Device: Identifiable {
    public var id: String {
        udid
    }
}

/// Devices are populated during discovery before they are shared; once published
/// they are only mutated on the main queue.
extension Device: @unchecked Sendable {}
