import AppKit
import Testing
@testable import Powerline

@MainActor struct BatteryMenuTests {
    private final class Store: BatteryVisibilityStore {
        var state: BatteryVisibility? = .system
        var writes: [BatteryVisibility] = []
        var ignoreChanges = false
        func read() -> BatteryVisibility? { state }
        func write(_ visibility: BatteryVisibility) -> Bool {
            writes.append(visibility)
            if !ignoreChanges { state = visibility }
            return true
        }
    }

    private func withDefaults(_ test: (UserDefaults, Store) throws -> Void) rethrows {
        let name = "PowerlineMenuTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try test(defaults, Store())
    }

    @Test(arguments: [MenuReading.both, .stacked])
    func combinedReadingUsesMacLoadAndHandlesMissingMeasurements(reading: MenuReading) {
        var power = Power()
        #expect(reading.label(for: power) == Format.missing)
        power.percent = 100
        #expect(reading.label(for: power) == "100%")
        power.system = 18.4
        power.input = 60
        power.battery = 41.6
        #expect(reading.label(for: power) == "100% · " + Format.watts(18.4))
        #expect(MenuReading.percentage.label(for: power) == "100%")
        #expect(MenuReading.watts.label(for: power) == Format.watts(18.4))
        power.percent = 0
        power.system = 0
        #expect(reading.label(for: power) == "0% · 0 W")
        power.percent = nil
        #expect(reading.label(for: power) == "0 W")
        #expect(MenuReading.percentage.label(for: power) == "0 W")
    }

    @Test(arguments: [false, true], MenuReading.allCases)
    func preservesOldReadingAndSavesSelection(watts: Bool, reading: MenuReading) {
        withDefaults { defaults, store in
            defaults.set(watts, forKey: "menuWatts")
            let menu = BatteryMenu(defaults: defaults, store: store)
            #expect(menu.reading == (watts ? .watts : .percentage))
            menu.setReplacement(true)
            menu.reading = reading
            #expect(menu.replacing && menu.inserted)
            #expect(store.writes == [.hidden])
            menu.willQuit()
            let next = BatteryMenu(defaults: defaults, store: store)
            #expect(next.reading == reading && next.replacing)
            next.setReplacement(false)
            #expect(next.reading == reading && next.inserted)
            #expect(store.state == .system)
        }
    }

    @Test func verticalIconChoicePersistsIndependently() {
        withDefaults { defaults, store in
            defaults.set("stacked", forKey: "menuReading")
            let menu = BatteryMenu(defaults: defaults, store: store)
            #expect(!menu.verticalBatteryIcon)
            menu.verticalBatteryIcon = true
            menu.reading = .watts
            let next = BatteryMenu(defaults: defaults, store: store)
            #expect(next.verticalBatteryIcon && next.reading == .watts)
            next.reading = .stacked
            next.verticalBatteryIcon = false
            let restored = BatteryMenu(defaults: defaults, store: store)
            #expect(!restored.verticalBatteryIcon && restored.reading == .stacked)
            #expect(store.writes.isEmpty)
        }
    }

    @Test(arguments: ["battery.0percent", "battery.50percent", "battery.100percent", "battery.100percent.bolt"])
    func uprightBatteryIsNarrowerAndPreservesIndicators(symbol: String) {
        func width(_ vertical: Bool, _ extra: [String] = []) -> CGFloat {
            BatteryMenu.stackedImage(percent: 50, watts: 18, symbols: [symbol] + extra,
                                     verticalBattery: vertical).size.width
        }
        let saved = width(false) - width(true)
        #expect(saved > 0)
        for indicator in ["pause.circle", "record.circle.fill"] {
            #expect(width(true, [indicator]) > width(true))
            #expect(width(false, [indicator]) - width(true, [indicator]) == saved)
        }
    }

    @Test(arguments: [false, true])
    func stackedTemplateHasTwoVisibleRows(vertical: Bool) throws {
        let image = BatteryMenu.stackedImage(percent: 100, watts: 123.4, symbols: ["battery.100percent"], verticalBattery: vertical)
        #expect(image.isTemplate)
        #expect(image.size.height <= 22)
        let data = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: data))
        // Ignore the battery icon. Both halves of the text column must have ink.
        for start in [0, bitmap.pixelsHigh / 2] {
            let visible = (start..<(start + bitmap.pixelsHigh / 2)).contains { y in
                (bitmap.pixelsWide / 2..<bitmap.pixelsWide).contains { x in
                    (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5
                }
            }
            #expect(visible)
        }
    }

    @Test func knownPreferenceStatesOnly() {
        #expect(BatteryVisibility(setting: nil) == .system)
        #expect(BatteryVisibility(setting: NSNumber(value: 2)) == .shown)
        #expect(BatteryVisibility(setting: NSNumber(value: 8)) == .hidden)
        #expect(BatteryVisibility(setting: 18) == nil)
        #expect(BatteryVisibility(setting: "hidden") == nil)
    }

    @Test func replacementIsOptInAndReversible() {
        for visibility in [BatteryVisibility.shown, .system, .hidden] {
            for visible in [true, false] {
                withDefaults { defaults, store in
                    store.state = visibility
                    defaults.set(visible, forKey: "showMenu")
                    let menu = BatteryMenu(defaults: defaults, store: store)
                    #expect(!menu.replacing && menu.inserted == visible)
                    #expect(store.writes.isEmpty)
                    menu.setReplacement(true)
                    #expect(menu.replacing && menu.inserted)
                    #expect(store.state == .hidden)
                    menu.setVisible(true)
                    menu.setReplacement(false)
                    #expect(!menu.replacing && menu.inserted == visible)
                    #expect(store.state == visibility)
                    #expect(store.writes == (visibility == .hidden ? [] : [.hidden, visibility]))
                    #expect(defaults.object(forKey: "batteryMenuOriginal") == nil)
                }
            }
        }
    }

    @Test func quitAndReopenRestoresThenReplaces() {
        withDefaults { defaults, store in
            let first = BatteryMenu(defaults: defaults, store: store)
            first.setReplacement(true)
            first.willQuit()
            #expect(store.state == .system)
            #expect(defaults.bool(forKey: "replaceBatteryMenu"))
            let next = BatteryMenu(defaults: defaults, store: store)
            #expect(next.replacing && next.inserted && store.state == .hidden)
            next.setVisible(false) // user removes Powerline from the menu bar
            #expect(!next.replacing && !next.inserted && store.state == .system)
        }
    }

    @Test func relaunchAfterForcedQuitRetainsOriginal() {
        withDefaults { defaults, store in
            defaults.set("shown", forKey: "batteryMenuOriginal")
            defaults.set(true, forKey: "replaceBatteryMenu")
            store.state = .hidden
            let menu = BatteryMenu(defaults: defaults, store: store)
            #expect(menu.replacing && store.writes.isEmpty)
            menu.setReplacement(false)
            #expect(store.state == .shown)
        }
    }

    @Test func userRestoringSystemItemDoesNotCreateTwoMenus() {
        withDefaults { defaults, store in
            let menu = BatteryMenu(defaults: defaults, store: store)
            menu.setReplacement(true)
            store.state = .shown
            menu.checkForChanges()
            #expect(!menu.replacing && !menu.inserted)
            #expect(menu.notice != nil)
            menu.willQuit()
            #expect(store.state == .shown && store.writes == [.hidden])
        }
    }

    @Test func neverClaimAnUnverifiedReplacement() {
        withDefaults { defaults, store in
            defaults.set(false, forKey: "showMenu")
            let menu = BatteryMenu(defaults: defaults, store: store)
            store.state = nil
            menu.setReplacement(true)
            #expect(!menu.replacing && !menu.inserted && store.writes.isEmpty)
            store.state = .shown
            store.ignoreChanges = true
            menu.setReplacement(true)
            #expect(!menu.replacing && !menu.inserted && menu.notice != nil)
            store.ignoreChanges = false
            menu.setReplacement(true)
            store.ignoreChanges = true
            menu.setReplacement(false)
            #expect(menu.replacing && menu.inserted && menu.notice != nil)
            store.ignoreChanges = false
            menu.setReplacement(false)
            #expect(store.state == .shown)
        }
    }

    @Test func sourceSpecificModeChoices() throws {
        let high = try #require(EnergySetting.parse("Currently in use:\n powermode            2\n", source: .battery))
        #expect(high.choices == [.automatic, .low, .high])
        #expect(high.mode == .high)
        #expect(high.command(for: .high) == nil)
        let low = try #require(high.command(for: .low))
        #expect(low.hasSuffix("/usr/bin/pmset -b powermode 1"))
        #expect(low.contains("Battery Power"))
        let legacy = try #require(EnergySetting.parse(" lowpowermode 1", source: .adapter))
        #expect(legacy.choices == [.automatic, .low])
        #expect(legacy.command(for: .high) == nil)
        #expect(legacy.command(for: .automatic)?.hasSuffix("/usr/bin/pmset -c lowpowermode 0") == true)
        #expect(EnergySetting.parse("lowpowermode 2", source: .adapter) == nil)
        #expect(EnergySetting.parse("powermode 12", source: .battery) == nil)
        #expect(EnergySetting.parse("sleep 1", source: .battery) == nil)
    }

    @Test func authorizationAndVerification() throws {
        let initial = EnergySetting(source: .adapter, mode: .automatic, supportsHigh: true)
        let target = EnergySetting(source: .adapter, mode: .high, supportsHigh: true)
        var active = initial
        let result = try initial.apply(.high, read: { active }, authorize: { command in
            #expect(command.hasSuffix("/usr/bin/pmset -c powermode 2"))
            active = target
        })
        #expect(result == target)
        #expect(throws: EnergySetting.Failure.changed) {
            _ = try initial.apply(.low, read: { active }, authorize: { _ in Issue.record("Stale profile") })
        }
        #expect(throws: EnergySetting.Failure.cancelled) {
            _ = try target.apply(.low, read: { active }, authorize: { _ in throw EnergySetting.Failure.cancelled })
        }
        #expect(throws: EnergySetting.Failure.verification) {
            _ = try target.apply(.low, read: { active }, authorize: { _ in })
        }
    }

    @Test func symbolTracksChargeAndClamps() {
        var power = Power()
        power.percent = 73
        #expect(BatteryMenu.symbol(power) == "battery.75percent")
        power.percent = 102
        #expect(BatteryMenu.symbol(power) == "battery.100percent")
        power.state = .charging
        #expect(BatteryMenu.symbol(power) == "battery.100percent.bolt")
    }

    @Test func menuShowsPowerSourceAndMixedSupply() {
        var power = Power()
        #expect(power.menuPowerSource == Format.missing)
        power.source = "Battery Power"
        #expect(power.menuPowerSource == "Battery")
        power.source = "AC Power"
        #expect(power.menuPowerSource == "Power Adapter")
        power.state = .supplement
        #expect(power.menuPowerSource == "Power Adapter + Battery")
    }

    @Test func significantEnergyUsesDisplayedPowerEstimates() {
        var app = Usage(id: "test", app: AppIdentity(pid: 12, name: "Example", path: nil, visible: true))
        #expect(!app.significant)
        app.watts = 0.99
        #expect(!app.significant)
        app.watts = 1
        #expect(app.significant)
    }
}
