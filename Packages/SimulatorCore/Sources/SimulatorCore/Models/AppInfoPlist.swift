//
//  AppInfoPlist.swift
//  SimulatorManager
//
//  Created by Nicolas Hiller on 18.10.23.
//

import Foundation

/// The platforms whose apps are discovered. `xrsimulator` is left out on purpose: visionOS stores app
/// containers differently, so its apps are not supported.
enum AppTargetPlatform: String, Decodable, Sendable {
    case iphonesimulator
    case watchsimulator
    case appletvsimulator
}

struct AppInfoPlist: DecodableURLContainer, Sendable {
    static let infoPlistFileName = "Info.plist"
    
    enum CodingKeys: String, CodingKey {
        case cfBundleDisplayName = "CFBundleDisplayName"
        case cfBundleName = "CFBundleName"
        case cfBundleIdentifier = "CFBundleIdentifier"
        case cfBundleExecutable = "CFBundleExecutable"
        case cfBundleShortVersionString = "CFBundleShortVersionString"
        case cfBundleVersion = "CFBundleVersion"
        case platform = "DTPlatformName"
        case wkCompanionAppBundleIdentifier = "WKCompanionAppBundleIdentifier"
        case sceneManifest = "UIApplicationSceneManifest"
    }
    
    /// The name to show: the display name, the bundle name, or the `.app` folder's name when the
    /// bundle carries neither.
    var displayName: String {
        cfBundleDisplayName ?? cfBundleName ?? url?.deletingPathExtension().lastPathComponent ?? cfBundleIdentifier
    }
    
    let cfBundleDisplayName: String?
    let cfBundleName: String?
    let cfBundleIdentifier: String
    /// The main executable's file name, which is where a simulator build keeps its entitlements.
    let cfBundleExecutable: String?
    /// The marketing and build versions, as the bundle recorded them. Snapshots put both in their
    /// manifest so a restore can warn when the installed app is no longer the one captured.
    let cfBundleShortVersionString: String?
    let cfBundleVersion: String?
    /// Xcode always writes this key, but a bundle put together by another build tool may not, and
    /// simulators run those too. Such an app counts as an iOS app.
    let platform: AppTargetPlatform
    let wkCompanionAppBundleIdentifier: String?
    let sceneManifest: SceneManifest?

    var isTestRunner: Bool {
        TestRunnerApp.isRunner(bundleIdentifier: cfBundleIdentifier,
                               sceneDelegateClassName: sceneManifest?.delegateClassName)
    }
    
    // not decoded attributes
    var hasCompanionWatchApp = false
    var url: URL?

    /// The bundle's main executable, `nil` when the bundle names none or names something that is
    /// not a file directly inside it.
    var executableURL: URL? {
        guard let url, let cfBundleExecutable, !cfBundleExecutable.isEmpty,
              !cfBundleExecutable.contains("/"), cfBundleExecutable != "..", cfBundleExecutable != "." else {
            return nil
        }

        return url.appendingPathComponent(cfBundleExecutable)
    }

    /// Decoded by hand only for the two version keys: both are strings by convention, but a build
    /// that wrote either as a number would fail the synthesised decode and drop the app from
    /// discovery entirely. A version this app cannot read is worth losing; the app is not.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        cfBundleDisplayName = try container.decodeIfPresent(String.self, forKey: .cfBundleDisplayName)
        cfBundleName = try container.decodeIfPresent(String.self, forKey: .cfBundleName)
        cfBundleIdentifier = try container.decode(String.self, forKey: .cfBundleIdentifier)
        cfBundleExecutable = try? container.decodeIfPresent(String.self, forKey: .cfBundleExecutable)
        // Missing is tolerated, unknown is not: an unknown platform still fails the decode, which
        // keeps apps of unsupported platforms out of the list.
        platform = try container.decodeIfPresent(AppTargetPlatform.self, forKey: .platform) ?? .iphonesimulator
        wkCompanionAppBundleIdentifier = try container.decodeIfPresent(String.self, forKey: .wkCompanionAppBundleIdentifier)
        cfBundleShortVersionString = Self.decodeVersion(from: container, forKey: .cfBundleShortVersionString)
        cfBundleVersion = Self.decodeVersion(from: container, forKey: .cfBundleVersion)
        // `SceneManifest` never throws, so a manifest of any shape leaves the app discoverable.
        sceneManifest = try container.decodeIfPresent(SceneManifest.self, forKey: .sceneManifest)
    }

    private static func decodeVersion(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> String? {
        if let string = try? container.decodeIfPresent(String.self, forKey: key) {
            return string
        }
        if let number = try? container.decodeIfPresent(Int.self, forKey: key) {
            return String(number)
        }
        if let number = try? container.decodeIfPresent(Double.self, forKey: key) {
            return String(number)
        }

        return nil
    }
}

/// The one value of `UIApplicationSceneManifest` that is read: the application scene's delegate
/// class, three levels down.
///
/// Decoding never throws. A throw here would fail the whole `AppInfoPlist`, and
/// `AppDiscoveryService.loadAppInfoPlists` answers that by dropping the app from the list, so a
/// manifest of an unexpected shape would hide a real app. Most apps have no manifest at all.
struct SceneManifest: Decodable, Sendable {
    let delegateClassName: String?

    private enum CodingKeys: String, CodingKey {
        case configurations = "UISceneConfigurations"
    }

    private enum RoleKeys: String, CodingKey {
        case windowApplication = "UIWindowSceneSessionRoleApplication"
    }

    private struct Configuration: Decodable {
        let delegateClassName: String?

        private enum CodingKeys: String, CodingKey {
            case delegateClassName = "UISceneDelegateClassName"
        }

        init(from decoder: Decoder) {
            delegateClassName = try? decoder.container(keyedBy: CodingKeys.self)
                .decodeIfPresent(String.self, forKey: .delegateClassName)
        }
    }

    init(from decoder: Decoder) {
        let configurations = try? decoder.container(keyedBy: CodingKeys.self)
            .nestedContainer(keyedBy: RoleKeys.self, forKey: .configurations)
            .decodeIfPresent([Configuration].self, forKey: .windowApplication)

        delegateClassName = configurations?.compactMap(\.delegateClassName).first
    }
}
