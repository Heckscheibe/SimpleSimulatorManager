import Foundation
import Testing
@testable import SimulatorCore

/// A folder that cannot be read must stop a snapshot, not be left out of it: restoring a snapshot
/// that only looks complete deletes what the folder held.
@Suite("Snapshots of containers with an unreadable folder")
struct SnapshotUnreadableDirectoryTests {
    private static let lockedPath = "Documents/locked"

    @Test("Capturing fails and leaves no snapshot behind")
    func captureFails() async throws {
        try await withEnvironment { environment in
            try environment.lock()

            await #expect(throws: CocoaError.self) {
                try await environment.service.captureSnapshot(of: environment.target, label: "Baseline", includeCaches: false)
            }
            #expect(await environment.service.allSnapshots().isEmpty)
        }
    }

    @Test("Restoring fails before anything in the container is changed")
    func restoreLeavesContainerAlone() async throws {
        try await withEnvironment { environment in
            let snapshot = try await environment.service.captureSnapshot(of: environment.target,
                                                                         label: "Baseline",
                                                                         includeCaches: false)
            try environment.container.write("edited", at: "Documents/note.txt")
            try environment.lock()
            let plan = try await environment.service.prepareRestore(of: snapshot, to: environment.target)

            await #expect(throws: CocoaError.self) {
                try await environment.service.restore(plan)
            }

            try environment.unlock()
            #expect(environment.container.contents(at: "Documents/note.txt") == "edited")
            #expect(environment.container.contents(at: "\(Self.lockedPath)/data.txt") == "precious")
        }
    }

    @Test("Comparing fails instead of reporting the folder's files as removed")
    func diffFails() async throws {
        try await withEnvironment { environment in
            let snapshot = try await environment.service.captureSnapshot(of: environment.target,
                                                                         label: "Baseline",
                                                                         includeCaches: false)
            try environment.lock()

            await #expect(throws: CocoaError.self) {
                try await environment.service.diff(snapshot, againstLiveContainersOf: environment.target)
            }
        }
    }

    @Test("A folder that vanishes during the walk is still tolerated")
    func vanishedDirectoryIsSkipped() throws {
        let environment = try SnapshotTestEnvironment()
        defer { environment.remove() }
        try environment.container.write("gone soon", at: "Documents/vanishing/data.txt")
        var visited: [String] = []

        // The folder is reported before it is descended into, so removing it here is what a
        // simulator clearing a folder at the wrong moment looks like.
        try SnapshotContainerFiles.enumerateContainer(at: environment.container.url,
                                                      scope: .everything(includeCaches: false)) { url, relativePath, _ in
            visited.append(relativePath)
            if relativePath == "Documents/vanishing" {
                try FileManager.default.removeItem(at: url)
            }
        }

        #expect(visited.contains("Documents/vanishing"))
        #expect(!visited.contains("Documents/vanishing/data.txt"))
        #expect(visited.contains("Library/Application Support/state.bin"))
    }

    private func withEnvironment(_ body: (SnapshotTestEnvironment) async throws -> Void) async throws {
        let environment = try SnapshotTestEnvironment()
        try environment.container.write("precious", at: "\(Self.lockedPath)/data.txt")

        defer {
            try? environment.unlock()
            environment.remove()
        }

        try await body(environment)
    }
}

private extension SnapshotTestEnvironment {
    private var lockedURL: URL {
        container.url.appendingPathComponent("Documents/locked")
    }

    func lock() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedURL.path)
    }

    func unlock() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedURL.path)
    }
}
