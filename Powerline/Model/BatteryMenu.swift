import AppKit
import Observation

// The current-host Control Center preference is not a documented API.
// Keep this adapter narrow, check the format and verify every change. An
// absent preference means macOS is in charge of the default visibility.
enum BatteryVisibility: String {
    case system, shown, hidden

    init?(setting: Any?) {
        guard let setting else { self = .system; return }
        switch setting as? Int {
        case 2: self = .shown
        case 8: self = .hidden
        default: return nil
        }
    }

    var setting: NSNumber? {
        switch self {
        case .system: nil
        case .shown: 2
        case .hidden: 8
        }
    }
}

@MainActor protocol BatteryVisibilityStore {
    func read() -> BatteryVisibility?
    func write(_ visibility: BatteryVisibility) -> Bool
}

struct SystemBatteryVisibility: BatteryVisibilityStore {
    private let domain = "com.apple.controlcenter" as CFString
    private let key = "Battery" as CFString

    private func synchronize() -> Bool {
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }

    func read() -> BatteryVisibility? {
        guard (26...27).contains(ProcessInfo.processInfo.operatingSystemVersion.majorVersion),
              !CFPreferencesAppValueIsForced(key, domain), synchronize() else { return nil }
        return BatteryVisibility(setting: CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost))
    }

    func write(_ visibility: BatteryVisibility) -> Bool {
        guard read() != nil else { return false }
        CFPreferencesSetValue(key, visibility.setting, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        return synchronize() && read() == visibility
    }
}

enum MenuReading: String, CaseIterable {
    case percentage, watts, both, stacked

    func label(for power: Power) -> String {
        // A desktop Mac may have a system power reading but no battery.
        guard self != .watts, let percent = power.percent else { return Format.watts(power.system) }
        let charge = Format.percent(percent)
        guard self == .both || self == .stacked, let watts = power.system else { return charge }
        return charge + " · " + Format.watts(watts)
    }
}

@MainActor @Observable final class BatteryMenu {
    static var testing: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
            ProcessInfo.processInfo.arguments.contains("-UITest")
    }

    static func make() -> BatteryMenu {
        #if DEBUG
        if testing {
            let settings = UserDefaults(suiteName: "Powerline.MenuTests." + UUID().uuidString)!
            settings.set(ProcessInfo.processInfo.arguments.contains("-TestReplacement"), forKey: "replaceBatteryMenu")
            return BatteryMenu(defaults: settings, store: PreviewVisibility())
        }
        #endif
        return BatteryMenu(defaults: .standard, store: SystemBatteryVisibility())
    }

    #if DEBUG
    private final class PreviewVisibility: BatteryVisibilityStore {
        var value = BatteryVisibility.system
        func read() -> BatteryVisibility? { value }
        func write(_ visibility: BatteryVisibility) -> Bool { value = visibility; return true }
    }
    #endif

    let login: LoginPreference
    private let defaults: UserDefaults
    private let store: any BatteryVisibilityStore
    var reading: MenuReading {
        didSet { defaults.set(reading.rawValue, forKey: "menuReading") }
    }
    var verticalBatteryIcon: Bool {
        didSet { defaults.set(verticalBatteryIcon, forKey: "verticalBatteryIcon") }
    }
    private(set) var replacing = false
    private var ordinary: Bool
    var dashboardOpen = false
    var settingsOpen = false
    private(set) var notice: String?
    private var terminating = false
    @ObservationIgnored private var watcher: Task<Void, Never>?
    // Only the windowless replacement runs as an accessory. Opening the
    // dashboard restores normal app menus, Dock access and window shortcuts.
    var hidesDock: Bool { replacing && !dashboardOpen && !settingsOpen }
    var inserted: Bool { replacing || ordinary }

    // Persist the original value before hiding anything. This also handles
    // relaunches following a forced quit while the native item was hidden.
    private var original: BatteryVisibility? {
        get { defaults.string(forKey: "batteryMenuOriginal").flatMap(BatteryVisibility.init(rawValue:)) }
        set { defaults.set(newValue?.rawValue, forKey: "batteryMenuOriginal") }
    }

    init(defaults: UserDefaults, store: any BatteryVisibilityStore, login: LoginPreference = .make()) {
        self.login = login
        self.defaults = defaults
        self.store = store
        reading = defaults.string(forKey: "menuReading").flatMap(MenuReading.init(rawValue:))
            ?? (defaults.bool(forKey: "menuWatts") ? .watts : .percentage)
        verticalBatteryIcon = defaults.bool(forKey: "verticalBatteryIcon")
        ordinary = defaults.object(forKey: "showMenu") as? Bool ?? true
        // The retired Dock preference never authorized hiding Apple's item.
        // Keep its summary accessible without opting anyone into replacement.
        if defaults.bool(forKey: "menuBarOnly"), !defaults.bool(forKey: "replaceBatteryMenu") {
            ordinary = true
            defaults.set(true, forKey: "showMenu")
        }
        defaults.removeObject(forKey: "menuBarOnly")
        if defaults.bool(forKey: "replaceBatteryMenu") {
            setReplacement(true)
        } else if original != nil {
            restore()
        }
    }

    func setVisible(_ visible: Bool) {
        guard !terminating, visible != inserted else { return }
        if !visible && replacing {
            setReplacement(false)
            guard !replacing else { return }
        }
        notice = nil
        ordinary = visible
        defaults.set(visible, forKey: "showMenu")
    }

    func setReplacement(_ enabled: Bool) {
        guard !terminating, enabled != replacing else { return }
        notice = nil
        if enabled {
            guard let state = store.read() else {
                notice = "Powerline couldn’t verify the macOS Battery setting. Check System Settings → Menu Bar."
                defaults.set(false, forKey: "replaceBatteryMenu")
                return
            }
            if state != .hidden || original == nil { original = state }
            guard state == .hidden || (store.write(.hidden) && store.read() == .hidden) else {
                restore()
                defaults.set(false, forKey: "replaceBatteryMenu")
                notice = "Powerline couldn’t hide the macOS Battery item. Check System Settings → Menu Bar."
                return
            }
            replacing = true
            defaults.set(true, forKey: "replaceBatteryMenu")
            watcher = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2), tolerance: .milliseconds(200)) }
                    catch { return }
                    guard let self else { return }
                    self.checkForChanges()
                }
            }
        } else if restore() {
            watcher?.cancel()
            replacing = false
            defaults.set(false, forKey: "replaceBatteryMenu")
        }
    }

    // Honor changes in System Settings rather than repeatedly hiding a
    // control that the user has explicitly put back.
    func checkForChanges() {
        guard replacing, !terminating, let current = store.read(), current != .hidden else { return }
        watcher?.cancel()
        original = nil
        replacing = false
        defaults.set(false, forKey: "replaceBatteryMenu")
        setVisible(false)
        notice = "The macOS Battery item was turned back on. Powerline stepped out of the menu bar."
    }

    @discardableResult private func restore() -> Bool {
        guard let original else { return true }
        guard let current = store.read(),
              current != .hidden || original == .hidden || (store.write(original) && store.read() == original) else {
            notice = "Couldn’t restore Battery. Try again or enable Battery in System Settings → Menu Bar."
            return false
        }
        self.original = nil
        return true
    }

    func willQuit() {
        terminating = true
        watcher?.cancel()
        restore()
    }

    static func symbol(_ power: Power) -> String {
        if power.state == .charging { return "battery.100percent.bolt" }
        guard let percent = power.percent else { return "battery.0percent" }
        let level = (min(100, max(0, percent)) + 12) / 25 * 25
        return "battery.\(level)percent"
    }

    private static func menuIcon(_ name: String, verticalBattery: Bool) -> NSImage? {
        let rotate = verticalBattery && name.hasPrefix("battery.")
        let charging = rotate && name == "battery.100percent.bolt"
        let symbol = charging ? "battery.100percent" : name
        guard let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) else { return nil }
        guard rotate else { return icon }

        // Turn only the battery so the terminal points up and the fill rises
        // from the bottom. Keep the charging bolt and activity symbols upright.
        let bolt = charging ? NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .medium)) : nil
        let size = NSSize(width: icon.size.height, height: icon.size.width)
        let upright = NSImage(size: size, flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.translateBy(x: bounds.width, y: 0)
            context.rotate(by: .pi / 2)
            icon.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            context.restoreGState()
            if let bolt {
                let origin = NSPoint(x: bounds.midX - bolt.size.width / 2, y: bounds.midY - bolt.size.height / 2 - 1)
                bolt.draw(at: origin, from: .zero, operation: .destinationOut, fraction: 1)
            }
            return true
        }
        upright.cacheMode = .never
        return upright
    }

    // MenuBarExtra flattens a VStack to its first Text. Draw both lines
    // in one resolution-independent template so macOS supplies the tint.
    static func stackedImage(percent: Int, watts: Double, symbols: [String], verticalBattery: Bool = false) -> NSImage {
        let top = Format.percent(percent)
        let bottom = Format.watts(watts)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let topWidth = (top as NSString).size(withAttributes: [.font: font]).width
        let bottomWidth = (bottom as NSString).size(withAttributes: [.font: font]).width
        let column = ceil(max(topWidth, bottomWidth))
        let icons = symbols.compactMap { menuIcon($0, verticalBattery: verticalBattery) }
        let offset = icons.reduce(CGFloat.zero) { $0 + $1.size.width + 3 }
        let result = NSImage(size: NSSize(width: offset + column, height: 22), flipped: false) { bounds in
            var x: CGFloat = 0
            for icon in icons {
                icon.draw(at: NSPoint(x: x, y: bounds.midY - icon.size.height / 2),
                          from: .zero, operation: .sourceOver, fraction: 1)
                x += icon.size.width + 3
            }
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
            (top as NSString).draw(at: NSPoint(x: x + (column - topWidth) / 2, y: 10), withAttributes: attributes)
            (bottom as NSString).draw(at: NSPoint(x: x + (column - bottomWidth) / 2, y: -1), withAttributes: attributes)
            return true
        }
        result.isTemplate = true
        return result
    }

    static func openSettings(menuBar: Bool = false) {
        let pane = menuBar ? "com.apple.ControlCenter-Settings.extension" : "com.apple.Battery-Settings.extension"
        if let url = URL(string: "x-apple.systempreferences:" + pane), NSWorkspace.shared.open(url) { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}
