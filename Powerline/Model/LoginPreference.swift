import AppKit
import Observation
import ServiceManagement

@MainActor protocol LoginItem {
    var status: SMAppService.Status { get }
    func setRegistered(_ enabled: Bool) throws
}

private struct MainAppLoginItem: LoginItem {
    var status: SMAppService.Status { SMAppService.mainApp.status }

    func setRegistered(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }
}

@MainActor @Observable final class LoginPreference {
    // Service Management is the source of truth. In particular, don't
    // automatically register again if someone disables the item in Settings.
    private let item: any LoginItem
    private(set) var status: SMAppService.Status
    private(set) var issue: String?
    var enabled: Bool { status == .enabled }
    var needsApproval: Bool { status == .requiresApproval }

    init(item: any LoginItem) {
        self.item = item
        status = item.status
    }

    static func make() -> LoginPreference {
        #if DEBUG
        if BatteryMenu.testing {
            return LoginPreference(item: TestItem())
        }
        #endif
        return LoginPreference(item: MainAppLoginItem())
    }

    #if DEBUG
    private final class TestItem: LoginItem {
        var status: SMAppService.Status = ProcessInfo.processInfo.arguments.contains("-TestLoginEnabled")
            ? .enabled : .notRegistered

        func setRegistered(_ enabled: Bool) {
            status = enabled ? .enabled : .notRegistered
        }
    }
    #endif

    func refresh() {
        let actual = item.status
        guard actual != status else { return }
        status = actual
        issue = nil
    }

    func setEnabled(_ value: Bool) {
        refresh()
        issue = nil
        // A first lookup may return .notFound before a registration exists.
        // Only a real registration attempt can tell us whether it will work.
        guard enabled != value || (needsApproval && !value) else { return }
        do {
            try item.setRegistered(value)
            refresh()
            if value ? (!enabled && !needsApproval) : (enabled || needsApproval) {
                issue = "macOS didn’t confirm the change. Check Login Items in System Settings."
            }
        } catch {
            refresh()
            if enabled != value || (!value && needsApproval) {
                let detail = error as NSError
                issue = "\(detail.localizedDescription) (\(detail.domain) \(detail.code))"
            }
        }
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
