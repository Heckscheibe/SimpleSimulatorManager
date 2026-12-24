import Foundation
@testable import SimulatorCore
@testable import SimulatorManager
import Testing

@Suite("ResetSimulatorsViewModel Tests")
@MainActor
struct ResetSimulatorsViewModelTests {
    private let deviceManager = MockDeviceManager()
    private let resetService = MockSimulatorDeviceActionService()
    private let errorReporter = MockUserFacingErrorReporter()

    @Test("A failed reset tells the user why, once the devices were reloaded")
    func failureIsReported() async {
        await resetService.setError(NSError(domain: "simctl", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to erase"]))
        let viewModel = makeViewModel()

        viewModel.resetAllSimulators()
        #expect(viewModel.isResettingSimulators)
        await waitUntil { errorReporter.didReport }

        #expect(errorReporter.reports.count == 1)
        #expect(errorReporter.reports.first?.title == "Could Not Reset All Simulators")
        #expect(errorReporter.reports.first?.message == "Unable to erase")
        #expect(deviceManager.resetAndLoadDevicesCalled)
        #expect(!viewModel.isResettingSimulators)
    }

    @Test("A successful reset reloads the devices and reports nothing")
    func successIsNotReported() async {
        let viewModel = makeViewModel()

        viewModel.resetAllSimulators()
        await waitUntil { !viewModel.isResettingSimulators }

        #expect(!viewModel.isResettingSimulators)
        #expect(deviceManager.resetAndLoadDevicesCalled)
        #expect(!errorReporter.didReport)
    }

    private func makeViewModel() -> ResetSimulatorsViewModel {
        ResetSimulatorsViewModel(deviceManager: deviceManager,
                                 simulatorResetService: resetService,
                                 errorReporter: errorReporter)
    }
}
