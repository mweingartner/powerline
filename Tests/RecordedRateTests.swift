import AVFoundation
import Foundation
import Testing
@testable import Powerline

struct RecordedRateTests {
    private let model = LoadedModel(id: .init(server: .ollama, key: "digest", instance: "local"), name: "local")
    private let other = LoadedModel(id: .init(server: .studio, key: "local", instance: "local"), name: "local")
    private var input: SessionModelInput {
        SessionModelInput(inventories: [.ollama: [model], .studio: [other]], readProcesses: false,
                          inferenceEnabled: true, ratePorts: [.ollama: 11434, .studio: 1234])
    }

    @Test func recorderSamplesBothServersWithoutAPanelOrHelper() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let capture = InferenceCapture(home: root, root: root)
        let now = Date()
        var source = input
        var reads = 0
        func sample(_ t: Double, count: UInt64, reset: Bool = false) -> [RecordedRate] {
            let inventory = source.snapshot(workers: [])
            _ = capture.poll(inventory: inventory, input: source, at: now + t, elapsed: t, reset: reset)
            return capture.rates(at: now + t, elapsed: t) { ports in
                reads += 1
                #expect(ports == source.ratePorts)
                var result = RunnerTraffic()
                for (server, port) in ports {
                    let worker = server == .ollama
                    let key = RunnerTraffic.Key(server: server, pid: 99, local: port, peer: 29292,
                                                path: worker ? .runner : .client)
                    let n = worker ? count : count * 2
                    result.rows[key] = .init(input: 5, packets: n, bytes: n * 100)
                }
                return result
            }
        }
        #expect(sample(0, count: 10).isEmpty)
        #expect(sample(0.5, count: 30).isEmpty)
        let pair = sample(1, count: 50)
        #expect(pair.count == 2)
        #expect(pair.contains(RecordedRate(model: model.id, elapsed: 1, rate: 40, path: .runner)))
        #expect(pair.contains(RecordedRate(model: other.id, elapsed: 1, rate: 80, path: .client)))
        let channels = PerformanceChannels(home: root, root: root, activity: true)
        var panel = AutomaticRates()
        let inventory = source.snapshot(workers: [])
        panel.update(models: [model, other], ports: source.ratePorts, channels: channels, events: [],
                     inventory: inventory, at: now + 1.2, recording: capture.automatic) { _ in
            Issue.record("The panel should reuse this recording's observations")
            return RunnerTraffic()
        }
        #expect(panel.traffic.estimates[model.id]?.rate == 40)
        #expect(panel.traffic.estimates[other.id]?.rate == 80)
        #expect(sample(1.1, count: 65).isEmpty)
        #expect(sample(1.5, count: 100).first(where: { $0.model == model.id })?.rate == 60)
        #expect(sample(2, count: 160, reset: true).isEmpty)
        #expect(reads == 5)
        source.inferenceEnabled = false
        #expect(sample(2.5, count: 200).isEmpty)
        #expect(!capture.sampling)
        source.inferenceEnabled = true
        source.enabled = false
        #expect(sample(3, count: 250).isEmpty)
        #expect(reads == 5)
        source.enabled = true
        #expect(sample(3.5, count: 300).isEmpty)
        source.ratePorts[.studio] = 9000
        #expect(sample(4, count: 350).isEmpty)
        #expect(sample(4.5, count: 400).isEmpty)
    }

    private func fixture() -> Recording {
        var recording = Recording(info: SessionInfo(chip: "Test"))
        for i in 0...5 {
            let frame = ProcessorFrame(date: Date(), cores: [], gpu: GPUCounters(nil), newSegment: i == 0,
                                       neural: NeuralActivity(current: nil, previous: nil), cpu: nil)
            var sample = SessionFrame(elapsed: Double(i), power: Power(), frame: frame,
                                      inventory: input.snapshot(workers: []))
            switch i {
            case 1: sample.rates = [.init(model: model.id, elapsed: 1, rate: 42, path: .runner)]
            case 2:
                sample.rates = [.init(model: model.id, elapsed: 1.5, rate: 110, path: .runner),
                                .init(model: model.id, elapsed: 2, rate: 75, path: .runner),
                                .init(model: other.id, elapsed: 2, rate: 31, path: .client)]
            case 3:
                sample.rates = [.init(model: other.id, elapsed: 2.5, rate: 17, path: .client)]
            case 4:
                sample.rates = [.init(model: model.id, elapsed: 3.50091, rate: 90, path: .runner),
                                .init(model: model.id, elapsed: 4, rate: 24, path: .runner)]
                sample.generations = [.init(id: UUID(), model: model.id, start: 0.4, end: 3.9,
                                            tokens: 280, rate: 80, source: .response)]
            case 5:
                sample.rates = [.init(model: other.id, elapsed: 5, rate: 55, path: .client)]
            default: break
            }
            recording.append(sample)
        }
        recording.info.count = recording.frames.count
        recording.info.length = 5
        return recording
    }

    @Test func sampledPlaybackKeepsGapsAndAverageSeparate() throws {
        let recording = fixture()
        let board = SessionBoard(recording, fahrenheit: false)
        let plot = try #require(board.plots.first { $0.id == model.id })
        #expect(plot.runs.count == 1) // late counter flush is not another request
        #expect(plot.runs.first?.rate == 80)
        #expect(plot.range == 42...110)
        #expect(plot.speed(at: 0.99) == nil)
        #expect(plot.speed(at: 1.49) == "≈42.0 tok/s")
        #expect(plot.speed(at: 1.5) == "≈110.0 tok/s")
        #expect(plot.speed(at: 2.2) == "≈75.0 tok/s")
        #expect(plot.speed(at: 2.9) == nil)
        #expect(plot.speed(at: 3.6) == "≈90.0 tok/s")
        #expect(plot.speed(at: 3.9) == nil)
        #expect(plot.speed(at: 4) == nil)
        #expect(plot.speed(at: 1.2) == "≈42.0 tok/s")
        #expect(!plot.rateLine.isEmpty && plot.throughput.isEmpty)
        let studio = try #require(board.plots.first { $0.id == other.id })
        #expect(studio.runs.count == 2)
        #expect(studio.runs.allSatisfy { $0.source == .sampled && $0.tokens == nil && $0.rate == nil })
        #expect(studio.speed(at: 2) == "≈31.0 tok/s")
        #expect(studio.speed(at: 2.7) == "≈17.0 tok/s")
        #expect(studio.speed(at: 3) == nil)
        #expect(studio.speed(at: 5) == "≈55.0 tok/s")
        let zoom = board.detail(try #require(studio.runs.first), in: studio)
        #expect(zoom.plot.range == 17...31)
        #expect(zoom.plot.speed(at: 2.5) == "≈17.0 tok/s")
        #expect(zoom.plot.speed(at: 5) == nil)
        #expect(zoom.traces.count == 3)
        #expect(board.adjacentSample(at: 1.5, by: -1) == 1)
        #expect(board.adjacentSample(at: 1, by: 1) == 1.5)
        #expect(SessionBoard(recording, fahrenheit: false, includeModels: false).movieEvents.isEmpty)
    }

    @Test func newFramesRoundTripWithoutNetworkDetails() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let recording = fixture()
        let files = SessionFiles(root: root)
        let handle = try files.create(recording.info)
        for frame in recording.frames {
            var line = try JSONEncoder().encode(frame)
            line.append(10)
            try handle.write(contentsOf: line)
        }
        try handle.close()
        let item = try #require(files.list().items.first)
        let loaded = try files.load(item)
        #expect(loaded.frames.map(\.rates) == recording.frames.map(\.rates))
        let json = try JSONEncoder().encode(loaded.frames[2].rates)
        let rows = try #require(JSONSerialization.jsonObject(with: json) as? [[String: Any]])
        #expect(rows.count == 3)
        for row in rows { #expect(Set(row.keys) == ["model", "rate", "elapsed", "path"]) }
    }

    @Test func moviePreservesMidpointsAndGaps() async throws {
        let recording = fixture()
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await SessionMovie.write(recording, to: url, fahrenheit: false) { _ in }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for value in [1.5, 2.5, 2.75, 3.50091, 3.9] {
            let (_, time) = try await generator.image(at: CMTime(seconds: value, preferredTimescale: 60_000))
            #expect(abs(time.seconds - value) < 0.001)
        }
    }
}
