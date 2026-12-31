import Foundation

/// A timed generation or an observed stretch of output on the recording's clock. Never infer a token
/// count or a particular model's activity from device utilization.
struct InferenceRun: Codable, Sendable, Equatable, Identifiable {
    enum Source: String, Codable, Sendable {
        case response, evaluation, mlx, request, sampled
        var label: String {
            switch self {
            case .response: "Client decode average"
            case .evaluation: "Runner decode average"
            case .mlx: "Estimated request average"
            case .request: "Request timing only"
            case .sampled: "Observed output"
            }
        }
    }
    let id: UUID
    let model: LoadedModel.ID
    let start: Double
    let end: Double
    let tokens: Int?
    let rate: Double?
    let source: Source

    var midpoint: Double { (start + end) / 2 }
    var speed: String { Self.speed(rate, source) }
    static func speed(_ rate: Double?, _ source: Source) -> String {
        guard let rate else { return "Rate unavailable" }
        return (source == .mlx ? "≈" : "") + Format.number(rate) + " tok/s"
    }
    var valid: Bool {
        start >= 0 && end > start && end < 1e9 && (rate == nil || (0.000001...1e7).contains(rate ?? 0))
    }
    static func clock(_ time: Double) -> String {
        SessionInfo.clock(time) + "." + String(format: "%02d", Int(time * 100) % 100)
    }
}

/// A narrow schema for local performance messages. Accept numeric metadata
/// only. Do not persist responses, prompts, log lines, or credentials.
struct GenerationMetric: Sendable, Equatable {
    let server: ModelServer
    var model: String?
    let finished: Date
    let seconds: Double
    let tokens: Int?
    let rate: Double?
    let source: InferenceRun.Source

    static func client(_ data: Data) -> Self? {
        struct Report: Decodable {
            let server: ModelServer
            let model: String
            let finished: Double
            let tokens: Int
            let seconds: Double
        }
        guard data.count <= 4096, let r = try? JSONDecoder().decode(Report.self, from: data),
              !r.model.isEmpty, r.model.utf8.count <= 2048, r.tokens > 0, r.tokens <= 100_000_000,
              (0.000001...86400).contains(r.seconds), (0...1e10).contains(r.finished) else { return nil }
        return Self(server: r.server, model: r.model, finished: Date(timeIntervalSince1970: r.finished),
                    seconds: r.seconds, tokens: r.tokens, rate: Double(r.tokens) / r.seconds, source: .response)
    }

    static func match(server: ModelServer, model: String?, in candidates: [SessionInventory.Entry]) -> SessionInventory.Entry? {
        let rows = candidates.filter { $0.id.server == server }
        let matching: [SessionInventory.Entry]
        if let model {
            let exact = rows.filter { $0.id.instance == model }
            matching = exact.isEmpty ? rows.filter {
                $0.name == model || $0.id.key == model || (server == .ollama && $0.name == model + ":latest")
            } : exact
        } else { matching = rows }
        guard matching.count == 1, let row = matching.first else { return nil }
        return row
    }

    func matchedRow(in candidates: [SessionInventory.Entry], now: Date) -> SessionInventory.Entry? {
        guard (-0.15...4).contains(now.timeIntervalSince(finished)), (0.000001...86400).contains(seconds),
              rate.map({ (0.000001...1e7).contains($0) }) ?? true else { return nil }
        return Self.match(server: server, model: model, in: candidates)
    }

    func resolve(in candidates: [SessionInventory.Entry], now: Date, elapsed: Double, since: Double) -> InferenceRun? {
        guard let row = matchedRow(in: candidates, now: now) else { return nil }
        let age = now.timeIntervalSince(finished)
        let end = min(elapsed, elapsed - age)
        // Don't use a complete request's count as a count of tokens in a
        // partial recording. The rate still describes the complete response.
        let clipped = end - seconds < since
        let run = InferenceRun(id: UUID(), model: row.id, start: max(since, end - seconds),
                               end: end, tokens: clipped ? nil : tokens, rate: rate, source: source)
        return run.valid ? run : nil
    }
}

struct PerformanceParser {
    // MLX emits per-request speculative decoding totals just before the
    // completion timing. Do not associate an old, missing or unrelated total.
    private var speculative: (Date, Int)?

    static func duration(_ raw: Substring) -> Double? {
        for (unit, scale) in [("ms", 1e-3), ("µs", 1e-6), ("us", 1e-6), ("ns", 1e-9), ("s", 1.0)] where raw.hasSuffix(unit) {
            let time = raw.dropLast(unit.count)
            let parts = time.split(separator: "m", omittingEmptySubsequences: false)
            guard let sec = parts.last.flatMap({ Double($0) }), sec.isFinite && sec >= 0 else { return nil }
            if parts.count == 1 { return sec * scale }
            if parts.count == 2, unit == "s", let minutes = Int(parts[0]), minutes >= 0 {
                return Double(minutes) * 60 + sec
            }
        }
        return nil
    }

    mutating func consume(_ line: String, server: ModelServer, now: Date) -> GenerationMetric? {
        guard line.utf8.count <= 8192 else { return nil }
        if server == .ollama, line.hasPrefix("time="),
           line.contains("speculative decode stats") || line.contains("path=/v1/completions ") {
            let parts = line.split(separator: " ")
            func value(_ field: String) -> Substring? {
                parts.first { $0.hasPrefix(field + "=") }?.dropFirst(field.count + 1)
            }
            guard let raw = value("time"),
                  let finish = try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                  abs(now.timeIntervalSince(finish)) < 4 else { return nil }
            if line.contains("source=speculate_stats.go:"), line.contains("speculative decode stats") {
                speculative = nil
                if let iterations = value("iterations").flatMap({ Int($0) }), (1...100_000_000).contains(iterations),
                   let accepted = value("accepted").flatMap({ Int($0) }), (0...100_000_000).contains(accepted) {
                    speculative = (finish, iterations + accepted)
                }
                return nil
            }
            defer { speculative = nil }
            guard line.contains("source=server.go:"), line.contains("msg=ServeHTTP method=POST path=/v1/completions "),
                  line.contains("status=\"200 OK\""), let rawDuration = value("took"),
                  let seconds = Self.duration(rawDuration), seconds > 0 else { return nil }
            let count = speculative.flatMap { (0...0.25).contains(finish.timeIntervalSince($0.0)) ? $0.1 : nil }
            return GenerationMetric(server: server, finished: finish, seconds: seconds, tokens: count,
                                    rate: count.map { Double($0) / seconds }, source: count == nil ? .request : .mlx)
        }
        // llama.cpp prints separate prompt-eval and output-eval lines.
        // Only the latter measures generated tokens. Avoid arbitrary chat text.
        guard line.contains("eval time"), !line.contains("prompt eval"),
              line.contains("llama_perf_context_print:") || line.contains("print_timing") || line.contains("llama_print_timings:"),
              let match = line.firstMatch(of: /eval time\s*=\s*([0-9.]+)\s+ms\s*\/\s*(\d+)\s+(?:runs|tokens)\s*\(/),
              let ms = Double(match.1), ms > 0, let count = Int(match.2), (1...100_000_000).contains(count) else { return nil }
        return GenerationMetric(server: server, finished: now, seconds: ms / 1000, tokens: count,
                                rate: Double(count) * 1000 / ms, source: .evaluation)
    }
}

struct InferenceTimeline {
    let runs: [InferenceRun]
    let byModel: [LoadedModel.ID: [InferenceRun]]
    let rates: [LoadedModel.ID: PlaybackRates]

    init(_ session: Recording) {
        var all = session.frames.flatMap { $0.generations ?? [] }
        all += session.info.finalGenerations ?? []
        // When both the client and the runtime report one response, prefer
        // the client's explicit model and decode time over the log timing.
        let clients = Dictionary(grouping: all.filter { $0.source == .response }, by: \.model)
        let completed = all.filter { run in
            guard run.valid, run.end <= session.length + 0.01 else { return false }
            if run.source == .response { return true }
            return clients[run.model]?.contains { abs($0.end - run.end) < 0.35 && $0.start < run.end } != true
        }.sorted { $0.start < $1.start }
        let grouped = Dictionary(grouping: completed, by: \.model)
        let points = PlaybackRates.collect(session)
        rates = points.mapValues { series in
            PlaybackRates(series, runs: series.first.flatMap { grouped[$0.sample.model] } ?? [])
        }
        runs = (completed + rates.values.flatMap(\.observed)).sorted { $0.start < $1.start }
        byModel = Dictionary(grouping: runs, by: \.model)
    }

    static func current(_ runs: [InferenceRun], at time: Double) -> InferenceRun? {
        var low = 0, high = runs.count
        while low < high {
            let mid = (low + high) / 2
            if runs[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        return runs[..<low].last { $0.end > time }
    }
}
