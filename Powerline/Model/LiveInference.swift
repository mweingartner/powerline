import Foundation

/// A cumulative count from one client stream. A chunk may contain part of
/// a token or multiple tokens, so chunk-based counts always stay approximate.
struct StreamTick: Decodable, Sendable {
    let server: ModelServer
    let model: String
    let stream: UUID
    let at: Double
    let count: Int
    let approximate: Bool
    let ended: Bool

    static func decode(_ data: Data) -> Self? {
        guard data.count <= 4096, let t = try? JSONDecoder().decode(Self.self, from: data),
              !t.model.isEmpty, t.model.utf8.count <= 2048, (0...1e10).contains(t.at),
              (0...100_000_000).contains(t.count), t.ended || t.count > 0 else { return nil }
        return t
    }
}

enum InferenceEvent: Sendable {
    case stream(StreamTick)
    case finished(GenerationMetric)
    case prompt(Int, Int, Date), decoding(Date), stopped

    // The MLX runner prefills all but the final prompt token. It does not
    // emit live output counts. Keep this phase separate from measured rates.
    static func mlx(_ line: String, now: Date, maxAge: Double = 3) -> Self? {
        guard line.hasPrefix("time="), line.contains("source=pipeline.go:") ||
                line.contains("path=/v1/completions ") || line.contains("stopping MLX runner") || line.contains("starting mlx runner subprocess"),
              let stamp = line.split(separator: " ", maxSplits: 1).first?.dropFirst(5),
              let date = try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
              (-0.15...maxAge).contains(now.timeIntervalSince(date)) else { return nil }
        if line.contains("source=server.go:"), line.contains("msg=ServeHTTP method=POST path=/v1/completions ") { return .stopped }
        if line.contains("source=client.go:"), line.contains("msg=\"starting mlx runner subprocess\"") { return .stopped }
        if line.contains("source=runner.go:"), line.contains("msg=\"stopping MLX runner\"") { return .stopped }
        guard let result = line.firstMatch(of: /\ssource=pipeline\.go:\d+ msg="Prompt processing progress" processed=(\d+) total=(\d+)(?: |$)/),
              let done = Int(result.1), let total = Int(result.2), total > 0, done <= total else { return nil }
        return done >= total - 1 ? .decoding(date) : .prompt(done, total, date)
    }
}

struct LiveReading: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case loaded, prompt(Int, Int), decoding, generating
        var label: String {
            switch self {
            case .loaded: "Loaded"
            case .prompt: "Processing prompt"
            case .decoding, .generating: "Generating"
            }
        }
    }
    var phase: Phase = .loaded
    var rate: Double?
    var approximate = false
    var automatic: RunnerTraffic.Path?
    var history: [Double] = []
    var streams = 0
    var last: GenerationMetric?

    var rateText: String? {
        rate.map { (approximate ? "≈" : "") + Format.number($0) + " tok/s" }
    }
}

struct LiveInferenceState {
    typealias ID = LoadedModel.ID
    private struct Stream {
        let id: ID
        var samples = [StreamTick]()
        var latest: Double { samples.last?.at ?? 0 }
        mutating func add(_ tick: StreamTick) {
            if let prior = samples.last {
                guard prior.at < tick.at, prior.count < tick.count else { return }
                if tick.at - prior.at > 2 { samples.removeAll() }
            }
            samples.append(tick)
            samples.removeAll { tick.at - $0.at > 1.5 }
            if samples.count > 32 { samples.removeFirst(samples.count - 32) }
        }

        var rate: Double? {
            guard let a = samples.first, let b = samples.last, b.at - a.at >= 0.35 else { return nil }
            return Double(b.count - a.count) / (b.at - a.at)
        }
    }

    private var streams = [UUID: Stream]()
    private var completed = [ID: GenerationMetric]()
    private var pending = [(date: Date, event: InferenceEvent)]()
    private var history = [ID: (latest: Double, rates: [Double])]()
    private var runner: (id: ID, phase: LiveReading.Phase, date: Date)?
    private var previous = [SessionInventory.Entry]()
    private var lastPoll: Date?

    mutating func update(_ events: [InferenceEvent], inventory: SessionInventory, at now: Date) -> [ID: LiveReading] {
        if let lastPoll, !(0...4).contains(now.timeIntervalSince(lastPoll)) { self = Self() }
        lastPoll = now
        let time = now.timeIntervalSince1970
        let rows = inventory.entries.filter { inventory.enabled && inventory.reporting.contains($0.id.server) }
        let loaded = Set(rows.map(\.id))
        let candidates = rows + previous.filter { !loaded.contains($0.id) }
        previous = rows
        let mlx = GenerationMetric.match(server: .ollama, model: nil, in: candidates)?.id
        if let r = runner, r.id != mlx || !loaded.contains(r.id) || now.timeIntervalSince(r.date) > 90 { runner = nil }
        streams = streams.filter { loaded.contains($0.value.id) && time - $0.value.latest <= 2 }
        completed = completed.filter { loaded.contains($0.key) }

        // A cold model's first activity can precede its first /api/ps reply.
        // Keep only a short, bounded queue, never crossing a known unload.
        let batch = pending.filter { now.timeIntervalSince($0.date) <= 1.5 } + events.map { (date: now, event: $0) }
        pending.removeAll(keepingCapacity: true)
        for item in batch {
            let server: ModelServer
            switch item.event {
            case .stream(let tick): server = tick.server
            case .finished(let metric): server = metric.server
            default: server = .ollama
            }
            if !candidates.contains(where: { $0.id.server == server }) && inventory.reporting.contains(server) {
                if pending.count < 256 { pending.append(item) }
                continue
            }
            switch item.event {
            case .stream(let tick):
                guard (-0.15...2).contains(time - tick.at),
                      let row = GenerationMetric.match(server: tick.server, model: tick.model, in: rows),
                      streams[tick.stream].map({ $0.id == row.id }) ?? true else { continue }
                if runner?.id == row.id { runner = nil }
                if tick.ended {
                    streams[tick.stream] = nil
                } else if streams.count < 256 || streams[tick.stream] != nil {
                    streams[tick.stream, default: Stream(id: row.id)].add(tick)
                }
            case .finished(let metric):
                if metric.server == .ollama && metric.model == nil { runner = nil }
                guard let id = metric.matchedRow(in: candidates, now: now)?.id, loaded.contains(id) else { continue }
                if runner?.id == id { runner = nil }
                if let prior = completed[id] {
                    let delta = metric.finished.timeIntervalSince(prior.finished)
                    if abs(delta) < 0.4, prior.source != metric.source {
                        if prior.source == .response { continue }
                    } else if delta < 0 { continue }
                }
                completed[id] = metric
            case .prompt(let done, let total, let started):
                if let mlx, loaded.contains(mlx) { runner = (mlx, .prompt(done, total), started) }
            case .decoding(let started):
                if let mlx, loaded.contains(mlx) { runner = (mlx, .decoding, started) }
            case .stopped:
                runner = nil
            }
        }

        var result = [ID: LiveReading]()
        for (id, summary) in completed {
            result[id] = LiveReading(last: summary)
        }
        if let runner { result[runner.id, default: LiveReading()].phase = runner.phase }
        let groups = Dictionary(grouping: streams.values, by: \.id)
        history = history.filter { groups[$0.key] != nil }
        for (id, group) in groups {
            if runner?.id == id { runner = nil }
            var row = result[id] ?? LiveReading()
            row.streams = group.count
            row.phase = .generating
            let rates = group.compactMap(\.rate)
            if rates.count == group.count, let latest = group.map(\.latest).max(), group.allSatisfy({ time - $0.latest < 1.25 }) {
                let total = rates.reduce(0, +)
                row.rate = total
                row.approximate = group.contains { $0.samples.contains(where: \.approximate) }
                if history[id]?.latest != latest {
                    history[id] = (latest, Array(((history[id]?.rates ?? []) + [total]).suffix(30)))
                }
                row.history = history[id]?.rates ?? []
            }
            result[id] = row
        }
        return result
    }
}

// The recorder always starts a fresh window. While recording, the live
// panel can reuse its latest sample without running a second counter poll.
struct AutomaticRates: Sendable {
    private(set) var traffic = TrafficRates()
    private var monitoredPorts = [ModelServer: UInt16]()

    mutating func update(models: [LoadedModel], ports: [ModelServer: UInt16], channels: PerformanceChannels,
                         events: [InferenceEvent], inventory: SessionInventory, at now: Date,
                         recording: AutomaticRates? = nil,
                         read: ([ModelServer: UInt16]) -> RunnerTraffic = RunnerTraffic.sample) {
        if ports != monitoredPorts {
            monitoredPorts = ports
            traffic = TrafficRates()
        }
        guard !ports.isEmpty else { return }
        if let recording, recording.monitoredPorts == ports,
           (0..<0.85).contains(now.timeIntervalSince(recording.traffic.updated)) {
            if recording.traffic.updated != traffic.updated { traffic = recording.traffic }
        } else if !(0..<0.48).contains(now.timeIntervalSince(traffic.updated)) {
            let snapshot = read(ports)
            traffic.sample(snapshot, models: models, ports: channels.ollamaPorts,
                           studio: channels.studioInstances(at: now), formats: channels.studioFormats, at: now)
        }
        for event in events {
            switch event {
            case .finished(let metric):
                if let row = metric.matchedRow(in: inventory.entries, now: now) { traffic.finish(row.id) }
            case .stream(let tick):
                if let row = GenerationMetric.match(server: tick.server, model: tick.model, in: inventory.entries) {
                    traffic.finish(row.id)
                }
            case .stopped, .prompt:
                for row in models where row.id.server == .ollama { traffic.finish(row.id) }
            case .decoding: break
            }
        }
    }
}

/// Owned by the Local Models view. All I/O is off the main actor, and no
/// readings from this monitor are written to disk.
actor LiveInferenceSensor {
    private var state = LiveInferenceState()
    private var automatic = AutomaticRates()
    private let channels: PerformanceChannels

    init(home: URL, root: URL) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        channels = PerformanceChannels(home: home, root: root, activity: true)
    }

    func poll(inventory: SessionInventory, logs: Set<ModelServer>, at now: Date = .now,
              models: [LoadedModel] = [], ports: [ModelServer: UInt16] = [:],
              recording: AutomaticRates? = nil) -> [LoadedModel.ID: LiveReading] {
        let events = channels.poll(servers: logs, at: now)
        var output = state.update(events, inventory: inventory, at: now)
        automatic.update(models: models, ports: ports, channels: channels, events: events, inventory: inventory,
                         at: now, recording: recording)
        automatic.traffic.apply(to: &output, models: models)
        return output
    }
}
