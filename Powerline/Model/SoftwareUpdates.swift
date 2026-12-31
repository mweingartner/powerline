import AppKit
import Combine
import Observation
import Sparkle

/// A single Sparkle session serves the app menu, battery menu and Settings.
@MainActor @Observable final class SoftwareUpdates: NSObject, @MainActor SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate {
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var subscriptions = Set<AnyCancellable>()
    private let sessions: SessionLibrary
    private(set) var automatic = false
    private(set) var lastCheck: Date?
    private(set) var availableVersion: String?
    private(set) var startupError: String?
    private(set) var ready = false
    private var canCheck = false

    init(sessions: SessionLibrary) {
        self.sessions = sessions
    }

    var canCheckNow: Bool { ready && canCheck && !sessionActive }
    var actionTitle: String {
        if let availableVersion { return "Update to \(availableVersion)…" }
        return "Check for Updates…"
    }

    var sessionActive: Bool {
        sessions.recording || sessions.stopping || sessions.exporting != nil
    }

    func start() {
        guard controller == nil, !BatteryMenu.testing else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        let updater = controller.updater
        do {
            try updater.start()
        } catch {
            startupError = error.localizedDescription
            return
        }
        self.controller = controller
        ready = true
        updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] in self?.canCheck = $0 }.store(in: &subscriptions)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .sink { [weak self] in self?.automatic = $0 }.store(in: &subscriptions)
        updater.publisher(for: \.lastUpdateCheckDate)
            .sink { [weak self] in self?.lastCheck = $0 }.store(in: &subscriptions)
    }

    func setAutomatic(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func checkNow() {
        guard canCheckNow else { return }
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }

    // Keep a scheduled offer accessible without bringing a window to the front
    // while the app is in the menu bar or a recording is underway.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        !sessionActive && NSApp.activationPolicy() == .regular
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        availableVersion = update.displayVersionString
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
    }

    // A recording or export may have started after the update dialog opened.
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        guard sessionActive else { return true }
        let alert = NSAlert()
        alert.messageText = "Finish your recording or export first"
        alert.informativeText = "Powerline will stay open. Choose Check for Updates again when the session is finished."
        alert.runModal()
        return false
    }
}
