import SwiftUI

@main
struct PowerlineApp: App {
    @NSApplicationDelegateAdaptor(PowerlineDelegate.self) private var delegate
    @State private var monitor = Monitor.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Powerline", id: "main") {
            Dashboard(monitor: monitor, updates: delegate.updates)
                .onAppear { monitor.menu.dashboardOpen = true }
                .onDisappear { monitor.menu.dashboardOpen = false }
                .task { monitor.start() }
        }
        .defaultLaunchBehavior(monitor.menu.replacing ? .suppressed : .presented)
        .restorationBehavior(monitor.menu.replacing ? .disabled : .automatic)
        .defaultSize(width: 1110, height: 934)
        .windowResizability(.contentMinSize)
        .onChange(of: delegate.reopenRequest) { openDashboard() }
        .commands {
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                Button(delegate.updates.actionTitle, action: delegate.updates.checkNow)
                    .disabled(!delegate.updates.canCheckNow)
            }
            CommandGroup(replacing: .newItem) {
                Button("Show Powerline") { openDashboard() }.keyboardShortcut("0")
                Button(monitor.exportTitle) { monitor.export() }
                    .disabled(!monitor.canExport)
                    .keyboardShortcut("e", modifiers: [.command, .shift])
            }
            CommandMenu("Monitor") {
                ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, page in
                    Button(page.rawValue) { monitor.page = page; openDashboard() }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                }
                Divider()
                Button(monitor.sessions.recording ? "Stop Recording" : "Start Recording") {
                    monitor.toggleRecording()
                    openDashboard()
                }.keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(monitor.paused || monitor.sessions.busy)
                Button("Refresh Now") { monitor.refresh(manual: true) }.keyboardShortcut("r").disabled(monitor.paused)
                Button(monitor.paused ? "Resume Monitoring" : "Pause Monitoring") { monitor.togglePause() }
                    .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(monitor.sessions.recording)
            }
        }
        MenuBarExtra(isInserted: Binding(get: { monitor.menu.inserted }, set: monitor.menu.setVisible)) {
            QuickView(monitor: monitor, updates: delegate.updates)
        } label: {
            let reading = monitor.menu.reading.label(for: monitor.power)
            let activity = monitor.sessions.recording ? "record.circle.fill" : monitor.paused ? "pause.circle" : nil
            let stacked = monitor.menu.reading == .stacked
            let vertical = stacked && monitor.menu.verticalBatteryIcon && monitor.power.percent != nil && monitor.power.system != nil
            let showBattery = monitor.menu.replacing || vertical
            let symbol = showBattery ? BatteryMenu.symbol(monitor.power) : (activity ?? "bolt.fill")
            let extra = showBattery ? activity : nil
            Group {
                if stacked, let percent = monitor.power.percent, let watts = monitor.power.system {
                    Image(nsImage: BatteryMenu.stackedImage(percent: percent, watts: watts,
                                                           symbols: [symbol, extra].compactMap { $0 },
                                                           verticalBattery: vertical))
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: symbol)
                        if let extra { Image(systemName: extra) }
                        Text(reading).monospacedDigit().fixedSize()
                    }
                }
            }
            .accessibilityLabel(BatteryMenu.testing ? "Powerline Test" : "Powerline")
            .accessibilityValue(Text(reading))
            .task { monitor.start() }
        }.menuBarExtraStyle(.window)
        Settings {
            Preferences(monitor: monitor, updates: delegate.updates)
                .onAppear { monitor.menu.settingsOpen = true }
                .onDisappear { monitor.menu.settingsOpen = false }
        }
        .restorationBehavior(.disabled)
    }

    private func openDashboard() {
        openWindow(id: "main")
        NSApp.activate()
    }
}

private extension Monitor {
    var exportTitle: String {
        switch page {
        case .usage: "Export App Usage…"
        case .processors: "Export Processor Activity…"
        case .recordings: "Export QuickTime Movie…"
        default: "Export Power History…"
        }
    }
    var canExport: Bool {
        page != .recordings || sessions.canExport
    }
}

struct Dashboard: View {
    @Bindable var monitor: Monitor
    let updates: SoftwareUpdates
    @State private var visibility = NavigationSplitViewVisibility.all
    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            List(Page.allCases, selection: $monitor.page) { page in
                Label(page.rawValue, systemImage: page.symbol)
                    .font(.system(size: 14)).padding(.vertical, 4)
                    .tag(page).accessibilityIdentifier(page.rawValue)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 168, ideal: 204, max: 262)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 9) {
                        Image(systemName: "laptopcomputer").font(.title2).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(monitor.power.profile.model ?? "This Mac").fontWeight(.medium)
                            Text(monitor.power.profile.chip ?? "macOS").font(.callout).foregroundStyle(.secondary)
                        }
                    }.lineLimit(1).minimumScaleFactor(0.8)
                    Divider()
                    if updates.hasUpdate {
                        Button(updates.actionTitle, systemImage: "arrow.down.circle.fill", action: updates.checkNow)
                            .buttonStyle(.borderless)
                            .disabled(!updates.canCheckNow)
                            .help(updates.sessionActive ? "Finish recording or exporting before updating" : "Review this release")
                    }
                    SettingsLink { Label("Settings", systemImage: "gearshape") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }.padding(18)
            }
        } detail: {
            Group {
                if monitor.page == .recordings {
                    RecordingsView(monitor: monitor, library: monitor.sessions)
                } else if monitor.page == .usage {
                    UsageView(monitor: monitor)
                } else if monitor.page == .history {
                    HistoryView(monitor: monitor)
                } else {
                    ScrollView {
                        VStack(spacing: 14) {
                            if let error = monitor.historyIssue {
                                Label("Couldn’t save power history. \(error)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            }
                            switch monitor.page {
                            case .overview: Overview(monitor: monitor)
                            case .battery: BatteryView(p: monitor.power)
                            case .memory: MemoryView(monitor: monitor)
                            case .models: LocalModelsView(monitor: monitor)
                            case .processors: ProcessorsView(monitor: monitor)
                            case .history, .usage, .recordings: EmptyView()
                            }
                        }.padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 24)
                    }.scrollBounceBehavior(.basedOnSize)
                }
            }
            .frame(minWidth: 776, minHeight: 560)
            .background(Color(nsColor: .windowBackgroundColor))
            .navigationTitle(monitor.page.rawValue)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        monitor.toggleRecording()
                    } label: {
                        Label(monitor.sessions.recording ? "Stop Recording" : "Start Recording",
                              systemImage: monitor.sessions.recording ? "stop.circle.fill" : "record.circle")
                            .foregroundStyle(.red)
                            .labelStyle(.titleAndIcon)
                    }.disabled(monitor.paused || monitor.sessions.busy)
                        .help(monitor.paused ? "Resume monitoring to record" : "Start or stop a recording (⇧⌘R)")
                        .accessibilityIdentifier("recordSession")
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(monitor.paused ? "Resume Monitoring" : "Pause Monitoring",
                               systemImage: monitor.paused ? "play" : "pause") { monitor.togglePause() }.disabled(monitor.sessions.recording)
                        Divider()
                        IntervalPicker(monitor: monitor)
                        if let time = monitor.lastSample {
                            Text("Last sample at \(time.formatted(date: .omitted, time: .standard))")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(monitor.paused ? Color.orange : .charge).frame(width: 8, height: 8)
                            Text(monitor.paused ? "Paused" : "Live")
                        }
                    }
                    .menuIndicator(.hidden).help("Sampling controls").accessibilityIdentifier("samplingMenu")
                }
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") { monitor.refresh(manual: true) }.disabled(monitor.paused)
                        .help("Refresh now (⌘R)")
                    Button(monitor.page == .recordings ? "Export QuickTime Movie" : "Export CSV", systemImage: "square.and.arrow.up") { monitor.export() }
                        .disabled(!monitor.canExport).help(monitor.exportTitle)
                }
            }
        }
        .onAppear { monitor.showModels(monitor.page == .overview || monitor.page == .models) }
        .onChange(of: monitor.page) { _, page in monitor.showModels(page == .overview || page == .models) }
        .onDisappear { monitor.showModels(false) }
        .alert("Couldn’t export", isPresented: Binding(get: { monitor.issue != nil }, set: { if !$0 { monitor.issue = nil } })) {
            Button("OK") { monitor.issue = nil }
        } message: { Text(monitor.issue ?? "") }
    }
}

struct IntervalPicker: View {
    @Bindable var monitor: Monitor
    var body: some View {
        Picker("Refresh every", selection: $monitor.interval) {
            ForEach([2, 5, 10, 30], id: \.self) { n in Text("\(n) seconds").tag(n) }
        }
    }
}

struct Preferences: View {
    @Bindable var monitor: Monitor
    let updates: SoftwareUpdates
    @AppStorage("disableInference") var disableInference = false
    @AppStorage("animateFans") var animateFans = true
    @AppStorage("animate") var animate = true
    @AppStorage("fahrenheit") var fahrenheit = false
    var body: some View {
        Form {
            Section("Startup") {
                let login = monitor.menu.login
                Toggle("Launch at login", isOn: Binding(get: { login.enabled }, set: login.setEnabled))
                    .disabled(login.needsApproval)
                    .accessibilityIdentifier("launchAtLogin")
                if login.needsApproval || login.issue != nil {
                    Text(login.issue ?? "Allow Powerline in Login Items to finish setup.")
                        .font(.callout).foregroundStyle(.orange)
                    HStack {
                        Button("Open Login Items…") { login.openLoginItems() }
                        if login.needsApproval {
                            Button("Cancel Request") { login.setEnabled(false) }
                        }
                    }
                }
            }
            Section("Menu Bar") {
                Toggle("Replace the macOS Battery menu", isOn: Binding(
                    get: { monitor.menu.replacing }, set: monitor.menu.setReplacement
                )).disabled(!monitor.menu.replacing && monitor.power.state == .absent)
                    .accessibilityIdentifier("replaceBatteryMenu")
                Text(monitor.menu.replacing
                     ? "Choose Open Powerline in the battery menu for the full dashboard. Close the dashboard to keep just the menu. Quitting restores Apple’s Battery menu."
                     : "Use one Powerline summary in place of Apple’s Battery menu. See power flow, energy modes, app usage and Battery Settings.")
                    .font(.callout).foregroundStyle(.secondary)
                if let notice = monitor.menu.notice {
                    Text(notice).font(.callout).foregroundStyle(.orange)
                    Button("Open Menu Bar Settings…") { BatteryMenu.openSettings(menuBar: true) }
                }
                if !monitor.menu.replacing {
                    Toggle("Show a separate Powerline menu", isOn: Binding(
                        get: { monitor.menu.inserted }, set: monitor.menu.setVisible
                    )).accessibilityIdentifier("showPowerlineMenu")
                }
                @Bindable var menu = monitor.menu
                Picker("Show", selection: $menu.reading) {
                    Text("Battery percentage").tag(MenuReading.percentage)
                    Text("Mac power draw").tag(MenuReading.watts)
                    Text("Battery percentage and power draw").tag(MenuReading.both)
                    Text("Percentage and power draw (stacked)").tag(MenuReading.stacked)
                }
                .disabled(!menu.inserted)
                .accessibilityIdentifier("menuReading")
                if menu.reading == .stacked {
                    Toggle("Vertical battery icon", isOn: $menu.verticalBatteryIcon)
                        .disabled(!menu.inserted || monitor.power.state == .absent)
                        .accessibilityIdentifier("verticalBatteryIcon")
                }
            }
            Section("Monitoring") {
                IntervalPicker(monitor: monitor)
                Toggle("Animate power flow", isOn: $animate)
                Toggle("Animate fans", isOn: $animateFans)
                Text("Motion stops in Low Power Mode and when Reduce Motion is on. Longer intervals reduce monitoring overhead.").font(.callout).foregroundStyle(.secondary)
                Picker("Temperature", selection: $fahrenheit) {
                    Text("Celsius").tag(false)
                    Text("Fahrenheit").tag(true)
                }
            }
            Section("Software Update") {
                Toggle("Automatically check for updates", isOn: Binding(
                    get: { updates.automatic }, set: updates.setAutomatic
                )).disabled(!updates.ready)
                    .accessibilityIdentifier("automaticUpdateChecks")
                Toggle("Download and install updates in the background", isOn: Binding(
                    get: { updates.installAutomatically }, set: updates.setInstallAutomatically
                )).disabled(!updates.ready || !updates.automatic)
                    .accessibilityIdentifier("automaticUpdateInstallation")
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Powerline \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        if let date = updates.lastCheck {
                            Text("Last checked \(date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(updates.actionTitle, action: updates.checkNow)
                        .disabled(!updates.canCheckNow)
                        .accessibilityIdentifier("checkForUpdates")
                }
                if let issue = updates.startupError {
                    Text(issue).font(.callout).foregroundStyle(.orange)
                } else if updates.hasStagedInstall && !updates.installAutomatically {
                    Text("A downloaded update will install when Powerline quits.").font(.callout).foregroundStyle(.secondary)
                } else if updates.installAutomatically {
                    Text(updates.sessionActive
                         ? "Background updates will resume when recording and export finish."
                         : "Powerline checks GitHub daily and restarts to install updates when no recording or movie export is in progress.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if updates.sessionActive {
                    Text("Finish recording or exporting before updating.").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(updates.automatic
                         ? "Powerline checks GitHub daily. You choose when to download and install."
                         : "Check for updates manually, or turn on automatic checks to enable background installation.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Privacy") {
                Toggle("Record model history", isOn: $monitor.recordModels)
                    .accessibilityIdentifier("recordModelHistory")
                Toggle("Include inference timing in recordings", isOn: Binding(
                    get: { !disableInference }, set: { disableInference = !$0 }
                )).disabled(!monitor.recordModels)
                Text("Recordings include estimated tok/s from local connection counters and available timing reports. Powerline saves model IDs and performance figures without prompts or responses.")
                    .font(.callout).foregroundStyle(.secondary)
                if let helper = Bundle.main.url(forResource: "powerline_metrics", withExtension: "py") {
                    Button("Show Python reporting helper in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([helper])
                    }.buttonStyle(.link)
                        .help("Optional for Ollama and LM Studio clients that receive exact generation statistics.")
                }
                Text("Powerline checks enabled local servers in the background and keeps model names, instance IDs and GPU readings on this Mac for seven days. Named sessions keep model details until deleted. Turning off model history stops new model records. API credentials stay in memory.").font(.callout).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).frame(width: 490, height: 742)
            .onAppear { monitor.menu.login.refresh() }
    }
}

struct QuickView: View {
    let monitor: Monitor
    let updates: SoftwareUpdates
    @Environment(\.openWindow) var openWindow
    @Environment(\.dismiss) var dismiss
    @Environment(\.openSettings) var openSettings
    private func open() {
        dismiss()
        openWindow(id: "main")
        NSApp.activate()
    }
    private func detail(_ name: String, value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().fontWeight(.medium)
        }.accessibilityElement(children: .combine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: monitor.menu.replacing ? 10 : 13) {
            HStack {
                Label("Powerline",
                      systemImage: monitor.menu.replacing ? BatteryMenu.symbol(monitor.power) : "bolt.fill")
                    .font(.headline)
                if monitor.paused { Text("Paused").foregroundStyle(.orange) }
                Spacer()
                if monitor.sessions.recording {
                    Button("Stop Recording", systemImage: "stop.circle.fill") {
                        monitor.toggleRecording()
                        open()
                    }.disabled(monitor.sessions.stopping)
                } else {
                    Button(monitor.paused ? "Resume" : "Pause", systemImage: monitor.paused ? "play.fill" : "pause.fill") {
                        monitor.togglePause()
                    }.labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }
            HStack(spacing: 14) {
                Text(Format.percent(monitor.power.percent)).font(.system(size: 37, weight: .semibold, design: .rounded))
                VStack(alignment: .leading, spacing: 3) {
                    Text(monitor.power.state.rawValue).fontWeight(.medium)
                    Text(monitor.power.timeLabel).foregroundStyle(.secondary).font(.callout)
                }
            }
            ProgressView(value: Double(monitor.power.percent ?? 0), total: 100).tint(.charge)
            if monitor.menu.replacing {
                detail("Power Source", value: monitor.power.menuPowerSource)
                    .accessibilityIdentifier("menuPowerSource")
                EnergyModeChooser(monitor: monitor)
                Divider()
            }
            VStack(spacing: 9) {
                detail("Maximum capacity", value: Format.percent(monitor.power.capacity))
                detail("Cycle count", value: monitor.power.cycles?.formatted() ?? Format.missing)
                detail(monitor.power.external ? "Adapter limit" : "Power adapter",
                       value: monitor.power.external ? monitor.power.adapterRating.map { "\($0) W" } ?? "Connected" : "Unplugged")
            }
            Divider()
            PowerFlow(p: monitor.power, compact: true, paused: true)
            Divider()
            TopApps(monitor: monitor, compact: true, onOpen: open, showEnergy: monitor.menu.replacing)
                .frame(height: monitor.menu.replacing ? 139 : 114, alignment: .top)
            if monitor.menu.replacing {
                Divider()
                Button {
                    dismiss()
                    BatteryMenu.openSettings()
                } label: {
                    HStack {
                        Label("Battery Settings…", systemImage: "gearshape")
                        Spacer()
                        Image(systemName: "arrow.up.forward").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("openBatterySettings")
            }
            Divider()
            if updates.hasUpdate {
                Button(updates.actionTitle, systemImage: "arrow.down.circle.fill") {
                    dismiss()
                    updates.checkNow()
                }.disabled(!updates.canCheckNow)
                    .accessibilityIdentifier("menuUpdateAvailable")
            }
            HStack {
                Button("Open Powerline", systemImage: "macwindow", action: open)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("openPowerline")
                Spacer()
                if !updates.hasUpdate {
                    Button("Check for Updates…", systemImage: "arrow.down.circle") {
                        dismiss()
                        updates.checkNow()
                    }.labelStyle(.iconOnly).disabled(!updates.canCheckNow)
                        .help(updates.sessionActive ? "Finish recording or exporting before updating" : "Check for Updates…")
                        .accessibilityIdentifier("menuCheckForUpdates")
                }
                Button("Powerline Settings", systemImage: "gearshape") {
                    dismiss()
                    NSApp.activate()
                    openSettings()
                }.labelStyle(.iconOnly).help("Powerline Settings").accessibilityIdentifier("menuSettings")
                Button("Quit") { NSApp.terminate(nil) }
            }
        }.frame(width: monitor.menu.replacing ? 350 : 318).padding(18)
    }
}

@MainActor final class PowerlineDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    let updates = SoftwareUpdates(sessions: Monitor.shared.sessions)
    @Published private(set) var reopenRequest = 0

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard Monitor.shared.menu.replacing else { return true }
        reopenRequest += 1
        return false
    }

    // LSUIElement starts as an accessory, avoiding a Dock flash in menu bar mode.
    // Promote normal launches early enough for SwiftUI to install its menus.
    func applicationWillFinishLaunching(_ notification: Notification) {
        observePolicy()
    }

    private func observePolicy() {
        let quiet = withObservationTracking {
            Monitor.shared.menu.hidesDock
        } onChange: { [weak self] in
            Task { @MainActor in self?.observePolicy() }
        }
        let target: NSApplication.ActivationPolicy = quiet ? .accessory : .regular
        guard NSApp.activationPolicy() != target else { return }
        // Removing the Dock tile can deactivate the app mid-click. Only keep
        // focus when the user already has a Powerline window in front.
        let keepFocus = NSApp.isActive && NSApp.keyWindow != nil
        if NSApp.setActivationPolicy(target), keepFocus {
            NSApp.activate()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Monitor.shared.start()
        updates.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Monitor.shared.menu.login.refresh()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        Monitor.shared.menu.willQuit()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let library = Monitor.shared.sessions
        guard library.recording || library.exporting != nil else { return .terminateNow }
        Task {
            await library.finishForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
