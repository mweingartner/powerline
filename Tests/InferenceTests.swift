import Foundation
import Testing
import AVFoundation
@testable import Powerline

struct InferenceTests {
    private let ollama = LoadedModel.ID(server: .ollama, key: "digest", instance: "model:latest")
    private let stamp = "2026-12-30T11:51:49.362-08:00"
    private var now: Date { try! Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
    private var summary: String {
        "time=\(stamp) level=INFO source=speculate_stats.go:62 msg=\"speculative decode stats\" iterations=153 drafted=859 accepted=797 acceptance=0.93"
    }
    private var response: String {
        "time=\(stamp) level=INFO source=server.go:295 msg=ServeHTTP method=POST path=/v1/completions took=3.392460917s status=\"200 OK\""
    }
    private var inventory: SessionInventory {
        SessionInventory(enabled: true, reporting: [.ollama],
                         entries: [.init(id: ollama, name: "model:latest", bytes: 90, source: .reported)])
    }

    @Test func useOnlyValidSystemPower() {
        for watts in [Double.nan, .infinity, 0, -1, 1e9] {
            #expect(!ThermalSensors.validSystemPower(watts))
        }
        #expect(ThermalSensors.validSystemPower(72.25))
    }

    @Test func mlxTimingBoundToNearbyCompletion() throws {
        var parser = PerformanceParser()
        #expect(parser.consume(summary, server: .ollama, now: now) == nil)
        let metricReading = parser.consume(response, server: .ollama, now: now)
        let metric = try #require(metricReading)
        #expect(metric.tokens == 950)
        #expect(metric.source == .mlx)
        #expect(abs((metric.rate ?? 0) - 950 / 3.392460917) < 0.001)
        let nextReading = parser.consume(response, server: .ollama, now: now)
        let next = try #require(nextReading)
        #expect(next.rate == nil && next.source == .request)
        #expect(parser.consume(response, server: .ollama, now: now.addingTimeInterval(8)) == nil)
        #expect(parser.consume(response.replacingOccurrences(of: "200 OK", with: "499 Cancelled"), server: .ollama, now: now) == nil)
        #expect(PerformanceParser.duration("1m25.5s") == 85.5)
        #expect(PerformanceParser.duration("220ms") == 0.22)
        #expect(PerformanceParser.duration("-200s") == nil)
    }

    @Test func skipPromptTokenRatesAndMalformedStats() throws {
        var parser = PerformanceParser()
        let line = "llama_perf_context_print:        eval time =   1500.00 ms /    60 runs   (25.00 ms per token, 40.00 tokens per second)"
        let metricReading = parser.consume(line, server: .studio, now: now)
        let metric = try #require(metricReading)
        #expect(metric.rate == 40 && metric.source == .evaluation)
        #expect(parser.consume(line.replacingOccurrences(of: "eval time", with: "prompt eval time"), server: .studio, now: now) == nil)
        #expect(parser.consume("eval time = 10 ms / 150 tokens (12)", server: .studio, now: now) == nil)
        #expect(parser.consume(line.replacingOccurrences(of: "1500.00", with: "0"), server: .studio, now: now) == nil)
    }

    @Test func modelAttributionAndNoAmbiguousAssignments() throws {
        var parser = PerformanceParser()
        let metricReading = parser.consume(response, server: .ollama, now: now)
        let metric = try #require(metricReading)
        let other = SessionInventory.Entry(id: .init(server: .ollama, key: "other", instance: "another"),
                                           name: "another", bytes: nil, source: .unknown)
        let two = inventory.entries + [other]
        #expect(metric.resolve(in: two, now: now, elapsed: 10, since: 0) == nil)
        let json = Data("""
        {"server":"Ollama","model":"model","finished":\(now.timeIntervalSince1970),"tokens":124,"seconds":2}
        """.utf8)
        let named = try #require(GenerationMetric.client(json))
        let run = try #require(named.resolve(in: two, now: now, elapsed: 10, since: 9))
        #expect(run.model == ollama && run.start == 9 && run.end == 10)
        #expect(run.rate == 62 && run.source == .response)
        #expect(named.resolve(in: [other], now: now, elapsed: 10, since: 0) == nil)
        #expect(GenerationMetric.client(Data("{}".utf8)) == nil)
    }

    @Test func captureSkipsHistoryAndDisablesCleanly() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let log = root.appending(path: ".ollama/logs/server.log")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data((summary + "\n" + response + "\n").utf8)
        try bytes.write(to: log)
        let sensor = InferenceCapture(home: root, root: root)
        let enabled = SessionModelInput(inferenceEnabled: true, performanceLogs: [.ollama])
        #expect(sensor.poll(inventory: inventory, input: enabled, at: now, elapsed: 0, reset: true) == nil)
        #expect(sensor.poll(inventory: inventory, input: enabled, at: now, elapsed: 1, reset: false) == nil)
        let file = try FileHandle(forWritingTo: log)
        try file.seekToEnd()
        try file.write(contentsOf: bytes.dropLast(4))
        #expect(sensor.poll(inventory: inventory, input: enabled, at: now, elapsed: 3, reset: false) == nil)
        try file.write(contentsOf: bytes.suffix(4))
        let runs = sensor.poll(inventory: inventory, input: enabled, at: now, elapsed: 4, reset: false)
        #expect(runs?.first?.tokens == 950)
        try file.write(contentsOf: bytes)
        #expect(sensor.poll(inventory: .disabled, input: .disabled, at: now, elapsed: 5, reset: false) == nil)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Inference.pipe").path))
        #expect(sensor.poll(inventory: inventory, input: enabled, at: now, elapsed: 6, reset: false) == nil)
        try file.close()
    }

    private func fixture() -> Recording {
        var session = Recording(info: SessionInfo(chip: "Test"))
        let events = [
            InferenceRun(id: UUID(), model: ollama, start: 0.15, end: 0.65, tokens: 15, rate: 30, source: .mlx),
            InferenceRun(id: UUID(), model: ollama, start: 0.2, end: 0.65, tokens: 15, rate: 33.333, source: .response),
            InferenceRun(id: UUID(), model: ollama, start: 1.1, end: 1.4, tokens: nil, rate: nil, source: .request)
        ]
        for i in 0...2 {
            var power = Power()
            power.gpuUtilization = Double(i) * 40
            power.gpuCelsius = 45 + Double(i)
            power.system = 18 + Double(i)
            let frame = ProcessorFrame(date: now, cores: [], gpu: GPUCounters(nil), newSegment: i == 0,
                                       neural: NeuralActivity(current: nil, previous: nil), cpu: nil)
            var f = SessionFrame(elapsed: Double(i), power: power, frame: frame, inventory: inventory)
            if i == 2 { f.generations = events }
            session.append(f)
        }
        return session
    }

    @Test func rewindDeduplicationAndNoFakeIdle() {
        let session = fixture()
        let runs = InferenceTimeline(session).runs
        #expect(runs.count == 2)
        #expect(InferenceTimeline.current(runs, at: 0.65) == nil)
        #expect(InferenceTimeline.current(runs, at: 1.2)?.source == .request)
        #expect(InferenceTimeline.current(runs, at: 0.2)?.source == .response)
        #expect(InferenceTimeline.current(runs, at: 0.19) == nil)
        #expect(InferenceTimeline.current(runs, at: 1.4) == nil)
        let board = SessionBoard(session, fahrenheit: false)
        #expect(board.movieEvents == [0.2, 0.65, 1.1, 1.4])
        #expect(board.inferenceTraces.count == 3)
        #expect(SessionBoard(session, fahrenheit: false, includeModels: false).movieEvents.isEmpty)
    }

    @Test func subsecondRequestsSurviveQuickTime() async throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await SessionMovie.write(fixture(), to: url, fahrenheit: false) { _ in }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        for value in [0.2,0.65,1.1,1.4] {
            let (_, time) = try await gen.image(at: CMTime(seconds: value, preferredTimescale: 600))
            #expect(abs(time.seconds - value) < 0.001)
        }
    }
}
