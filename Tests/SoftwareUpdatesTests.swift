import Foundation
import Testing
@testable import Powerline

@MainActor struct SoftwareUpdatesTests {
    @Test func productionFeedAndVerificationPolicy() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(info["SUFeedURL"] as? String == "https://github.com/mweingartner/powerline/releases/latest/download/appcast.xml")
        let key = try #require(info["SUPublicEDKey"] as? String)
        #expect(Data(base64Encoded: key)?.count == 32)
        for setting in ["SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction", "SUEnableAutomaticChecks"] {
            #expect(info[setting] as? Bool == true)
        }
        #expect(info["SUScheduledCheckInterval"] as? Int == 86_400)
        #expect(info["SUAllowsAutomaticUpdates"] == nil)
        for setting in ["SUAutomaticallyUpdate", "SUAllowsPackageUpdates", "SUSendProfileInfo"] {
            #expect(info[setting] as? Bool == false)
        }
    }

    @Test func testLaunchDoesNotContactGitHubOrWriteUpdatePreferences() {
        let updates = SoftwareUpdates(sessions: Monitor.shared.sessions)
        let original = UserDefaults.standard.object(forKey: "SUEnableAutomaticChecks") as? Bool
        let install = UserDefaults.standard.object(forKey: "SUAutomaticallyUpdate") as? Bool
        updates.start()
        updates.start()
        updates.setAutomatic(original != true)
        updates.setInstallAutomatically(install != true)
        updates.checkNow()
        #expect(!updates.ready && !updates.canCheckNow)
        #expect(updates.lastCheck == nil && updates.availableVersion == nil)
        #expect(UserDefaults.standard.object(forKey: "SUEnableAutomaticChecks") as? Bool == original)
        #expect(UserDefaults.standard.object(forKey: "SUAutomaticallyUpdate") as? Bool == install)
        #expect(!updates.installAutomatically)
    }

    @Test func sparkleHasBackgroundCheckAndInstallHooks() {
        let updates = SoftwareUpdates(sessions: Monitor.shared.sessions)
        for selector in ["updater:mayPerformUpdateCheck:error:", "updater:shouldProceedWithUpdate:updateCheck:error:",
                         "updater:willInstallUpdateOnQuit:immediateInstallationBlock:", "updaterShouldRelaunchApplication:",
                         "updater:didFinishUpdateCycleForUpdateCheck:error:"] {
            #expect(updates.responds(to: NSSelectorFromString(selector)))
        }
    }

    @Test func queuedInstallWaitsForRecordingAndRunsOnce() async throws {
        let files = SessionFiles(root: .temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.root) }
        let library = SessionLibrary(files: files)
        var restarts = 0
        library.begin(profile: Profile())
        library.whenIdle { restarts += 1 }
        #expect(!library.beginUpdateRestart())
        library.stop()
        #expect(!library.beginUpdateRestart())
        #expect(restarts == 0)
        await library.finishForQuit()
        for _ in 0..<100 where restarts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(restarts == 1)
        library.begin(profile: Profile())
        await library.finishForQuit()
        await Task.yield()
        #expect(restarts == 1)
    }

    @Test func queuedInstallWaitsForMovieAndLocksOutNewWorkDuringRelaunch() async throws {
        let files = SessionFiles(root: .temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.root) }
        let library = SessionLibrary(files: files)
        library.begin(profile: Profile())
        await library.finishForQuit()
        let movie = try #require(library.selected)
        let url = files.root.appending(path: "export.mov")
        library.export(movie, to: url, fahrenheit: false)
        #expect(!library.beginUpdateRestart())
        library.whenIdle { _ = library.beginUpdateRestart() }
        #expect(!library.restartingForUpdate)
        for _ in 0..<500 where !library.restartingForUpdate { try await Task.sleep(for: .milliseconds(10)) }
        #expect(library.exported == url)
        #expect(library.restartingForUpdate && !library.canExport)
        library.begin(profile: Profile())
        library.export(movie, to: url, fahrenheit: false)
        #expect(!library.recording && library.exporting == nil)
        library.cancelUpdateRestart()
        #expect(library.canExport && !library.busy)
    }

    @Test func activeWorkPreventsRestartUntilFinished() async throws {
        let files = SessionFiles(root: .temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.root) }
        let library = SessionLibrary(files: files)
        let updates = SoftwareUpdates(sessions: library)
        #expect(!updates.sessionActive)
        library.begin(profile: Profile())
        #expect(updates.sessionActive)
        library.stop()
        #expect(updates.sessionActive)
        await library.finishForQuit()
        #expect(!updates.sessionActive)
        let session = try #require(library.selected)
        library.export(session, to: files.root.appending(path: "movie.mov"), fahrenheit: false)
        #expect(updates.sessionActive)
        await library.finishForQuit()
        #expect(!updates.sessionActive)
    }
}
