import Foundation

enum SessionError: LocalizedError {
    case damaged, emptyName, noSamples, movie
    var errorDescription: String? {
        switch self {
        case .damaged: "The recording is incomplete or unreadable."
        case .emptyName: "Enter a session name."
        case .noSamples: "This recording has no samples."
        case .movie: "The video encoder couldn’t create the QuickTime movie."
        }
    }
}

// The directory name is always a UUID. A rename only replaces the small
// manifest. Each sample is committed separately so a quit is recoverable.
struct SessionFiles: Sendable {
    let root: URL
    static let local = Self(root: URL.applicationSupportDirectory.appending(path: "Powerline/Recordings"))

    func folder(_ id: UUID) -> URL { root.appending(path: id.uuidString) }
    func manifest(_ id: UUID) -> URL { folder(id).appending(path: "Session.json") }
    func data(_ id: UUID) -> URL { folder(id).appending(path: "Readings.jsonl") }

    func save(_ info: SessionInfo) throws {
        try JSONEncoder().encode(info).write(to: manifest(info.id), options: .atomic)
    }

    func create(_ info: SessionInfo) throws -> FileHandle {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder(info.id), withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            try Data().write(to: data(info.id))
            try save(info)
            return try FileHandle(forWritingTo: data(info.id))
        } catch {
            try? FileManager.default.removeItem(at: folder(info.id))
            throw error
        }
    }

    func rename(_ info: SessionInfo, to title: String) throws -> SessionInfo {
        var changed = info
        changed.title = SessionInfo.clean(title)
        guard !changed.title.isEmpty else { throw SessionError.emptyName }
        try save(changed)
        return changed
    }

    func load(_ info: SessionInfo) throws -> Recording {
        var session = Recording(info: info)
        let bytes = try Data(contentsOf: data(info.id), options: .mappedIfSafe)
        let decoder = JSONDecoder()
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
            if end == bytes.endIndex && (info.length == nil || info.recovered) { break } // torn final write
            let f = try decoder.decode(SessionFrame.self, from: bytes[start..<end])
            guard f.elapsed > (session.frames.last?.elapsed ?? -1), f.elapsed >= 0,
                  f.elapsed < 1e9, f.cores.count <= 1024 else { throw SessionError.damaged }
            session.append(f)
            start = end + 1
        }
        guard let last = session.frames.last else { throw SessionError.noSamples }
        if let length = info.length {
            guard length >= last.elapsed, length < 1e9, session.frames.count == info.count else { throw SessionError.damaged }
        }
        return session
    }

    func list() throws -> (items: [SessionInfo], unreadable: Int) {
        guard FileManager.default.fileExists(atPath: root.path) else { return ([], 0) }
        var items: [SessionInfo] = []
        var unreadable = 0
        for dir in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: dir.lastPathComponent) else { continue }
            do {
                var info = try JSONDecoder().decode(SessionInfo.self, from: Data(contentsOf: manifest(id)))
                guard info.id == id else { throw SessionError.damaged }
                if info.length == nil {
                    let partial = try load(info)
                    info.count = partial.frames.count
                    info.length = max(0.1, partial.length)
                    info.recovered = true
                    try save(info)
                }
                guard let length = info.length, (0..<1e9).contains(length) else { throw SessionError.damaged }
                items.append(info)
            } catch { unreadable += 1 }
        }
        return (items.sorted { $0.started > $1.started }, unreadable)
    }

    func delete(_ id: UUID) throws {
        try FileManager.default.trashItem(at: folder(id), resultingItemURL: nil)
    }
}

actor SessionRecorder {
    private let files: SessionFiles
    private var handle: FileHandle?
    private var history = ProcessorHistory()
    private var inference: InferenceCapture?
    var automaticRates: AutomaticRates? { inference?.automatic }
    private var midpoint: Task<Void, Never>?
    private var pendingRates = [RecordedRate]()
    private var latestInventory: SessionInventory?
    private lazy var ledger = GraphicsLedger()
    private var thermal: ThermalSensors?
    private var neural: NeuralSensor?
    private var lastUptime: Double?
    private var lastDate: Date?
    private var elapsed = 0.0
    private var count = 0
    private var profile = Profile()

    private let home: URL
    init(files: SessionFiles, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.files = files
        self.home = home
    }

    func begin(_ info: SessionInfo, profile: Profile, models: SessionModelInput? = nil) throws -> SessionFrame {
        self.profile = profile
        history = ProcessorHistory()
        thermal = ThermalSensors()
        neural = NeuralSensor()
        lastUptime = nil
        lastDate = nil
        elapsed = 0
        count = 0
        handle = try files.create(info)
        inference = InferenceCapture(home: home, root: files.root.deletingLastPathComponent())
        return try capture(models: models)
    }

    func capture(models: SessionModelInput? = nil) throws -> SessionFrame {
        guard let handle else { throw SessionError.noSamples }
        var power = Sensors.read(profile: profile)
        thermal?.read(into: &power)
        let systemPower = thermal?.systemWatts()
        if let systemPower {
            power.system = systemPower
            power.estimates.remove("system")
        }
        power.memory = MemorySensor.read()
        let sample = ProcessorSample.read(neural: neural)
        let uptime = ProcessInfo.processInfo.systemUptime
        if let lastUptime, let lastDate {
            let dt = uptime - lastUptime
            let wall = sample.date.timeIntervalSince(lastDate)
            // Collapse sleep and clock jumps, and reset both delta counters.
            if dt > 4 || abs(wall - dt) > 1 || wall < 0.45 {
                history = ProcessorHistory()
                elapsed += min(1, max(0.01, dt))
            } else { elapsed += dt }
        }
        lastUptime = uptime
        lastDate = sample.date
        history.add(sample)
        guard let current = history.frames.last else { throw SessionError.noSamples }
        power.gpuUtilization = sample.gpu.utilization
        power.gpu = GPUMemory(counters: sample.gpu, processes: [], overrides: [:])
        var frame = SessionFrame(elapsed: elapsed, power: power, frame: current,
                                 inventory: models?.snapshot(ledger: ledger))
        frame.usesSMCPower = systemPower != nil
        latestInventory = frame.inventory
        frame.generations = inference?.poll(inventory: frame.inventory, input: models, at: sample.date,
                                              elapsed: elapsed, reset: current.newSegment)
        midpoint?.cancel()
        if current.newSegment || models?.inferenceEnabled != true || frame.inventory?.enabled != true {
            pendingRates.removeAll()
        }
        if let inference, inference.sampling {
            pendingRates += inference.rates(at: sample.date, elapsed: elapsed)
            // A second observation between sensor frames keeps the same
            // rolling window as Local Models without doubling hardware polls.
            midpoint = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(500), tolerance: .milliseconds(10)) }
                catch { return }
                await self?.observeMidpoint()
            }
        }
        if !pendingRates.isEmpty { frame.rates = pendingRates }
        pendingRates.removeAll()
        var line = try JSONEncoder().encode(frame)
        line.append(10)
        try handle.write(contentsOf: line)
        count += 1
        return frame
    }

    private func observeMidpoint() {
        guard !Task.isCancelled, let lastUptime, let lastDate, let inference else { return }
        let delta = ProcessInfo.processInfo.systemUptime - lastUptime
        let now = Date.now
        guard (0.48...0.95).contains(delta), abs(now.timeIntervalSince(lastDate) - delta) < 0.2 else { return }
        pendingRates = inference.midpoint(at: now, elapsed: elapsed + delta)
    }

    func finish(_ info: SessionInfo, models: SessionModelInput? = nil) throws -> (SessionInfo, SessionFrame?) {
        let tail = lastUptime.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
        let final = tail >= 0.5 ? try capture(models: models) : nil
        var saved = info
        saved.length = max(0.1, elapsed + (final == nil ? tail : 0))
        saved.count = count
        if final == nil {
            saved.finalGenerations = inference?.poll(inventory: latestInventory, input: models, at: .now,
                                                     elapsed: elapsed + tail, reset: false)
        }
        try handle?.synchronize()
        try handle?.close()
        release()
        try files.save(saved)
        return (saved, final)
    }

    func release() {
        midpoint?.cancel()
        midpoint = nil
        pendingRates.removeAll()
        handle = nil
        inference = nil
        latestInventory = nil
        thermal = nil
        neural = nil
        history = ProcessorHistory()
    }
}
