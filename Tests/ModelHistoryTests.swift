import Foundation
import Testing
@testable import Powerline

struct ModelHistoryTests {
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: Double) -> Date { origin.addingTimeInterval(seconds) }
    private var window: ClosedRange<Date> { at(0)...at(900) }
    private func model(_ key: String = "voice", server: ModelServer = .ollama,
                       instance: String? = nil, bytes: UInt64? = 42) -> LoadedModel {
        LoadedModel(id: .init(server: server, key: key, instance: instance ?? key), name: key, gpuBytes: bytes)
    }

    @Test func observesTwoSeparateLoadsAndShortPeaks() throws {
        var h = ModelHistory()
        _ = h.observe(.ollama, .ready([]), at: at(0))
        for (t, n) in [(5,10), (10,99), (15,15), (19,15), (20,-1), (25,0), (30,-1)] {
            let rows = n < 0 ? [] : [model(bytes: UInt64(n))]
            _ = h.observe(.ollama, .ready(rows), at: at(Double(t)))
        }
        let track = try #require(h.tracks(in: window).first)
        #expect(!track.live && track.sessions.count == 2)
        let first = track.sessions[0], last = track.sessions[1]
        #expect(first.start.event == .loaded && first.start.date == at(5))
        #expect(first.duration == 15 && first.unloaded == at(20))
        #expect(first.lastSeen == at(19))
        #expect(first.peak == 99 && last.peak == 0 && track.peak == 99)
        #expect(track.value(at: at(4)) == nil && track.value(at: at(20)) == nil)
        #expect(track.value(at: at(9))?.bytes == 10 && track.value(at: at(10))?.bytes == 99)
        #expect(track.value(at: at(19))?.bytes == 15 && track.value(at: at(25))?.bytes == 0)
        #expect(track.value(at: at(30)) == nil)
        let lines = ModelTrace.lines(track.sessions, in: window)
        #expect(lines.count == 2 && lines.first?.points.last?.date == at(20))
        #expect(lines.last?.points.map(\.bytes) == [0, 0])
    }

    @Test func coverageBreaksNeverInventUnloadOrLoad() throws {
        for failure: ModelStatus in [.offline, .off, .invalid, .auth, .http(500), .checking] {
            var h = ModelHistory()
            let running = ModelStatus.ready([model()])
            _ = h.observe(.ollama, running, at: at(0))
            #expect(h.observe(.ollama, running, at: at(5)).isEmpty)
            let saved = h.observe(.ollama, failure, at: at(10))
            #expect(saved.count == 1 && saved[0].date == at(5) && saved[0].event == .sample)
            #expect(h.active.isEmpty)
            _ = h.observe(.ollama, running, at: at(15))
            let track = try #require(h.tracks(in: window).first)
            #expect(track.sessions.count == 2 && track.live)
            #expect(track.sessions.allSatisfy { $0.start.event == .firstSeen && $0.unloaded == nil })
            #expect(track.sessions.first?.end == at(5) && track.value(at: at(7)) == nil)
            #expect(ModelTrace.lines(track.sessions, in: window).count == 2)
        }
    }

    @Test func stableCheckpointsAndPauses() throws {
        var h = ModelHistory()
        let running = ModelStatus.ready([model()])
        for t in stride(from: 0, through: 65, by: 5) { _ = h.observe(.ollama, running, at: at(Double(t))) }
        #expect(h.records[model().id]?.count == 3)
        #expect(h.tracks(in: window).first?.sessions.first?.end == at(65))
        _ = h.interrupt()
        _ = h.observe(.ollama, running, at: at(70))
        _ = h.observe(.ollama, running, at: at(200))
        let sessions = try #require(h.tracks(in: window).first?.sessions)
        #expect(sessions.count == 3 && sessions.allSatisfy { $0.start.event == .firstSeen })
        #expect(sessions[0].end == at(65) && sessions[1].end == at(70))
        #expect(sessions[2].live)
    }

    @Test func sharedAndMissingValuesAreNotZeros() throws {
        var h = ModelHistory()
        let a = model("q", server: .studio, instance: "one", bytes: nil)
        let b = model("q", server: .studio, instance: "two", bytes: nil)
        _ = h.observe(.studio, .ready([a]), at: at(0), workerBytes: [a.id: 121])
        _ = h.observe(.studio, .ready([a,b]), at: at(5))
        _ = h.observe(.studio, .ready([a,b]), at: at(10), workerBytes: [a.id: 0])
        _ = h.observe(.studio, .ready([a,b]), at: at(15), workerBytes: [a.id: 42])
        let tracks = h.tracks(in: window)
        #expect(tracks.count == 2 && tracks.allSatisfy(\.live))
        let track = try #require(tracks.first { $0.model == a.id })
        #expect(track.sessions.count == 1 && track.value(at: at(1))?.source == .worker)
        #expect(track.value(at: at(7))?.source == .unknown && track.value(at: at(7))?.bytes == nil)
        #expect(track.value(at: at(10))?.bytes == 0)
        #expect(tracks.first(where: { $0.model == b.id })?.peak == nil)
        let lines = ModelTrace.lines(track.sessions, in: window)
        #expect(lines.count == 2 && lines.allSatisfy { $0.source == .worker })
        #expect(lines[0].points.last?.date == at(5) && lines[1].points.first?.date == at(10))
    }

    @Test func serverIsolationAndIdentityReplacement() throws {
        var h = ModelHistory()
        let other = model(server: .studio)
        let replacement = model("revision", instance: "voice")
        _ = h.observe(.studio, .ready([other]), at: at(0))
        _ = h.observe(.ollama, .ready([model()]), at: at(0))
        _ = h.observe(.ollama, .ready([replacement]), at: at(5))
        #expect(h.active.count == 2 && h.records.count == 3)
        #expect(h.records[model().id]?.last?.event == .unloaded)
        #expect(h.records[replacement.id]?.last?.event == .loaded)
        _ = h.observe(.ollama, .invalid, at: at(10))
        #expect(h.active[other.id] != nil && h.active.count == 1)
    }

    @Test func clippingKeepsTheOpeningValueAndExcludesEarlierPeaks() throws {
        var h = ModelHistory()
        for (t, n) in [(0,300), (5,6), (15,101), (20,92)] {
            _ = h.observe(.ollama, .ready([model(bytes: UInt64(n))]), at: at(Double(t)))
        }
        _ = h.observe(.ollama, .ready([]), at: at(25))
        let track = try #require(h.tracks(in: at(11)...at(30)).first)
        #expect(track.peak == 101 && track.value(at: at(11))?.bytes == 6)
        #expect(track.sessions.first?.start.date == at(0))
        let lines = ModelTrace.lines(track.sessions, in: at(11)...at(30))
        #expect(lines.first?.points.first?.date == at(11))
        #expect(h.tracks(in: at(26)...at(30)).isEmpty)
    }

    @Test func archiveRoundTripSameTimestampRestartAndRetention() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = DailyArchive<ModelRecord>(directory: dir)
        var h = ModelHistory()
        let all = [model(), model("two")]
        for row in h.observe(.ollama, .ready(all), at: at(0)) { try await log.append(row) }
        for row in h.observe(.ollama, .ready(all), at: at(30)) { try await log.append(row) }
        let saved = try await log.load(now: at(31))
        #expect(saved.count == 4)
        var restored = ModelHistory(archive: saved)
        #expect(restored.active.isEmpty)
        _ = restored.observe(.ollama, .ready(all), at: at(32))
        #expect(restored.tracks(in: window).allSatisfy { $0.sessions.count == 2 && $0.sessions.last?.start.event == .firstSeen })
        _ = restored.interrupt()
        restored.trim(at: at(604840))
        #expect(restored.records.isEmpty)
        #expect(try await log.load(now: at(604840)).isEmpty)
        try await log.prune(at: at(900000))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func reducedLineKeepsExtremaAndEndpoints() throws {
        var h = ModelHistory()
        for t in 0..<450 {
            let n: UInt64 = t == 245 ? 900 : t == 128 ? 0 : UInt64(100 + t % 11)
            _ = h.observe(.ollama, .ready([model(bytes: n)]), at: at(Double(t)))
        }
        let track = try #require(h.tracks(in: window).first)
        let points = try #require(ModelTrace.lines(track.sessions, in: window, limit: 48).first?.points)
        #expect(points.count < 50 && points.first?.date == at(0) && points.last?.date == at(449))
        #expect(points.contains { $0.bytes == 900 } && points.contains { $0.bytes == 0 })
        #expect(points.map(\.date) == points.map(\.date).sorted())
    }

    @Test @MainActor func pollCallbackCapturesTransitionsWithoutAnOpenView() async throws {
        let directory = ModelDirectory(defaults: nil, fetch: { _ in
            (Data(#"{"models":[{"name":"trace","size_vram":8192}]}"#.utf8), 200)
        })
        var history = ModelHistory()
        directory.observed = { server, status, date in
            _ = history.observe(server, status, at: date)
        }
        directory.refresh(.ollama, force: true)
        for _ in 0..<100 where history.records.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(history.active.first?.value.bytes == 8192)
        var off = ServerConnection(.ollama)
        off.enabled = false
        directory.configure(off)
        #expect(history.active.isEmpty)
        #expect(history.records.values.first?.last?.event != .unloaded)
    }
}
