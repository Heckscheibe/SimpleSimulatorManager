import Foundation

/// An executable standing in for `xcrun`: it answers the `simctl` listings from files a test writes
/// and records every other command instead of running it, so the real cleanup services can be driven
/// through a deletion without touching a simulator.
struct FakeSimctl {
    private let directoryURL: URL

    var launcherPath: String {
        directoryURL.appendingPathComponent("xcrun").path
    }

    init() throws {
        directoryURL = FileManager.default
            .temporaryDirectory
            .appendingPathComponent("fake-simctl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        // The first argument is always `simctl`. A listing whose file is missing fails, like a
        // `simctl` that cannot reach CoreSimulatorService.
        let script = """
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        shift
        case "$1 $2" in
            "list devices") exec cat devices.json ;;
            "list runtimes") exec cat runtimes.json ;;
            "runtime list") exec cat images.json ;;
            *)
                echo "$*" >> commands.log
                [ -f refused.txt ] && echo "$*" | grep -qFf refused.txt && echo "refused" >&2 && exit 64
                exit 0
                ;;
        esac
        """
        try Data(script.utf8).write(to: URL(fileURLWithPath: launcherPath))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherPath)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directoryURL)
    }

    /// The commands other than listings that were asked for, without the leading `simctl`.
    var recordedCommands: [String] {
        let log = try? String(contentsOf: directoryURL.appendingPathComponent("commands.log"), encoding: .utf8)
        return log?.split(separator: "\n").map(String.init) ?? []
    }

    /// `simctl list devices --json`, with devices keyed by runtime identifier.
    func setDevices(_ devices: [String: [[String: Any]]]) throws {
        try write(["devices": devices], to: "devices.json")
    }

    /// `simctl list runtimes --json`, with every runtime given as available.
    func setAvailableRuntimes(_ identifiers: [String]) throws {
        try write(["runtimes": identifiers.map { ["identifier": $0, "isAvailable": true] }], to: "runtimes.json")
    }

    /// `simctl runtime list -j`, with images keyed by their identifier.
    func setRuntimeImages(_ images: [String: [String: Any]]) throws {
        try write(images, to: "images.json")
    }

    /// Makes every command containing `text` fail from now on. It is still recorded.
    func refuseCommands(containing text: String) throws {
        try Data("\(text)\n".utf8).write(to: directoryURL.appendingPathComponent("refused.txt"))
    }

    /// Makes `simctl list devices` fail from now on.
    func breakDeviceListing() throws {
        try FileManager.default.removeItem(at: directoryURL.appendingPathComponent("devices.json"))
    }

    private func write(_ object: Any, to fileName: String) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: directoryURL.appendingPathComponent(fileName))
    }
}
