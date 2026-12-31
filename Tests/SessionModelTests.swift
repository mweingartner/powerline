import Foundation
import AVFoundation
import Testing
@testable import Powerline

struct SessionModelTests {
    private let gib: UInt64 = 1_073_741_824
    private func ollama(_ bytes: UInt64?, key: String = "digest") -> LoadedModel {
        LoadedModel(id: .init(server: .ollama, key: key, instance: "example:14b"), name: "example:14b",
                    gpuBytes: bytes, totalBytes: 10 * gib)
    }

    private func studio(_ instance: String) -> LoadedModel {
        LoadedModel(id: .init(server: .studio, key: "vision", instance: instance), name: "vision", fileBytes: 9 * gib)
    }

    private func snapshot(_ rows: [LoadedModel]) -> SessionInventory {
        SessionModelInput(inventories: [.ollama: rows]).snapshot(workers: [])
    }

    private func recording(_ inventories: [SessionInventory?], gaps: Set<Int> = []) -> Recording {
        var rec = Recording(info: SessionInfo(chip: "Test"))
        for (i, inventory) in inventories.enumerated() {
            let sample = ProcessorFrame(date: Date(timeIntervalSince1970: Double(i)), cores: [nil], gpu: GPUCounters(nil),
                                        newSegment: i == 0 || gaps.contains(i),
                                        neural: NeuralActivity(current: nil, previous: nil), cpu: nil)
            rec.append(SessionFrame(elapsed: Double(i), power: Power(), frame: sample, inventory: inventory))
        }
        rec.info.length = Double(rec.frames.count)
        rec.info.count = rec.frames.count
        return rec
    }

    @Test func playbackUsesRecordedBytesAndPreservesZero() throws {
        let a = ollama(6 * gib), b = ollama(8 * gib)
        let rec = recording([snapshot([]), snapshot([a]), snapshot([b]), snapshot([]),
                             snapshot([ollama(0)]), snapshot([ollama(nil)])])
        let track = try #require(SessionModelTimeline(rec).tracks.first)
        #expect(track.transitions.map(\.kind) == [.loaded, .unloaded, .loaded])
        #expect(track.transitions.map(\.time) == [1, 3, 4])
        #expect(track.peak?.time == 2)
        #expect(track.peak?.entry?.bytes == 8 * gib)
        func read(_ time: Double) -> String? { rec.frames[rec.index(at: time)].inventory?.state(a.id) }
        #expect(read(0.3) == "Not loaded")
        #expect(read(2.99) == "8 GiB")
        #expect(read(3) == "Not loaded")
        #expect(read(1) == "6 GiB")
        #expect(read(4.1) == "0 GiB")
        #expect(read(5) == Format.missing)
        #expect(rec.frames.last?.inventory?.entry(a.id)?.source == .unknown)
    }

    @Test func coverageGapsAndPrivacyAreNotUnloads() throws {
        let x = snapshot([ollama(1)])
        let failed = SessionModelInput().snapshot(workers: [])
        let rec = recording([x, failed, snapshot([]), x, .disabled, x, x, snapshot([])], gaps: [6, 7])
        let timeline = SessionModelTimeline(rec)
        let track = try #require(timeline.tracks.first)
        #expect(track.transitions.map(\.kind) == [.present, .gap, .loaded, .gap, .seen, .seen, .gap])
        #expect(failed.state(track.id) == "No reading")
        #expect(SessionInventory.disabled.state(track.id) == "Recording off")
        #expect(SessionModelInput.disabled.snapshot(workers: []) == .disabled)
    }

    @Test func perServerReadingsAndSeparateInstances() throws {
        let a = studio("vision A"), b = studio("vision B"), o = ollama(0)
        var input = SessionModelInput(inventories: [.studio: [a,b], .ollama: [o]])
        let worker = GPUProcess(id: .init(pid: 175, start: 1), name: "llmworker", bytes: 5 * gib)
        let first = input.snapshot(workers: [worker])
        #expect(first.entries.count == 3)
        #expect(first.entry(a.id)?.source == .unknown && first.entry(b.id)?.bytes == nil)
        input.footprints.pair(a, with: worker.id)
        let paired = input.snapshot(workers: [worker])
        #expect(paired.entry(a.id)?.source == .worker)
        #expect(paired.state(a.id) == "≈5 GiB")
        #expect(paired.entry(o.id)?.source == .reported)
        let reused = GPUProcess(id: .init(pid: 175, start: 2), name: "llmworker", bytes: gib)
        #expect(input.snapshot(workers: [reused]).entry(a.id)?.bytes == nil)
        input.inventories[.ollama] = nil
        input.inventories[.studio] = [b]
        let next = input.snapshot(workers: [worker])
        #expect(next.entry(b.id)?.bytes == 5 * gib)
        let rows = SessionModelTimeline(recording([first, paired, next])).tracks
        #expect(rows.count == 3)
        #expect(rows.first(where: { $0.id == a.id })?.transitions.last?.kind == .unloaded)
        #expect(rows.first(where: { $0.id == o.id })?.transitions.last?.kind == .gap)
        #expect(rows.first(where: { $0.id == b.id })?.title == "vision · vision B")
        let encoded = String(decoding: try JSONEncoder().encode(paired), as: UTF8.self)
        #expect(!encoded.contains("llmworker") && !encoded.contains("pid") && !encoded.contains("fileBytes"))
    }

    @Test func updatedDigestDoesNotMergeRows() {
        let rec = recording([snapshot([ollama(1, key: "old")]), snapshot([ollama(2, key: "new")])])
        let tracks = SessionModelTimeline(rec).tracks
        #expect(tracks.count == 2)
        #expect(Set(tracks.map(\.title)).count == 2)
        #expect(tracks[0].transitions.last?.kind == .unloaded)
        #expect(tracks[1].transitions.first?.kind == .loaded)
    }

    @Test func oldRecordingsAndRecoveredFiles() throws {
        let old = recording([nil])
        let raw = try JSONEncoder().encode(old.frames[0])
        #expect(!String(decoding: raw, as: UTF8.self).contains("inventory"))
        #expect(try JSONDecoder().decode(SessionFrame.self, from: raw).inventory == nil)
        #expect(SessionModelTimeline(old).tracks.isEmpty)
        let files = SessionFiles(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.root) }
        let rec = recording([snapshot([ollama(gib)]), snapshot([])])
        var info = rec.info
        info.length = nil
        let file = try files.create(info)
        for f in rec.frames { try file.write(contentsOf: JSONEncoder().encode(f) + Data([10])) }
        try file.close()
        let saved = try #require(files.list().items.first)
        let loaded = try files.load(saved)
        #expect(saved.recovered)
        #expect(SessionModelTimeline(loaded).tracks.first?.transitions.map(\.kind) == [.present, .unloaded])
    }

    @Test func includeOrOmitModelsInQuickTime() async throws {
        let rec = recording([snapshot([]), snapshot([ollama(5 * gib)]), snapshot([])])
        for include in [true, false] {
            let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
            defer { try? FileManager.default.removeItem(at: url) }
            try await SessionMovie.write(rec, to: url, fahrenheit: false, includeModels: include) { _ in }
            let asset = AVURLAsset(url: url)
            let playable = try await asset.load(.isPlayable)
            #expect(playable)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let (image, time) = try await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600))
            #expect(image.height == (include ? 1056 : 900))
            #expect(time.seconds == 1)
        }
    }
}
