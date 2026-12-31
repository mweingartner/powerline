import SwiftUI
import IOKit.ps
import UniformTypeIdentifiers

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", battery = "Battery", usage = "App Usage", history = "History", memory = "Memory", models = "Local Models"
    case processors = "Processors", recordings = "Recordings"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .battery: "battery.75percent"
        case .usage: "square.stack.3d.up"
        case .history: "chart.xyaxis.line"
        case .memory: "memorychip"
        case .models: "cube.transparent"
        case .processors: "cpu"
        case .recordings: "record.circle"
        }
    }
}

private actor Sampler {
    private var processes = ProcessSampler()
    private let thermalSensors = ThermalSensors()
    private lazy var neural = NeuralSensor()
    func processors() -> ProcessorSample { ProcessorSample.read(neural: neural) }

    func sample(apps: [AppIdentity], profile: Profile, reset: Bool) -> (Power, UsageReport, ProcessorSample) {
        var power = Sensors.read(profile: profile)
        thermalSensors.read(into: &power)
        power.memory = MemorySensor.read()
        return (power, processes.read(apps: apps, reset: reset), processors())
    }
}

@MainActor @Observable final class Monitor {
    static let shared = Monitor()
    var page: Page = .overview
    private(set) var power = Power()
    private(set) var report = UsageReport()
    private(set) var history = History()
    private(set) var processors = ProcessorHistory()
    var processorRange = ProcessorRange.minute
    private(set) var lastSample: Date?
    private(set) var paused = false
    var issue: String?
    var historyIssue: String?
    var range: TimeRange = .hour
    var focusCooling = false
    var focusMemory = false
    var focusGPU = false
    var focusModels = false
    var selectedModel: LoadedModel.ID?
    var hiddenImpactSignals: Set<String> = [] {
        didSet {
            if !testing { UserDefaults.standard.set(hiddenImpactSignals.sorted(), forKey: "hiddenImpactSignals") }
        }
    }
    private(set) var modelHistory = ModelHistory()
    private(set) var modelHistoryIssue: String?
    @ObservationIgnored private let modelLog = DailyArchive<ModelRecord>()
    @ObservationIgnored private var pruneDate = Date.distantPast
    var recordModels = !UserDefaults.standard.bool(forKey: "disableModelHistory") {
        didSet {
            guard oldValue != recordModels else { return }
            if !testing { UserDefaults.standard.set(!recordModels, forKey: "disableModelHistory") }
            directory.cancel()
            persistModels(modelHistory.interrupt())
            if !paused { refresh(manual: true) }
        }
    }

    func showModelHistory(_ id: LoadedModel.ID? = nil) {
        selectedModel = id
        focusModels = true
        page = .history
    }
    private(set) var runnerOverrides: [GPUProcessID: Bool] = [:]
    @ObservationIgnored private var driver = GPUCounters(nil)
    var modelInputs = ModelInputs()
    var selection: String?
    var scopeAll = false
    var query = ""
    var interval = UserDefaults.standard.integer(forKey: "interval") {
        didSet {
            UserDefaults.standard.set(interval, forKey: "interval")
            if !paused { schedule() }
        }
    }
    var span: [Reading] {
        guard let last = lastSample else { return [] }
        let start = last.addingTimeInterval(-Double(range.rawValue))
        return history.samples.filter { $0.date >= start && $0.date <= last }
    }
    var filtered: [Usage] {
        (scopeAll ? report.rows : report.apps).filter { row in
            query.isEmpty || row.app.name.localizedCaseInsensitiveContains(query) ||
            row.processes.contains { String($0.id) == query || $0.name.localizedCaseInsensitiveContains(query) }
        }
    }

    @ObservationIgnored private let sensor = Sampler()
    @ObservationIgnored private let log = LogStore()
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var profile = Profile()
    @ObservationIgnored private var profileDate = Date.distantPast
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var sampling = false
    @ObservationIgnored private var needsBaseline = true
    @ObservationIgnored private var initialized = false
    @ObservationIgnored private let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || ProcessInfo.processInfo.arguments.contains("-UITest")

    let menu = BatteryMenu.make()
    let sessions: SessionLibrary

    func toggleRecording() {
        if sessions.recording { sessions.stop() }
        else if !paused { sessions.begin(profile: profile) }
        page = .recordings
    }

    let directory: ModelDirectory
    private var showingModels = false

    func showModels(_ visible: Bool) {
        showingModels = visible
        guard initialized, !recordModels else { return }
        if !visible { directory.cancel() }
        else if !paused { directory.sample(workers: report.gpuProcesses, force: true) }
    }

    private let liveRoot: URL
    func liveInference() -> LiveInferenceSensor {
        LiveInferenceSensor(home: testing ? liveRoot : FileManager.default.homeDirectoryForCurrentUser, root: liveRoot)
    }

    private init() {
        var files = SessionFiles.local
        if testing {
            let id = ProcessInfo.processInfo.environment["POWERLINE_SESSION_TEST_ID"].flatMap(UUID.init(uuidString:)) ?? UUID()
            files = SessionFiles(root: URL.temporaryDirectory.appending(path: "PowerlineTests-" + id.uuidString))
            #if DEBUG
            let environment = ProcessInfo.processInfo.environment
            if let raw = environment["POWERLINE_TEST_SESSION"], let frames = environment["POWERLINE_TEST_FRAMES"],
               let info = try? JSONDecoder().decode(SessionInfo.self, from: Data(raw.utf8)),
               let file = try? files.create(info) {
                try? file.write(contentsOf: Data(frames.utf8))
                try? file.close()
            }
            #endif
        }
        var liveFolder = testing ? files.root : files.root.deletingLastPathComponent()
        #if DEBUG
        // The UI test runner uses a different sandbox temporary directory.
        if testing, let folder = ProcessInfo.processInfo.environment["POWERLINE_TEST_LIVE_ROOT"] {
            liveFolder = URL(filePath: folder, directoryHint: .isDirectory)
        }
        #endif
        liveRoot = liveFolder
        sessions = SessionLibrary(files: files)
        directory = ModelDirectory(testing: testing)
        if !testing { hiddenImpactSignals = Set(UserDefaults.standard.stringArray(forKey: "hiddenImpactSignals") ?? []) }
        if ![2, 5, 10, 30].contains(interval) { interval = 5 }
        sessions.sampleModels = { [weak self] in
            guard let self, self.recordModels else { return .disabled }
            var result = await self.directory.recordingInput()
            guard self.recordModels else { return .disabled }
            result.inferenceEnabled = !self.testing && !UserDefaults.standard.bool(forKey: "disableInference")
            if result.inferenceEnabled {
                for (server, config) in self.directory.connections where config.enabled && config.port == server.port {
                    result.performanceLogs.insert(server)
                }
            }
            result.customWorkers = Set(self.runnerOverrides.compactMap { $0.value ? $0.key : nil })
            return result
        }
        directory.observed = { [weak self] server, status, date in
            guard let self, recordModels, !paused, initialized else { return }
            var workerBytes = [LoadedModel.ID: UInt64]()
            for model in status.models where model.gpuBytes == nil {
                workerBytes[model.id] = worker(model)?.bytes
            }
            persistModels(modelHistory.observe(server, status, at: date, workerBytes: workerBytes))
        }
    }

    private func persistModels(_ batch: [ModelRecord], prune: Date? = nil) {
        guard !testing, !batch.isEmpty || prune != nil else { return }
        Task {
            do {
                for row in batch { try await modelLog.append(row) }
                if let prune { try await modelLog.prune(at: prune) }
                if !batch.isEmpty { modelHistoryIssue = nil }
            } catch { modelHistoryIssue = error.localizedDescription }
        }
    }

    private func breakCoverage() {
        processors.interrupt()
        directory.cancel()
        persistModels(modelHistory.interrupt())
    }

    func start() {
        guard !started else { return }
        started = true
        sessions.start()
        #if DEBUG
        if testing, let style = ProcessInfo.processInfo.environment["POWERLINE_TEST_APPEARANCE"] {
            NSApp.appearance = NSAppearance(named: style == "Light" ? .aqua : .darkAqua)
        }
        #endif
        Task {
            if !testing {
                do { history.archived = try await log.load(now: .now) }
                catch { historyIssue = error.localizedDescription }
                do { modelHistory = ModelHistory(archive: try await modelLog.load(now: .now)) }
                catch { modelHistoryIssue = error.localizedDescription }
            }
            #if DEBUG
            if testing, let data = ProcessInfo.processInfo.environment["POWERLINE_MODEL_HISTORY"],
               let records = try? JSONDecoder().decode([ModelRecord].self, from: Data(data.utf8)) {
                modelHistory = ModelHistory(archive: records)
            }
            // Keep UI fixtures isolated from the local archive and live fan peaks.
            if testing, let input = ProcessInfo.processInfo.environment["POWERLINE_TEST_HISTORY"],
               let rows = try? JSONDecoder().decode([Reading].self, from: Data(input.utf8)), let last = rows.last {
                history.archived = rows
                lastSample = last.date
                power.memory = last.memory
                power.gpu = last.gpu
                power.cpuCelsius = last.cpuCelsius
                power.gpuCelsius = last.gpuCelsius
                power.gpuUtilization = last.gpuUtilization
                power.fans = last.fanRPM?.enumerated().map { Fan(id: $0.offset, rpm: $0.element, maximumRPM: nil) }
                return
            }
            #endif
            initialized = true
            refresh()
            loadProfile()
            schedule()
        }
        source = IOPSNotificationCreateRunLoopSource({ _ in
            Task { @MainActor in Monitor.shared.refresh() }
        }, nil)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in Monitor.shared.breakCoverage() }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                Monitor.shared.breakCoverage()
                Monitor.shared.needsBaseline = true
                Monitor.shared.refresh()
            }
        }
    }

    private func loadProfile() {
        profileDate = .now
        Task {
            let result = await Task.detached(priority: .utility) { Sensors.profile() }.value
            if result.model != nil || result.maximum != nil {
                profile = result
                if !paused { applyProfile() }
            }
        }
    }

    // A late System Information report must not overwrite a newer sensor sample.
    private func applyProfile() {
        power.profile = profile
        guard power.state != .absent else { return }
        if let maximum = profile.maximum {
            power.capacity = maximum
            power.capacityEstimated = false
        }
        if power.cycles == nil { power.cycles = profile.cycles }
        if power.condition == nil, let health = profile.health {
            power.condition = health == "Good" ? "Normal" : health
        }
    }

    private func schedule() {
        timer?.cancel()
        timer = Task {
            while !Task.isCancelled {
                let delay = lastSample == nil && interval > 2 ? 2 : interval
                do { try await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(180)) }
                catch { return }
                refresh()
            }
        }
    }

    func togglePause() {
        guard !sessions.recording else { return }
        paused.toggle()
        timer?.cancel()
        needsBaseline = true
        if paused { breakCoverage() }
        else { refresh(manual: true); schedule() }
    }

    func refresh(manual: Bool = false) {
        guard !paused, initialized else { return }
        if sampling || (lastSample.map { Date.now.timeIntervalSince($0) < 0.5 } ?? false) {
            if manual && (recordModels || showingModels) {
                directory.sample(workers: report.gpuProcesses, force: true)
            }
            return
        }
        if -profileDate.timeIntervalSinceNow > 1800 && profileDate != .distantPast { loadProfile() }
        sampling = true
        let reset = needsBaseline
        needsBaseline = false
        Task {
            defer { sampling = false }
            let result = await sensor.sample(apps: AppIdentity.running(), profile: profile, reset: reset)
            guard !paused else { return }
            power = result.0
            applyProfile()
            report = result.1
            processors.add(result.2)
            driver = result.2.gpu
            power.gpuUtilization = driver.utilization
            if !runnerOverrides.isEmpty {
                let active = Set(report.gpuProcesses.map(\.id))
                runnerOverrides = runnerOverrides.filter { active.contains($0.key) }
            }
            updateGPU()
            let now = Date()
            if recordModels || showingModels {
                directory.sample(workers: report.gpuProcesses, force: manual)
            }
            if !Calendar.current.isDate(pruneDate, inSameDayAs: now) {
                pruneDate = now
                persistModels([], prune: now)
            }
            modelHistory.trim(at: now)
            let r = Reading(power, at: now, newSegment: reset || (lastSample.map { now.timeIntervalSince($0) > 75 } ?? false))
            lastSample = now
            let batch = history.add(r)
            if !batch.isEmpty, !testing {
                do {
                    for entry in batch { try await log.append(entry) }
                    historyIssue = nil
                } catch { historyIssue = error.localizedDescription }
            }
        }
    }

    private func updateGPU() {
        power.gpu = GPUMemory(counters: driver, processes: report.gpuProcesses, overrides: runnerOverrides)
    }

    // The panel owns this task. Navigating away cancels the extra samples,
    // leaving the normal monitor interval and model server checks unchanged.
    func watchProcessors() async {
        while !Task.isCancelled, !paused, page == .processors {
            if initialized {
                let reading = await sensor.processors()
                guard !Task.isCancelled, !paused else { return }
                processors.add(reading)
            }
            do { try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(45)) }
            catch { return }
        }
    }

    func track(_ process: GPUProcess, include: Bool) {
        guard !paused, report.gpuProcesses.contains(where: { $0.id == process.id }) else { return }
        runnerOverrides[process.id] = include == process.automatic ? nil : include
        updateGPU()
        refresh()
    }

    func resetRunners() {
        guard !paused else { return }
        runnerOverrides = [:]
        updateGPU()
        refresh()
    }

    func applyLimit(_ change: LimitChange) throws {
        guard !testing, !paused else { throw LimitError.testing }
        defer {
            power.memory = MemorySensor.read()
            refresh()
        }
        _ = try change.apply(read: MemorySensor.read, authorize: LimitChange.authorize)
    }

    func show(_ id: String? = nil) {
        query = ""
        scopeAll = false
        selection = id
        page = .usage
    }

    func export() {
        if page == .recordings { sessions.export(); return }
        let apps = page == .usage
        let cores = page == .processors ? processors.samples(in: processorRange) : nil
        let rows = apps ? filtered : []
        let samples = cores == nil ? (page == .history ? span : history.samples) : []
        let date = lastSample ?? Date()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = CSV.filename(apps: apps, at: date)
        if let folder = UserDefaults.standard.url(forKey: "exportFolder"),
           FileManager.default.fileExists(atPath: folder.path) { panel.directoryURL = folder }
        else { panel.directoryURL = .documentsDirectory }
        panel.prompt = "Export"
        panel.message = apps ? "Export the filtered results, including app names and process IDs." : "Export \(samples.count) power samples. Positive battery watts indicate charging."
        if let cores {
            panel.nameFieldStringValue = "Powerline-processors-\(date.ISO8601Format().prefix(10)).csv"
            panel.message = "Export \(cores.count) samples of CPU and GPU activity for the selected period."
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.deletingLastPathComponent(), forKey: "exportFolder")
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    let string = cores.map(CSV.processors) ?? (apps ? CSV.apps(rows, date: date) : CSV.power(samples))
                    try string.write(to: url, atomically: true, encoding: .utf8)
                }.value
            } catch { issue = error.localizedDescription }
        }
    }
}

extension Monitor {
    func workers(_ server: ModelServer) -> [GPUProcess] {
        report.gpuProcesses.filter {
            // Include explicitly chosen custom workers for manual pairing only.
            $0.modelServer == server || (server == .studio && $0.modelServer == nil && runnerOverrides[$0.id] == true)
        }.sorted { $0.id.pid < $1.id.pid }
    }

    func worker(_ model: LoadedModel) -> GPUProcess? {
        let server = model.id.server
        return directory.footprints.worker(for: model, models: directory.status(server).models, workers: workers(server))
    }
}
