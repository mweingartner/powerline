import Foundation

/// Powerline only consumes counters. In particular, it never opens the model
/// connection, reads packets, or puts a proxy between a client and a server.
struct RunnerTraffic: Sendable {
    enum Path: String, Hashable, Sendable, Codable { case runner, client }
    struct Key: Hashable, Sendable {
        let server: ModelServer
        let pid: Int32
        let local: UInt16
        let peer: UInt16
        let path: Path
    }
    struct Count: Sendable {
        let input: UInt64
        let packets: UInt64
        let bytes: UInt64
    }
    var rows: [Key: Count] = [:]

    private struct Socket {
        var name: String
        var pid: Int32
        var local: UInt16
        var peer: UInt16?
        var count: Count?
    }

    // Match both sides of the private worker connection. A llama-server used
    // by another program, or a separate Ollama installation, must not count.
    static func parse(_ data: Data, ports: [ModelServer: UInt16]) -> Self {
        let allow = Set(ports.keys.flatMap(names))
        var sockets: [Socket] = []
        var owner: (String, Int32)?
        var columns: (Int, Int, Int)?
        func port(_ endpoint: Substring) -> UInt16? {
            guard let i = endpoint.lastIndex(of: ":"),
                  ["127.0.0.1", "::1", "[::1]", "::ffff:127.0.0.1"].contains(endpoint[..<i]) else { return nil }
            return UInt16(endpoint[endpoint.index(after: i)...])
        }
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard let first = fields.first else { continue }
            if first.isEmpty {
                guard let incoming = fields.firstIndex(of: "bytes_in"),
                      let packets = fields.firstIndex(of: "packets_out"),
                      let bytes = fields.firstIndex(of: "bytes_out") else { return Self() }
                columns = (incoming, packets, bytes)
                continue
            }
            guard first.hasPrefix("tcp4 ") || first.hasPrefix("tcp6 ") else {
                owner = nil
                if let dot = first.lastIndex(of: "."), let pid = Int32(first[first.index(after: dot)...]), pid > 0 {
                    let name = String(first[..<dot])
                    if allow.contains(name) { owner = (name, pid) }
                }
                continue
            }
            guard let (name, pid) = owner, let columns,
                  let split = first.range(of: "<->"), let local = port(first[first.index(first.startIndex, offsetBy: 5)..<split.lowerBound]) else { continue }
            let target = first[split.upperBound...]
            if target == "*:*" {
                sockets.append(Socket(name: name, pid: pid, local: local))
            } else if let peer = port(target), fields.count > max(columns.0, columns.1, columns.2),
                      let input = UInt64(fields[columns.0]), let packets = UInt64(fields[columns.1]),
                      let bytes = UInt64(fields[columns.2]) {
                sockets.append(Socket(name: name, pid: pid, local: local, peer: peer,
                                      count: Count(input: input, packets: packets, bytes: bytes)))
            }
        }

        var result = Self()
        for (server, port) in ports {
            let names = Set(names(server))
            let service = sockets.filter { $0.local == port && names.contains($0.name) && $0.name != "llama-server" }
            let pids = Set(service.map(\.pid))
            guard pids.count == 1, let pid = pids.first else { continue }
            let outgoing = sockets.filter { $0.pid == pid && $0.local != port && $0.peer != nil }
            for socket in sockets where names.contains(socket.name) {
                guard let peer = socket.peer, let count = socket.count else { continue }
                let path: Path
                if socket.pid == pid && socket.local == port {
                    path = .client
                } else {
                    guard socket.pid != pid, outgoing.contains(where: { $0.local == peer && $0.peer == socket.local }) else { continue }
                    path = .runner
                }
                let key = Key(server: server, pid: socket.pid, local: socket.local, peer: peer, path: path)
                result.rows[key] = count
            }
        }
        return result
    }

    static func names(_ server: ModelServer) -> [String] {
        switch server {
        case .ollama: ["ollama", "ollama_llama_server", "ollama_llama_ser"]
        case .studio: ["llmster", "LM Studio", "LM Studio Helper", "llmworker", "llm-worker", "llama-server", "LM Studio Engine"]
        case .chatter: []
        }
    }

    static func sample(ports: [ModelServer: UInt16]) -> Self {
        let processes = Set(ports.keys.flatMap(names))
        guard !processes.isEmpty else { return Self() }
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(filePath: "/usr/bin/nettop")
        task.arguments = ["-L", "1", "-n", "-x", "-m", "tcp", "-t", "loopback", "-J",
                          "packets_in,bytes_in,packets_out,bytes_out"] + processes.sorted().flatMap { ["-p", $0] }
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        do {
            try task.run()
            let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1, execute: timeout)
            defer { timeout.cancel() }
            var data = Data()
            while let part = try pipe.fileHandleForReading.read(upToCount: 65536), !part.isEmpty {
                if data.count + part.count > 512 * 1024 {
                    if task.isRunning { task.terminate() }
                    return Self()
                }
                data.append(part)
            }
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { return Self() }
            return parse(data, ports: ports)
        } catch { return Self() }
    }
}

/// The front-end and the worker can both send one update per output token.
/// Prefer the private worker link. Never add the two sides together.
struct TrafficRates {
    typealias ID = LoadedModel.ID
    typealias Key = RunnerTraffic.Key
    private struct Sample {
        let date: Date
        let count: RunnerTraffic.Count
        let model: ID
    }
    struct Estimate {
        var path: RunnerTraffic.Path
        var rate: Double
        var history: [Double]
        var streams: Int
    }
    private var series: [Key: [Sample]] = [:]
    private(set) var estimates: [ID: Estimate] = [:]
    private(set) var updated = Date.distantPast

    mutating func sample(_ snapshot: RunnerTraffic, models: [LoadedModel], ports: [UInt16: String],
                         studio: Set<String>, formats: [String: RunnerHints.Format] = [:], at now: Date) {
        var retained: [Key: [Sample]] = [:]
        var next = [ID: Estimate]()
        let active = models.filter { $0.id.server == .studio && studio.contains($0.id.instance) }
        var streams = [(Key, ID, Double)]()
        for (key, count) in snapshot.rows {
            var options = models.filter { $0.id.server == key.server }
            if key.server == .ollama && key.path == .runner, let name = ports[key.local] {
                options = options.filter { $0.id.instance == name || $0.id.instance == name + ":latest" }
            } else if key.server == .studio {
                if key.path == .runner {
                    options.removeAll { $0.engine?.hasPrefix("mlx") == true }
                }
                if options.count > 1 && !active.isEmpty {
                    options = options.filter { studio.contains($0.id.instance) }
                }
            }
            guard options.count == 1, let id = options.first?.id else { continue }
            let current = Sample(date: now, count: count, model: id)
            var points = series[key] ?? []
            retained[key] = [current]
            guard let prior = points.last, prior.model == id,
                  (0.2...1.5).contains(now.timeIntervalSince(prior.date)),
                  // A new request, including Powerline's inventory check,
                  // changes the input counter. Start a new baseline.
                  count.input == prior.count.input, count.packets > prior.count.packets,
                  count.bytes > prior.count.bytes else { continue }
            let packets = count.packets - prior.count.packets
            let size = (count.bytes - prior.count.bytes) / packets
            guard (20...8192).contains(size) else { continue }
            points.removeAll { now.timeIntervalSince($0.date) > 1.6 }
            points.append(current)
            retained[key] = points
            // A single burst could just be an HTTP header or a final response.
            guard let first = points.first, points.count >= 3, count.packets - first.count.packets >= 3 else { continue }
            var units = Double(count.packets - first.count.packets)
            if key.path == .client, key.server == .studio, studio.contains(id.instance),
               let format = formats[id.instance] {
                // Node can flush multiple SSE events in one write. Correct
                // modest coalescing only for a known text stream envelope.
                let bytes = Double(count.bytes - first.count.bytes)
                let events = bytes / format.bytesPerEvent(instance: id.instance)
                if events > units && events <= units * 2 { units = events }
            }
            let rate = units / now.timeIntervalSince(first.date)
            streams.append((key, id, rate))
        }
        let internalServers = Set(streams.filter { $0.0.path == .runner }.map { $0.0.server })
        for (key, id, rate) in streams {
            if key.path == .client && internalServers.contains(key.server) { continue }
            var row = next[id] ?? Estimate(path: key.path, rate: 0, history: [], streams: 0)
            row.rate += rate
            row.streams += 1
            next[id] = row
        }
        for (id, var row) in next {
            let trace = estimates[id].flatMap { $0.path == row.path ? $0.history : nil } ?? []
            row.history = Array((trace + [row.rate]).suffix(30))
            next[id] = row
        }
        series = retained
        estimates = next
        updated = now
    }

    mutating func finish(_ id: ID) {
        estimates[id] = nil
        series = series.filter { $0.value.last?.model != id }
    }

    func apply(to results: inout [ID: LiveReading], models: [LoadedModel]) {
        for (id, estimate) in estimates where models.contains(where: { $0.id == id }) {
            var reading = results[id] ?? LiveReading()
            // An explicit counter from an instrumented client always wins.
            guard reading.phase != .generating else { continue }
            if case .prompt = reading.phase { continue }
            reading.phase = .generating
            reading.approximate = true
            reading.automatic = estimate.path
            reading.rate = estimate.rate
            reading.history = estimate.history
            reading.streams = estimate.streams
            results[id] = reading
        }
    }
}

/// Only these two operational log formats identify a model. Discard all
/// other text, including JSON bodies and user-supplied model output.
struct RunnerHints {
    enum Format {
        case native, chat
        // Observed framing for a short text delta on LM Studio 0.1.6
        // headless. OpenAI-style responses include the instance ID twice.
        func bytesPerEvent(instance: String) -> Double {
            switch self {
            case .native: 76
            case .chat: 230 + 2 * Double(instance.utf8.count)
            }
        }
    }
    private(set) var formats: [String: Format] = [:]
    private(set) var ports: [UInt16: String] = [:]
    private var studio: [String: Date] = [:]

    func active(at now: Date) -> Set<String> {
        Set(studio.compactMap { (0...120).contains(now.timeIntervalSince($0.value)) ? $0.key : nil })
    }

    mutating func observe(_ line: String, server: ModelServer, at now: Date, recovering: Bool = false) {
        if server == .ollama, line.hasPrefix("time="), line.contains("starting mlx runner subprocess"),
           let match = line.firstMatch(of: /\ssource=client\.go:\d+ msg="starting mlx runner subprocess" model=([^\s]+) port=(\d+)(?: |$)/),
           let port = UInt16(match.2), port != 0 {
            if ports.count >= 128 { ports.removeAll() }
            ports[port] = String(match.1)
        } else if server == .studio, line.hasPrefix("["), line.contains("][INFO]["),
                  let match = line.firstMatch(of: /^\[\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\]\[INFO\]\[([^\]]+)\] (.*)$/) {
            let name = String(match.1), message = match.2
            if message.hasPrefix("Running ") || message.hasPrefix("Prompt processing progress:") || message == "Streaming response..." {
                var date = now
                if recovering {
                    let stamp = line.dropFirst().prefix(19)
                    let style = Date.ParseStrategy(format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)", locale: Locale(identifier: "en_US_POSIX"), timeZone: .current)
                    guard let start = try? Date(stamp, strategy: style), (0...60).contains(now.timeIntervalSince(start)) else { return }
                    date = start
                }
                if studio.count >= 128 { studio.removeAll(); formats.removeAll() }
                studio[name] = date
                if message.hasPrefix("Running ") {
                    formats[name] = message.hasPrefix("Running api/v1/chat ") ? .native :
                        message.hasPrefix("Running chat completion ") ? .chat : nil
                }
            } else if message.hasPrefix("Finished streaming") || message.hasPrefix("Generated prediction:") ||
                        message.hasPrefix("Client disconnected") {
                studio[name] = nil
                formats[name] = nil
            }
        }
    }
}
