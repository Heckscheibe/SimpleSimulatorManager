import Foundation

public enum SimulatorPaths {
    public static let devicePlistName = "device.plist"
    public static let dataFolderName = "data"
    public static let appDataApplicationsPath = "Containers/Data/Application"
    public static let appBundleApplicationsPath = "Containers/Bundle/Application"
    public static let appGroupsPath = "data/Containers/Shared/AppGroup"
    public static let userDefaultsPath = "Library/Preferences"

    /// Container subtrees that hold regenerable data. Snapshots leave them out by default: both
    /// are rebuilt by the app on demand and are frequently the bulk of a container's size.
    static let cachesPath = "Library/Caches"
    static let temporaryPath = "tmp"

    static let applicationSupportFolderName = "SimulatorManager"
    static let snapshotsFolderName = "Snapshots"

    public static func coreSimulatorDevicesDirectoryURL(fileManager: FileManager = .default) -> URL? {
        fileManager
            .urls(for: .libraryDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("Developer", isDirectory: true)
            .appendingPathComponent("CoreSimulator", isDirectory: true)
            .appendingPathComponent("Devices", isDirectory: true)
    }

    /// Where app container snapshots are kept.
    ///
    /// Deliberately outside the simulator: a snapshot has to outlive the app being uninstalled and
    /// the device being erased, which is much of the point of taking one.
    static func snapshotsRootURL(fileManager: FileManager = .default) -> URL? {
        fileManager
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent(applicationSupportFolderName, isDirectory: true)
            .appendingPathComponent(snapshotsFolderName, isDirectory: true)
    }

    /// Whether `name` names exactly one entry inside a directory, so appending it to that
    /// directory's URL cannot climb out of it or reach further down.
    ///
    /// Every externally supplied value that becomes a path component — a bundle identifier, a UDID,
    /// a snapshot manifest's payload directory name — goes through this one check. Anything that
    /// fails it is refused rather than sanitised: a sanitised name no longer names what it did.
    public static func isSinglePathComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
    }

    public static func formattedOSVersion(from runtimeIdentifier: String) -> String {
        guard let lastComponent = runtimeIdentifier.split(separator: ".").last else {
            return runtimeIdentifier
        }

        let parts = lastComponent.split(separator: "-")
        guard let platform = parts.first else {
            return String(lastComponent)
        }

        let version = parts.dropFirst().joined(separator: ".")
        let platformName = platformName(forRuntimePlatform: String(platform))

        return version.isEmpty ? platformName : "\(platformName) \(version)"
    }

    /// Runtime identifiers still use the codename for visionOS; every other platform goes by its name.
    static func platformName(forRuntimePlatform platform: String) -> String {
        platform == "xrOS" ? "visionOS" : platform
    }
}
