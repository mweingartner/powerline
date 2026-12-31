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
    private var downloadsEnabled = false
    private var deferredCheck = false
    private var stagedInstall: (() -> Void)?
    var installAutomatically: Bool { automatic && downloadsEnabled }
    var hasStagedInstall: Bool { stagedInstall != nil }
    var hasUpdate: Bool { hasStagedInstall || availableVersion != nil }
    private(set) var lastCheck: Date?
    private(set) var availableVersion: String?
    private(set) var startupError: String?
    private(set) var ready = false
    private var canCheck = false

    init(sessions: SessionLibrary) {
        self.sessions = sessions
    }

    var canCheckNow: Bool { ready && (canCheck || hasStagedInstall) && !sessionActive && !sessions.restartingForUpdate }
    var actionTitle: String {
        if hasStagedInstall { return "Install and Relaunch" }
        if let availableVersion { return "Update to \(availableVersion)…" }
        return "Check for Updates…"
    }

    var sessionActive: Bool {
        sessions.hasSessionWork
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
        updater.publisher(for: \.automaticallyDownloadsUpdates)
            .sink { [weak self] in self?.downloadsEnabled = $0 }.store(in: &subscriptions)
        updater.publisher(for: \.lastUpdateCheckDate)
            .sink { [weak self] in self?.lastCheck = $0 }.store(in: &subscriptions)
    }

    func setAutomatic(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
        if installAutomatically { installAndRelaunch() }
    }

    func setInstallAutomatically(_ enabled: Bool) {
        guard automatic else { return }
        controller?.updater.automaticallyDownloadsUpdates = enabled
        if installAutomatically { installAndRelaunch() }
    }

    func checkNow() {
        guard canCheckNow else { return }
        if hasStagedInstall {
            installAndRelaunch()
            return
        }
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }

    // A session can begin before the scheduled check or while fetching the feed.
    private func deferIfBusy(_ check: SPUUpdateCheck) throws {
        guard check == .updatesInBackground, sessionActive else { return }
        deferredCheck = true
        throw CocoaError(.userCancelled)
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        try deferIfBusy(updateCheck)
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        try deferIfBusy(updateCheck)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        sessions.cancelUpdateRestart()
        stagedInstall = nil
        guard deferredCheck else { return }
        deferredCheck = false
        sessions.whenIdle { [weak self] in
            guard let self, automatic else { return }
            controller?.updater.checkForUpdatesInBackground()
        }
    }

    // Sparkle normally waits for the next quit. A menu bar app can stay open
    // indefinitely, so request a silent relaunch at the first safe opportunity.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        guard installAutomatically else { return false }
        stagedInstall = install
        sessions.whenIdle { [weak self] in
            guard let self, installAutomatically else { return }
            installAndRelaunch()
        }
        return true
    }

    private func installAndRelaunch() {
        guard let install = stagedInstall, sessions.beginUpdateRestart() else { return }
        stagedInstall = nil
        install()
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
        if sessions.beginUpdateRestart() { return true }
        let alert = NSAlert()
        alert.messageText = "Finish your recording or export first"
        alert.informativeText = "Powerline will stay open. Choose Check for Updates again when the session is finished."
        alert.runModal()
        return false
    }
}
