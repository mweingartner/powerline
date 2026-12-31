import Foundation
import Testing
@testable import Powerline

struct LiveInferenceTests {
    typealias ID = LoadedModel.ID
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let a = ID(server: .ollama, key: "digest", instance: "a:latest")
    let b = ID(server: .ollama, key: "other", instance: "b")
    let lm = ID(server: .studio, key: "shared", instance: "instance1")
    let second = ID(server: .studio, key: "shared", instance: "instance2")
    let stream = UUID()

    func inventory(_ ids: [ID]) -> SessionInventory {
        .init(enabled: true, reporting: [.ollama, .studio], entries: ids.map {
            .init(id: $0, name: $0.server == .studio ? $0.key : $0.instance, bytes: nil, source: .unknown)
        })
    }

    func tick(_ count: Int, _ time: Double, _ model: String = "a", server: ModelServer = .ollama,
              key: UUID? = nil, approx: Bool = false, end: Bool = false) -> InferenceEvent {
        .stream(StreamTick(server: server, model: model, stream: key ?? stream, at: now.timeIntervalSince1970 + time,
                           count: count, approximate: approx, ended: end))
    }

    @Test func liveRateOnlyDuringOutput() {
        var tracker = LiveInferenceState()
        let models = inventory([a,b])
        let start = tracker.update([tick(1,0)], inventory: models, at: now)
        #expect(start[a]?.phase == .generating && start[a]?.rate == nil)
        #expect(start[b] == nil)
        let output = tracker.update([tick(21,0.5),tick(15,0.3)], inventory: models, at: now + 0.6)
        #expect(output[a]?.rate == 40)
        let updated = tracker.update([tick(51,1),tick(71,2,approx:true)], inventory: models, at: now + 2)
        #expect(abs((updated[a]?.rate ?? 0) - 50 / 1.5) < 0.01)
        #expect(updated[a]?.rateText?.hasPrefix("≈") == true)
        #expect(updated[a]?.history.count == 2)
        let end = tracker.update([tick(71,2.1,end:true)], inventory: models, at: now + 2.1)
        #expect(end[a] == nil)
    }

    @Test func unambiguousInstanceAndParallelStreams() {
        var tracker = LiveInferenceState()
        let models = inventory([lm,second])
        let wrong = tracker.update([tick(1,0,"shared",server:.studio)], inventory: models, at: now)
        #expect(wrong.isEmpty)
        let key = UUID()
        let samples = [tick(1,0,lm.instance,server:.studio), tick(21,0.5,lm.instance,server:.studio),
                       tick(1,0,lm.instance,server:.studio,key:key), tick(11,0.5,lm.instance,server:.studio,key:key)]
        let output = tracker.update(samples, inventory: models, at: now + 0.6)
        #expect(output[lm]?.rate == 60 && output[lm]?.streams == 2)
        #expect(output[second] == nil)
        let one = tracker.update([tick(21,0.7,lm.instance,server:.studio,end:true)], inventory: models, at: now + 0.7)
        #expect(one[lm]?.rate == 20 && one[lm]?.streams == 1)
    }

    @Test func noStuckOrStaleGeneration() {
        var state = LiveInferenceState()
        let rows = inventory([a])
        let start = state.update([.decoding(now),tick(1,0),tick(54,0.5)], inventory: rows, at: now + 0.5)
        #expect(start[a]?.rate == 106)
        #expect(state.update([], inventory: rows, at: now + 2)[a]?.rate == nil)
        #expect(state.update([], inventory: rows, at: now + 2.6).isEmpty)
        #expect(state.update([tick(55,0.8),tick(56,7)], inventory: rows, at: now + 3).isEmpty)
        _ = state.update([.decoding(now)], inventory: rows, at: now + 3)
        #expect(state.update([], inventory: .disabled, at: now + 3.1).isEmpty)
        #expect(state.update([], inventory: rows, at: now + 3.2).isEmpty)
        _ = state.update([.decoding(now)], inventory: rows, at: now + 3.5)
        #expect(state.update([], inventory: rows, at: now + 14).isEmpty)
    }

    @Test func mlxColdLoadThenClientSupersedesEstimate() throws {
        let prefix = "time=\(now.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))) level=INFO source=pipeline.go:318 msg=\"Prompt processing progress\" processed="
        let prompt = try #require(InferenceEvent.mlx(prefix + "256 total=800", now: now))
        let generation = try #require(InferenceEvent.mlx(prefix + "799 total=800", now: now))
        #expect(InferenceEvent.mlx(prefix + "799 total=800", now: now + 12) == nil)
        #expect(InferenceEvent.mlx(prefix + "900 total=800", now: now) == nil)
        var state = LiveInferenceState()
        let rows = inventory([a])
        #expect(state.update([prompt], inventory: inventory([]), at: now).isEmpty)
        #expect(state.update([], inventory: rows, at: now + 1)[a]?.phase == .prompt(256,800))
        let output = state.update([generation], inventory: rows, at: now + 1.1)
        #expect(output[a]?.phase == .decoding && output[a]?.rate == nil)
        let client = GenerationMetric(server: .ollama, model: "a", finished: now + 2, seconds: 0.5, tokens: 40, rate: 80, source: .response)
        let logs = GenerationMetric(server: .ollama, finished: now + 2.1, seconds: 2, tokens: 40, rate: 20, source: .mlx)
        let result = state.update([.finished(client), .finished(logs)], inventory: rows, at: now + 2.2)
        #expect(result[a]?.phase == .loaded && result[a]?.rate == nil)
        #expect(result[a]?.last?.rate == 80)
        #expect(state.update([], inventory: inventory([]), at: now + 2.3).isEmpty)
        #expect(state.update([generation], inventory: inventory([a,b]), at: now + 2.4).isEmpty)
    }

    @Test func channelsRemainIndependent() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let recording = InferenceCapture(home: root, root: root)
        let input = SessionModelInput(inferenceEnabled: true)
        let rows = inventory([a])
        _ = recording.poll(inventory: rows, input: input, at: now, elapsed: 0, reset: true)
        let live = PerformanceChannels(home: root, root: root, activity: true)
        _ = live.poll(servers: [], at: now)
        func send(_ channel: String, _ line: String) throws {
            let writer = try FileHandle(forWritingTo: root.appending(path: channel + ".pipe"))
            try writer.write(contentsOf: Data((line + "\n").utf8))
            try writer.close()
        }
        try send("LiveInference", #"{"stream":"\#(stream)","at":1800000000,"server":"Ollama","model":"a","count":1,"approximate":true,"ended":false}"#)
        try send("Inference", #"{"server":"Ollama","model":"a","finished":1800000001,"tokens":51,"seconds":1}"#)
        let client = live.poll(servers: [], at: now + 1)
        #expect(client.count == 1)
        guard case .stream(let event) = client.first else { Issue.record("Missing live update"); return }
        #expect(event.count == 1)
        let runs = recording.poll(inventory: rows, input: input, at: now + 1, elapsed: 1, reset: false)
        #expect(runs?.first?.rate == 51)
        #expect(StreamTick.decode(Data("{}".utf8)) == nil)
    }
}

extension LiveInferenceTests {
    @Test func resumeOnlyAnUnfinishedMLXRequest() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let file = root.appending(path: ".ollama/logs/server.log")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let timestamp = now.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let phase = "time=\(timestamp) level=INFO source=pipeline.go:318 msg=\"Prompt processing progress\" processed=3 total=4\n"
        let finish = "time=\(timestamp) level=INFO source=server.go:295 msg=ServeHTTP method=POST path=/v1/completions took=1.2s status=\"200 OK\"\n"
        func openPanel(after seconds: Double) async -> LiveReading? {
            let sensor = LiveInferenceSensor(home: root, root: root)
            return await sensor.poll(inventory: inventory([a]), logs: [.ollama], at: now + seconds)[a]
        }
        try Data(phase.utf8).write(to: file)
        let active = await openPanel(after: 14)
        #expect(active?.phase == .decoding)
        #expect(active?.last == nil)
        let expired = await openPanel(after: 75)
        #expect(expired == nil)
        try Data((phase + finish).utf8).write(to: file)
        let complete = await openPanel(after: 1)
        #expect(complete == nil)
    }
}
