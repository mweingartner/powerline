import AVFoundation
import Foundation
import Testing
@testable import Powerline

struct RecordingTests {
    private func frame(_ second: Double, battery: Double? = -12, core: Double? = 42,
                       charge: Int? = 84, gap: Bool = false) -> SessionFrame {
        var p = Power()
        p.percent = charge
        p.system = 30
        p.battery = battery
        p.cpuCelsius = 41 + second
        p.gpuUtilization = core
        p.fans = [Fan(id: 0, rpm: 1200 + Int(second), maximumRPM: nil),
                  Fan(id: 1, rpm: 1700 + Int(second), maximumRPM: nil)]
        let cores = [core.map { CPULoad(user: $0, system: 0) }, nil]
        let processor = ProcessorFrame(date: Date(timeIntervalSince1970: second), cores: cores,
                                       gpu: GPUCounters(nil), newSegment: gap,
                                       neural: NeuralActivity(current: nil, previous: nil), cpu: CPULoad.mean(cores))
        return SessionFrame(elapsed: second, power: p, frame: processor)
    }

    private func fixture() -> Recording {
        var rec = Recording(info: SessionInfo(chip: "Test chip"))
        rec.append(frame(0))
        rec.append(frame(1.2, core: 77))
        rec.append(frame(2, core: 8, charge: 83))
        rec.info.count = rec.frames.count
        rec.info.length = 2.5
        return rec
    }

    private func files() -> SessionFiles {
        SessionFiles(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
    }

    @Test func extremaSeekAndMissingValues() {
        let rec = fixture()
        #expect(rec.stats.ranges[.core(0)]?.high == .init(value: 77, time: 1.2))
        #expect(rec.stats.ranges[.core(0)]?.low == .init(value: 8, time: 2))
        #expect(rec.stats.ranges[.core(1)] == nil)
        #expect(rec.stats.ranges[.neural] == nil)
        #expect(rec.stats.ranges[.fans]?.high.value == 1702)
        #expect(rec.stats.ranges[.fan(0)]?.low.value == 1200)
        #expect(rec.stats.startCharge == 84 && rec.stats.endCharge == 83)
        #expect([-10, 0, 1, 1.2, 1.21, 2, 2.5, 99].map(rec.index(at:)) == [0,0,0,1,1,2,2,2])
        #expect(SessionInfo.clock(360005) == "100:00:05")
    }

    @Test func batteryEnergyExcludesChargeSleepAndMissing() throws {
        var rec = fixture()
        rec.append(frame(3, battery: 12))
        rec.append(frame(4, battery: 22))
        rec.append(frame(5, battery: -20, gap: true))
        rec.append(frame(6, battery: nil))
        rec.append(frame(35, battery: -20))
        #expect(abs(try #require(rec.stats.usedWh) - 27 / 3600.0) < 1e-9)
        #expect(abs(try #require(rec.stats.macWh) - 150 / 3600.0) < 1e-9)
        #expect(rec.stats.gaps == 2)
    }

    @Test func durableLibraryAndSafeNames() throws {
        let files = files()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let rec = fixture()
        let file = try files.create(rec.info)
        for frame in rec.frames { try file.write(contentsOf: JSONEncoder().encode(frame) + Data([10])) }
        try file.close()
        let changed = try files.rename(rec.info, to: "  ../../trial/1  ")
        #expect(changed.title == "../../trial/1")
        #expect(try files.list().items == [changed])
        #expect(try files.load(changed).frames.count == 3)
        #expect(throws: SessionError.self) { try files.rename(changed, to: " \n ") }
        var broken = changed
        broken.count = 8
        #expect(throws: SessionError.self) { try files.load(broken) }
    }

    @Test func recoverInterruptedRecordingAndIgnorePartialTail() throws {
        let files = files()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let info = SessionInfo(chip: "Test")
        let file = try files.create(info)
        try file.write(contentsOf: JSONEncoder().encode(frame(0)) + Data("\n{".utf8))
        try file.close()
        let saved = try #require(files.list().items.first)
        #expect(saved.recovered && saved.count == 1)
        #expect(try files.load(saved).frames.count == 1)
        #expect(try files.list().items.count == 1)
    }

    @Test func corruptManifestDoesNotHideOtherSessions() throws {
        let files = files()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let info = SessionInfo(chip: "Test")
        try files.create(info).close()
        let rec = fixture()
        try files.create(rec.info).close()
        try Data("bad".utf8).write(to: files.manifest(info.id))
        let result = try files.list()
        #expect(result.unreadable == 1)
        #expect(result.items == [rec.info])
    }

    @Test func realCaptureAndPlayback() async throws {
        let files = files()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let recorder = SessionRecorder(files: files)
        let info = SessionInfo(chip: "Test")
        let first = try await recorder.begin(info, profile: Profile())
        #expect(first.elapsed == 0 && first.cpu == nil)
        try await Task.sleep(for: .milliseconds(700))
        let (saved, _) = try await recorder.finish(info)
        let rec = try files.load(saved)
        #expect(rec.frames.count == 2)
        let last = try #require(rec.frames.last)
        #expect(last.cores.count == ProcessInfo.processInfo.processorCount)
        #expect(last.reading.memory?.total != nil && last.cpu != nil)
        #expect(last.elapsed >= 0.6)
    }

    @Test func moviesArePlayableHaveExpectedTimingAndChangingFrames() async throws {
        let folder = files().root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "test.mov")
        try Data("old".utf8).write(to: url)
        let rec = fixture()
        try await SessionMovie.write(rec, to: url, fahrenheit: false) { _ in }
        let movie = AVURLAsset(url: url)
        let duration = try await movie.load(.duration).seconds
        #expect(abs(duration - 2.5) < 0.05)
        let playable = try await movie.load(.isPlayable)
        #expect(playable)
        let tracks = try await movie.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        let size = try await track.load(.naturalSize)
        #expect(size == CGSize(width: 1600, height: 900))
        let generator = AVAssetImageGenerator(asset: movie)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var pixels = [Data]()
        for frame in rec.frames {
            let (image, time) = try await generator.image(at: CMTime(seconds: frame.elapsed, preferredTimescale: 600))
            #expect(abs(time.seconds - frame.elapsed) < 0.02)
            if let data = image.dataProvider?.data { pixels.append(data as Data) }
        }
        #expect(Set(pixels).count == 3)
    }

    @Test func cancelledMovieKeepsExistingFile() async throws {
        let folder = files().root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "existing.mov")
        let original = Data("previous movie".utf8)
        try original.write(to: url)
        let task = Task {
            try await SessionMovie.write(fixture(), to: url, fahrenheit: true) { _ in }
        }
        task.cancel()
        do {
            try await task.value
            Issue.record("The movie was not cancelled")
        } catch is CancellationError {}
        #expect(try Data(contentsOf: url) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
    }

    @Test func liveMemoryIsBoundedAndFullSessionExtremesRemain() {
        var rec = Recording(info: SessionInfo(chip: "Test"))
        for i in 0...3600 { rec.preview(frame(Double(i), core: i == 0 ? 100 : 10)) }
        #expect(rec.info.count == 3601)
        #expect(rec.frames.count <= 63)
        #expect(rec.length == 3600)
        #expect(rec.stats.ranges[.core(0)]?.high.time == 0)
        #expect(rec.stats.ranges[.core(0)]?.low.time == 1)
        #expect(abs((rec.stats.usedWh ?? 0) - 12) < 0.001)
    }

    @MainActor @Test func quittingFinalizesActiveRecording() async throws {
        let files = files()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let library = SessionLibrary(files: files)
        library.begin(profile: Profile())
        await library.finishForQuit()
        #expect(!library.recording)
        let info = try #require(files.list().items.first)
        #expect(!info.recovered && info.count >= 1)
        let rec = try files.load(info)
        let url = files.root.appending(path: "short.mov")
        try await SessionMovie.write(rec, to: url, fahrenheit: true) { _ in }
        let movie = AVURLAsset(url: url)
        let duration = try await movie.load(.duration).seconds
        #expect(duration > 0)
    }

    @MainActor @Test func libraryPersistsMovieAndNameAcrossRelaunch() async throws {
        let files = files()
        defer { try? FileManager.default.removeItem(at: files.root) }
        func waitForWork(_ library: SessionLibrary) async throws {
            for _ in 0..<250 {
                if !library.busy && library.exporting == nil { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(!library.busy && library.exporting == nil && library.issue == nil)
        }
        let first = SessionLibrary(files: files)
        first.start()
        try await waitForWork(first)
        first.begin(profile: Profile())
        try await Task.sleep(for: .milliseconds(1100))
        first.stop()
        try await waitForWork(first)
        let rec = try #require(first.selected)
        #expect(rec.frames.count >= 2)
        let movie = files.root.appending(path: "audit.mov")
        first.export(rec, to: movie, fahrenheit: false)
        try await waitForWork(first)
        #expect(first.exported == movie)
        #expect(first.progress == 1)
        first.rename(rec.info, to: "Inference benchmark")
        first.close()
        let second = SessionLibrary(files: files)
        second.start()
        try await waitForWork(second)
        let saved = try #require(second.items.first)
        second.open(saved)
        try await waitForWork(second)
        #expect(second.selected?.info.title == "Inference benchmark")
        #expect(second.selected?.frames.count == rec.frames.count)
        #expect(second.selected?.stats.ranges[.cpu]?.high == rec.stats.ranges[.cpu]?.high)
        #expect(second.selected?.stats.ranges[.memory]?.low == rec.stats.ranges[.memory]?.low)
        #expect(FileManager.default.fileExists(atPath: movie.path))
    }
}
