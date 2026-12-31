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
        for setting in ["SUAllowsAutomaticUpdates", "SUAllowsPackageUpdates", "SUSendProfileInfo"] {
            #expect(info[setting] as? Bool == false)
        }
    }

    @Test func testLaunchDoesNotContactGitHubOrWriteUpdatePreferences() {
        let updates = SoftwareUpdates(sessions: Monitor.shared.sessions)
        let original = UserDefaults.standard.object(forKey: "SUEnableAutomaticChecks") as? Bool
        updates.start()
        updates.start()
        updates.setAutomatic(original != true)
        updates.checkNow()
        #expect(!updates.ready && !updates.canCheckNow)
        #expect(updates.lastCheck == nil && updates.availableVersion == nil)
        #expect(UserDefaults.standard.object(forKey: "SUEnableAutomaticChecks") as? Bool == original)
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
