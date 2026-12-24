import Foundation

/// Why a cleanup service refused to delete something from an earlier scan.
///
/// The messages follow the candidate's name in the menu ("iPhone 16: …"), so they do not repeat it.
public enum CleanupDeletionError: LocalizedError, Equatable {
    /// The recheck right before the deletion did not find the candidate any more.
    case noLongerQualifies
    /// Deleting a runtime would now take it away from more simulators than the scan reported.
    case affectsMoreSimulators
    /// Deleting a runtime would now shut down more running simulators than the scan reported.
    case shutsDownMoreSimulators

    public var errorDescription: String? {
        switch self {
        case .noLongerQualifies:
            "Not deleted, because it no longer needs cleaning up. The list was out of date."
        case .affectsMoreSimulators:
            "Not deleted, because more simulators use it now than when the list was made."
        case .shutsDownMoreSimulators:
            "Not deleted, because more of its simulators are running now than when the list was made."
        }
    }
}
