import Foundation

/// An inventory is scoped to one recording frame. An empty successful reply
/// proves absence. Neither a failed request nor privacy opt-out does.
struct SessionInventory: Codable, Equatable, Sendable {
    struct Entry: Codable, Identifiable, Equatable, Sendable {
        let id: LoadedModel.ID
        let name: String
        let bytes: UInt64?
        let source: ModelRecord.Source

        var title: String { id.instance == name || id.instance.isEmpty ? name : "\(name) · \(id.instance)" }
        var amount: String { (source == .worker ? "≈" : "") + GPUMemory.text(bytes) }
        var attribution: String {
            switch source {
            case .worker: "Worker estimate"
            case .reported: "Server reported"
            case .unknown: "GPU memory unknown"
            }
        }
    }

    let enabled: Bool
    let reporting: [ModelServer]
    let entries: [Entry]
    static let disabled = Self(enabled: false, reporting: [], entries: [])

    func entry(_ id: LoadedModel.ID) -> Entry? { entries.first { $0.id == id } }

    func state(_ id: LoadedModel.ID) -> String {
        if !enabled { return "Recording off" }
        if !reporting.contains(id.server) { return "No reading" }
        return entry(id)?.amount ?? "Not loaded"
    }

    var summary: String {
        if !enabled { return "Model recording off" }
        if reporting.isEmpty { return "No server readings" }
        if entries.isEmpty { return "No models loaded" }
        return "\(entries.count) loaded"
    }
}

// Only the resulting SessionInventory is serialized. Connections, credentials,
// process identities and the rest of the server payload stay in memory.
struct SessionModelInput: Sendable {
    var inventories: [ModelServer: [LoadedModel]] = [:]
    var footprints = ModelFootprints()
    var customWorkers: Set<GPUProcessID> = []
    var enabled = true
    var readProcesses = true
    var inferenceEnabled = false
    var performanceLogs: Set<ModelServer> = []
    var ratePorts: [ModelServer: UInt16] = [:]
    static let disabled = Self(enabled: false)

    func snapshot(workers: [GPUProcess]) -> SessionInventory {
        guard enabled else { return .disabled }
        let reporting = ModelServer.allCases.filter { inventories[$0] != nil }
        var entries = [SessionInventory.Entry]()
        for server in reporting {
            guard let rows = inventories[server] else { continue }
            let matching = workers.filter {
                $0.modelServer == server || (server == .studio && $0.modelServer == nil && customWorkers.contains($0.id))
            }
            for row in rows {
                let proxy = footprints.worker(for: row, models: rows, workers: matching)?.bytes
                let source: ModelRecord.Source = row.gpuBytes != nil ? .reported : proxy != nil ? .worker : .unknown
                entries.append(.init(id: row.id, name: row.name, bytes: row.gpuBytes ?? proxy, source: source))
            }
        }
        return SessionInventory(enabled: true, reporting: reporting, entries: entries)
    }

    // Normal process samples may be 30 seconds apart. Refresh only model
    // workers here so a recording never replays an old process counter.
    func snapshot(ledger: GraphicsLedger?) -> SessionInventory {
        guard enabled, readProcesses, let ledger,
              inventories.contains(where: { $0.key != .ollama && $0.value.contains { $0.gpuBytes == nil } })
        else { return snapshot(workers: []) }
        var pids = [pid_t](repeating: 0, count: max(2048, Int(proc_listallpids(nil, 0)) + 256))
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        var workers = [GPUProcess]()
        var buffer = [CChar](repeating: 0, count: 1024)
        for pid in pids.prefix(max(0, count)) where pid > 0 {
            let length = proc_name(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { continue }
            let name = String(decoding: buffer.prefix(Int(length)).prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            guard GPUProcess.server(for: name) != nil || customWorkers.contains(where: { $0.pid == pid }),
                  let start = ProcessSampler.resources(pid)?.ri_proc_start_abstime else { continue }
            let bytes = ledger.bytes(pid: pid)
            guard ProcessSampler.resources(pid)?.ri_proc_start_abstime == start else { continue }
            workers.append(GPUProcess(id: GPUProcessID(pid: pid, start: start), name: name, bytes: bytes))
        }
        return snapshot(workers: workers)
    }
}

/// Rebuild transitions from adjacent recorded snapshots using the playback
/// clock. A movie keeps the same timing even after sleep or a wall clock jump.
struct SessionModelTimeline: Sendable {
    struct Change: Identifiable, Sendable {
        enum Kind: String, Sendable {
            case present = "Already loaded", seen = "First seen", loaded = "Loaded"
            case unloaded = "Unloaded", gap = "Reading interrupted", memory = "Memory changed"
        }
        let time: Double
        let kind: Kind
        let entry: SessionInventory.Entry?
        var id: Double { time }
    }

    struct Track: Identifiable, Sendable {
        let id: LoadedModel.ID
        var title: String
        var changes = [Change]()
        var peak: Change?
        var transitions: [Change] { changes.filter { $0.kind != .memory } }

        mutating func append(_ change: Change) {
            changes.append(change)
            if let bytes = change.entry?.bytes, peak == nil || bytes > (peak?.entry?.bytes ?? 0) {
                peak = change
            }
        }
    }

    let tracks: [Track]

    init(_ session: Recording) {
        let frames = session.frames
        var rows = [LoadedModel.ID: Track]()
        var previous: SessionInventory?
        for f in frames {
            let now = f.inventory
            let continuous = !f.reading.newSegment
            for old in previous?.entries ?? [] where now?.entry(old.id) == nil {
                let confirmed = continuous && now?.reporting.contains(old.id.server) == true
                rows[old.id]?.append(.init(time: f.elapsed, kind: confirmed ? .unloaded : .gap, entry: nil))
            }
            for entry in now?.entries ?? [] {
                let id = entry.id
                let kind: Change.Kind
                if continuous, let old = previous?.entry(id) {
                    guard old != entry else { continue }
                    kind = .memory
                } else if continuous && previous?.reporting.contains(id.server) == true {
                    kind = .loaded
                } else {
                    kind = f.elapsed == 0 ? .present : .seen
                }
                rows[id, default: Track(id: id, title: entry.title)].append(.init(time: f.elapsed, kind: kind, entry: entry))
            }
            previous = now
        }
        let counts = Dictionary(grouping: rows.values) { $0.id.server.rawValue + "/" + $0.title }
        tracks = rows.values.map { row in
            var result = row
            if counts[row.id.server.rawValue + "/" + row.title, default: []].count > 1 {
                result.title += " · " + row.id.key.replacingOccurrences(of: "sha256:", with: "").prefix(10)
            }
            return result
        }.sorted {
            ($0.changes.first?.time ?? 0, $0.title, $0.id.server.rawValue, $0.id.key) <
            ($1.changes.first?.time ?? 0, $1.title, $1.id.server.rawValue, $1.id.key)
        }
    }
}
