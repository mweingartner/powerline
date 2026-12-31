import Foundation
import ServiceManagement
import Testing
@testable import Powerline

@MainActor struct LoginPreferenceTests {
    private final class Item: LoginItem {
        var status = SMAppService.Status.notRegistered
        var requests: [Bool] = []
        var needsApproval = false
        var failure = false
        var ignore = false

        func setRegistered(_ enabled: Bool) throws {
            requests.append(enabled)
            if failure { throw CocoaError(.fileWriteNoPermission) }
            if !ignore { status = enabled ? (needsApproval ? .requiresApproval : .enabled) : .notRegistered }
        }
    }

    private final class VisibilityStore: BatteryVisibilityStore {
        var visibility: BatteryVisibility = .system
        func read() -> BatteryVisibility? { visibility }
        func write(_ visibility: BatteryVisibility) -> Bool {
            self.visibility = visibility
            return true
        }
    }

    private func withMenu(_ item: Item, _ test: (BatteryMenu, VisibilityStore, UserDefaults) -> Void) {
        let name = "PowerlineLoginTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "showMenu")
        let store = VisibilityStore()
        let menu = BatteryMenu(defaults: defaults, store: store, login: LoginPreference(item: item))
        test(menu, store, defaults)
        menu.willQuit()
    }

    @Test func offByDefaultAndReflectsSystemChanges() {
        let item = Item()
        let login = LoginPreference(item: item)
        #expect(!login.enabled && item.requests.isEmpty)
        login.setEnabled(true)
        login.setEnabled(true)
        #expect(login.enabled && item.requests == [true])
        item.status = .notRegistered
        login.refresh()
        #expect(!login.enabled && item.requests == [true])
        item.status = .enabled
        login.refresh()
        #expect(login.enabled)
        login.setEnabled(false)
        #expect(!login.enabled && item.requests == [true, false])
    }

    @Test func approvalAndCancellation() {
        let item = Item()
        item.needsApproval = true
        let login = LoginPreference(item: item)
        login.setEnabled(true)
        #expect(login.needsApproval && !login.enabled)
        login.setEnabled(false)
        #expect(!login.needsApproval && !login.enabled)
        login.setEnabled(true)
        item.status = .enabled
        login.refresh()
        #expect(!login.needsApproval && login.enabled)
    }

    @Test func failedChangesLeaveMacInControl() {
        let item = Item()
        let login = LoginPreference(item: item)
        item.failure = true
        login.setEnabled(true)
        #expect(login.issue != nil && !login.enabled)
        item.failure = false
        item.ignore = true
        login.setEnabled(true)
        #expect(login.issue != nil && !login.enabled)
        item.ignore = false
        login.setEnabled(true)
        #expect(login.issue == nil && login.enabled)
        item.failure = true
        login.setEnabled(false)
        #expect(login.issue != nil && login.enabled)
        item.status = .notFound
        login.refresh()
        #expect(!login.enabled)
        item.failure = false
        login.setEnabled(true)
        #expect(login.enabled && login.issue == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func replacementAndLoginAreIndependent(login: Bool, replacement: Bool) {
        let item = Item()
        withMenu(item) { menu, store, defaults in
            menu.login.setEnabled(login)
            #expect(!menu.inserted && !menu.hidesDock)
            menu.setReplacement(replacement)
            #expect(menu.login.enabled == login)
            #expect(menu.inserted == replacement)
            #expect(menu.hidesDock == replacement)
            #expect(item.requests == (login ? [true] : []))
            menu.willQuit()
            #expect(store.visibility == .system)
            let reopened = BatteryMenu(defaults: defaults, store: store, login: LoginPreference(item: item))
            #expect(reopened.login.enabled == login)
            #expect(reopened.replacing == replacement)
            item.status = login ? .notRegistered : .enabled
            reopened.login.refresh()
            #expect(reopened.replacing == replacement)
            #expect(reopened.hidesDock == replacement)
            reopened.willQuit()
        }
    }

    @Test func dashboardAndSettingsRestoreAppAccess() {
        let item = Item()
        withMenu(item) { menu, store, _ in
            menu.dashboardOpen = true
            menu.setReplacement(true)
            #expect(menu.inserted && !menu.hidesDock)
            menu.settingsOpen = true
            menu.dashboardOpen = false
            #expect(!menu.hidesDock)
            menu.settingsOpen = false
            #expect(menu.hidesDock && menu.inserted)
            menu.dashboardOpen = true
            #expect(!menu.hidesDock && menu.inserted)
            menu.dashboardOpen = false
            store.visibility = .shown
            menu.checkForChanges()
            #expect(!menu.replacing && !menu.hidesDock && !menu.inserted)
            #expect(item.requests.isEmpty)
        }
    }

    @Test func retiringMenuOnlyDoesNotHideSystemBattery() {
        let item = Item()
        withMenu(item) { _, store, defaults in
            defaults.set(true, forKey: "menuBarOnly")
            let next = BatteryMenu(defaults: defaults, store: store, login: LoginPreference(item: item))
            #expect(!next.hidesDock && next.inserted && !next.replacing)
            #expect(defaults.object(forKey: "menuBarOnly") == nil)
            #expect(store.visibility == .system && item.requests.isEmpty)
        }
    }

    @Test func loginApprovalAndErrorsLeaveBatteryMenuAlone() {
        let item = Item()
        withMenu(item) { menu, store, _ in
            menu.setReplacement(true)
            item.failure = true
            menu.login.setEnabled(true)
            #expect(menu.login.issue != nil && menu.replacing)
            item.failure = false
            item.needsApproval = true
            menu.login.setEnabled(true)
            #expect(menu.login.needsApproval && store.visibility == .hidden)
            menu.setReplacement(false)
            item.status = .enabled
            menu.login.refresh()
            #expect(menu.login.enabled && !menu.replacing && !menu.hidesDock)
        }
    }
}
