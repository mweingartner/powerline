import Foundation
import Darwin

// Each consumer has independent log cursors and its own FIFO. Live monitoring
// must never drain a report intended for a recording or move its log offset.
private final class PerformanceTail {
    private let url: URL
    private var file: FileHandle?
    private var inode: ino_t = 0
    private var pending = Data()
    private var started = false
    private var parser = PerformanceParser()
    private(set) var hints = RunnerHints()

    init(url: URL) { self.url = url }

    func poll(server: ModelServer, at now: Date, activity: Bool) -> [InferenceEvent] {
        var state = stat()
        guard lstat(url.path, &state) == 0, state.st_mode & S_IFMT == S_IFREG, state.st_uid == getuid() else {
            file = nil
            return []
        }
        do {
            if file == nil || state.st_ino != inode {
                let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                guard fd >= 0 else { return [] }
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_ino == state.st_ino, info.st_uid == getuid(),
                      info.st_mode & S_IFMT == S_IFREG else { close(fd); return [] }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                file = handle
                inode = info.st_ino
                pending.removeAll()
                parser = PerformanceParser()
                hints = RunnerHints()
                if !started {
                    let end = try handle.seekToEnd()
                    started = true
                    // Record can start halfway through a request. Recover only
                    // routing hints for the recorder, never old rates or events.
                    guard end > 0 else { return [] }
                    let length = min(end, 64 * 1024)
                    try handle.seek(toOffset: end - length)
                    let recent = try handle.read(upToCount: Int(length)) ?? Data()
                    var phase: InferenceEvent?
                    for line in recent.split(separator: 10) where line.count <= 8192 {
                        let text = String(decoding: line, as: UTF8.self)
                        hints.observe(text, server: server, at: now, recovering: true)
                        if activity, server == .ollama, let event = InferenceEvent.mlx(text, now: now, maxAge: 60) { phase = event }
                    }
                    return phase.map { [$0] } ?? []
                }
            }
            guard let file else { return [] }
            let offset = try file.offset()
            if offset > UInt64(state.st_size) || UInt64(state.st_size) - offset > 512 * 1024 {
                try file.seekToEnd()
                pending.removeAll()
                parser = PerformanceParser()
                hints = RunnerHints()
                return []
            }
            guard let bytes = try file.read(upToCount: 512 * 1024) else { return [] }
            pending.append(bytes)
            var result = [InferenceEvent]()
            while let end = pending.firstIndex(of: 10) {
                let line = pending[..<end]
                if line.count <= 8192 {
                    let text = String(decoding: line, as: UTF8.self)
                    hints.observe(text, server: server, at: now)
                    if var metric = parser.consume(text, server: server, now: now) {
                        if activity && server == .studio {
                            let names = hints.active(at: now)
                            if names.count == 1 { metric.model = names.first }
                        }
                        result.append(.finished(metric))
                    } else if server == .ollama, let event = InferenceEvent.mlx(text, now: now) {
                        result.append(event)
                    }
                }
                pending = pending[pending.index(after: end)...]
            }
            if pending.count > 8192 { pending.removeAll() }
            return result
        } catch { file = nil; return [] }
    }
}

/// An optional, same-user, local statistics channel for clients with access
/// to the actual response counters. No listener, traffic interception or
/// persistent input file. A failed writer cannot hold up the sensor task.
private final class PerformancePipe {
    let url: URL
    let fd: Int32
    let inode: ino_t
    private var pending = Data()

    init?(url: URL) {
        self.url = url
        guard mkfifo(url.path, 0o600) == 0 || errno == EEXIST else { return nil }
        var initial = stat()
        guard lstat(url.path, &initial) == 0, initial.st_mode & S_IFMT == S_IFIFO,
              initial.st_uid == getuid(), initial.st_mode & 0o077 == 0 else { return nil }
        let descriptor = open(url.path, O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_ino == initial.st_ino, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFIFO, info.st_mode & 0o077 == 0 else {
            close(descriptor)
            return nil
        }
        fd = descriptor
        inode = info.st_ino
    }

    deinit {
        close(fd)
        var info = stat()
        if lstat(url.path, &info) == 0 && info.st_ino == inode && info.st_mode & S_IFMT == S_IFIFO {
            unlink(url.path)
        }
    }

    func poll(activity: Bool) -> [InferenceEvent] {
        var result = [InferenceEvent]()
        var bytes = [UInt8](repeating: 0, count: 8192)
        for _ in 0..<8 {
            let count = read(fd, &bytes, bytes.count)
            if count <= 0 { break }
            pending.append(contentsOf: bytes.prefix(count))
            while let end = pending.firstIndex(of: 10) {
                let data = pending[..<end]
                if activity, let tick = StreamTick.decode(data) {
                    result.append(.stream(tick))
                } else if let value = GenerationMetric.client(data) {
                    result.append(.finished(value))
                }
                pending = pending[pending.index(after: end)...]
            }
            if pending.count > 4096 { pending.removeAll() }
        }
        return result
    }
}

final class PerformanceChannels {
    private let activity: Bool
    private let home: URL
    private let pipeURL: URL
    private var pipe: PerformancePipe?
    private var tails: [ModelServer: PerformanceTail] = [:]
    private var studioFile: URL?
    private var scanDate = Date.distantPast
    init(home: URL, root: URL, activity: Bool) {
        self.home = home
        self.activity = activity
        pipeURL = root.appending(path: activity ? "LiveInference.pipe" : "Inference.pipe")
    }

    private func log(_ server: ModelServer, now: Date) -> URL? {
        switch server {
        case .ollama: return home.appending(path: ".ollama/logs/server.log")
        case .chatter: return nil
        case .studio:
            if now.timeIntervalSince(scanDate) >= 3 {
                scanDate = now
                let dir = home.appending(path: ".lmstudio/server-logs")
                let month = Calendar.current.dateComponents([.year, .month], from: now)
                let subdir = dir.appending(path: String(format: "%04d-%02d", month.year ?? 0, month.month ?? 0))
                let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
                var newest: (URL, Date)?
                for folder in [dir, subdir] {
                    let files = try? FileManager.default.contentsOfDirectory(at: folder,
                        includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
                    for file in files ?? [] where file.pathExtension == "log" {
                        guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                              let date = values.contentModificationDate, date > (newest?.1 ?? .distantPast) else { continue }
                        newest = (file, date)
                    }
                }
                if studioFile != newest?.0 { tails[.studio] = nil; studioFile = newest?.0 }
            }
            return studioFile
        }
    }

    var ollamaPorts: [UInt16: String] { tails[.ollama]?.hints.ports ?? [:] }
    var studioFormats: [String: RunnerHints.Format] { tails[.studio]?.hints.formats ?? [:] }
    func studioInstances(at now: Date) -> Set<String> { tails[.studio]?.hints.active(at: now) ?? [] }

    func poll(servers: Set<ModelServer>, at now: Date) -> [InferenceEvent] {
        if pipe == nil { pipe = PerformancePipe(url: pipeURL) }
        var metrics = pipe?.poll(activity: activity) ?? []
        for server in [ModelServer.ollama, .studio] {
            guard servers.contains(server), let path = log(server, now: now) else {
                tails[server] = nil
                continue
            }
            if tails[server] == nil { tails[server] = PerformanceTail(url: path) }
            metrics += tails[server]?.poll(server: server, at: now, activity: activity) ?? []
        }
        return metrics
    }
}

final class InferenceCapture {
    private let home: URL
    private let root: URL
    private var channels: PerformanceChannels?
    private var previous: SessionInventory?
    private var since: Double = 0
    private(set) var automatic = AutomaticRates()
    private var models = [LoadedModel]()
    private var ports = [ModelServer: UInt16]()
    private var events = [InferenceEvent]()
    private var pending = [InferenceEvent]()
    private var logs = Set<ModelServer>()

    var sampling: Bool { !ports.isEmpty }

    func rates(at now: Date, elapsed: Double,
               read: ([ModelServer: UInt16]) -> RunnerTraffic = RunnerTraffic.sample) -> [RecordedRate] {
        guard sampling, let channels, let previous else { return [] }
        let before = automatic.traffic.updated
        automatic.update(models: models, ports: ports, channels: channels, events: events,
                         inventory: previous, at: now, read: read)
        events.removeAll()
        guard automatic.traffic.updated != before else { return [] }
        return automatic.traffic.estimates.map { id, estimate in
            RecordedRate(model: id, elapsed: elapsed, rate: estimate.rate, path: estimate.path)
        }
    }

    // Consume completions before sampling the connection, including between
    // hardware frames. Retain them for attribution when the inventory arrives.
    func midpoint(at now: Date, elapsed: Double) -> [RecordedRate] {
        guard sampling, let channels else { return [] }
        events = channels.poll(servers: logs, at: now)
        pending = events
        return rates(at: now, elapsed: elapsed)
    }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, root: URL) {
        self.home = home
        self.root = root
    }

    func poll(inventory: SessionInventory?, input: SessionModelInput?, at now: Date,
              elapsed: Double, reset: Bool) -> [InferenceRun]? {
        guard let input, let inventory, inventory.enabled, input.inferenceEnabled else {
            channels = nil
            previous = nil
            ports.removeAll()
            models.removeAll()
            events.removeAll()
            pending.removeAll()
            automatic = AutomaticRates()
            return nil
        }
        let fresh = previous == nil || reset
        if fresh || ports != input.ratePorts { automatic = AutomaticRates() }
        ports = input.ratePorts
        models = input.inventories.values.flatMap { $0 }
        if fresh {
            channels = nil
            channels = PerformanceChannels(home: home, root: root, activity: false)
            since = elapsed
            previous = nil
        }
        logs = input.performanceLogs
        events = channels?.poll(servers: logs, at: now) ?? []
        defer { previous = inventory; pending.removeAll() }
        guard !fresh else { return nil }
        let candidates = inventory.entries + (previous?.entries ?? []).filter { inventory.entry($0.id) == nil }
        let runs = (pending + events).compactMap { event -> InferenceRun? in
            guard case .finished(let metric) = event, inventory.reporting.contains(metric.server) else { return nil }
            return metric.resolve(in: candidates, now: now, elapsed: elapsed, since: since)
        }
        return runs.isEmpty ? nil : runs
    }
}
