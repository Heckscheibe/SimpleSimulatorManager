import AppKit
import Carbon.HIToolbox
@testable import SimulatorManager
import SwiftUI
import Testing

/// Drives the real control in a window, because losing the keyboard is something only AppKit reports.
@Suite("Shortcut recorder focus")
@MainActor
struct ShortcutRecorderFocusTests {
    @Test("Closing the window while recording ends the recording and keeps the shortcut")
    func closingTheWindow() async throws {
        let recorder = Recorder()
        defer { recorder.tearDown() }

        try await recorder.startRecording()
        recorder.window.close()

        #expect(!recorder.viewModel.isRecording)
        #expect(recorder.viewModel.shortcut == .default)
    }

    @Test("Another window becoming the key one ends the recording")
    func losingKeyStatus() async throws {
        let recorder = Recorder()
        defer { recorder.tearDown() }

        try await recorder.startRecording()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: recorder.window)

        #expect(!recorder.viewModel.isRecording)
    }

    @Test("Another control taking the keyboard ends the recording")
    func losingFirstResponder() async throws {
        let recorder = Recorder()
        defer { recorder.tearDown() }

        try await recorder.startRecording()
        recorder.window.makeFirstResponder(nil)

        #expect(!recorder.viewModel.isRecording)
    }

    @Test("Holding modifiers and then a key still records the combination")
    func recordsACombination() async throws {
        let recorder = Recorder()
        defer { recorder.tearDown() }

        try await recorder.startRecording()
        try recorder.send(.flagsChanged, keyCode: kVK_Command)
        await drainMainQueue(turns: 10)
        try #require(recorder.viewModel.isRecording)
        try recorder.send(.keyDown, keyCode: kVK_ANSI_K)

        #expect(!recorder.viewModel.isRecording)
        #expect(recorder.viewModel.shortcut?.keyCode == UInt16(kVK_ANSI_K))
    }
}

@MainActor
private final class Recorder {
    let viewModel: ShortcutRecorderViewModel
    let window: NSWindow
    private let suiteName = "ShortcutRecorderFocusTests.\(UUID().uuidString)"

    init() {
        viewModel = ShortcutRecorderViewModel(settings: Settings(userDefaults: UserDefaults(suiteName: suiteName)))
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100),
                          styleMask: [.titled, .closable],
                          backing: .buffered,
                          defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ShortcutRecorderView(viewModel: viewModel))
    }

    /// Returns once the capture view has the keyboard.
    ///
    /// The window never goes on screen, and its layout is forced: SwiftUI adds the capture view when it
    /// next updates, and it does not update a window that others cover while the Mac is in use.
    func startRecording() async throws {
        let idleResponder = window.firstResponder
        viewModel.startRecording()
        await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()

            return window.firstResponder !== idleResponder
        }
        try #require(window.firstResponder !== idleResponder)
        try #require(viewModel.isRecording)
    }

    func send(_ type: NSEvent.EventType, keyCode: Int) throws {
        let event = try #require(NSEvent.keyEvent(with: type,
                                                  location: .zero,
                                                  modifierFlags: [.command, .option],
                                                  timestamp: 0,
                                                  windowNumber: window.windowNumber,
                                                  context: nil,
                                                  characters: type == .keyDown ? "k" : "",
                                                  charactersIgnoringModifiers: type == .keyDown ? "k" : "",
                                                  isARepeat: false,
                                                  keyCode: UInt16(keyCode)))
        if type == .keyDown {
            window.firstResponder?.keyDown(with: event)
        } else {
            window.firstResponder?.flagsChanged(with: event)
        }
    }

    func tearDown() {
        window.close()
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }
}
