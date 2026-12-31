import Foundation
import Testing
@testable import Powerline

struct MemoryTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func memory(_ raw: Int? = 0, total: Double = 128, unified: Bool = true, metal: Double? = 107.52,
                        pressure: MemoryPressure? = .normal, free: UInt32 = 40, swap: Double = 1) -> MemorySample {
        var stats = vm_statistics64_data_t()
        stats.free_count = free
        stats.wire_count = 6
        stats.compressor_page_count = 2
        stats.internal_page_count = 40
        let layout = MemoryLayoutSample(stats: stats, pageSize: Int(RAM.gib), total: total)
        return MemorySample(total: total, layout: layout, pressure: pressure, swap: swap, unified: unified,
                            metal: metal, overrideMiB: raw)
    }

    private func sample(_ offset: Double, _ m: MemorySample?, reset: Bool = false) -> Reading {
        var p = Power()
        p.memory = m
        p.system = 17 + offset
        p.cpuCelsius = 44 + offset
        p.fans = [Fan(id: 0, rpm: 1440, maximumRPM: 6250)]
        return Reading(p, at: start.addingTimeInterval(offset), newSegment: reset)
    }

    @Test func memoryAccountingExcludesReclaimablePagesFromApps() throws {
        var stats = vm_statistics64_data_t()
        stats.free_count = 18
        stats.speculative_count = 3
        stats.external_page_count = 20
        stats.internal_page_count = 54
        stats.purgeable_count = 6
        stats.wire_count = 7
        stats.compressor_page_count = 2
        let report = try #require(MemoryLayoutSample(stats: stats, pageSize: Int(RAM.gib), total: 100))
        #expect(report.available == 41)
        #expect(report.apps == 48 && report.other == 2)
        #expect(report.used == 59 && report.wired == 7 && report.compressed == 2)
        #expect(MemoryLayoutSample(stats: stats, pageSize: 0, total: 128) == nil)
        #expect(MemoryLayoutSample(stats: stats, pageSize: Int(RAM.gib), total: 1) == nil)
        #expect(RAM.text(nil) == Format.missing && RAM.text(Double.infinity) == Format.missing)
    }

    @Test func readOnlyLiveSample() throws {
        let result = MemorySensor.read()
        #expect(result.total == Double(ProcessInfo.processInfo.physicalMemory) / RAM.gib)
        let layout = try #require(result.layout)
        #expect(abs(layout.used + layout.available - result.total) < 0.001)
        #expect(layout.used > 0 && layout.available >= 0)
        if let value = result.overrideMiB { #expect(value >= 0) }
        if let swap = result.swap { #expect(swap >= 0) }
    }

    @Test func systemDefaultAndUnsupportedHardware() {
        #expect(memory().activeLimit == 107.52)
        #expect(memory(114_688).activeLimit == 112)
        #expect(memory().customRange == 1...124)
        #expect(memory(total: 512).customRange == 1...496)
        #expect(memory(nil).customRange == nil)
        #expect(memory(unified: false).customRange == nil)
        #expect(memory(metal: nil).customRange == nil)
        #expect(memory(total: 4).customRange == nil)
        #expect(LimitChange(original: memory(), customGiB: nil) == nil)
        #expect(LimitChange(original: memory(112 * 1024), customGiB: 112) == nil)
        for n in [Int.min, -1, 0, 125, 128, 129, Int.max] {
            #expect(LimitChange(original: memory(), customGiB: n) == nil)
        }
    }

    @Test func headroomWarnings() {
        #expect(LimitRisk(total: 128, proposed: 107.52) == .standard)
        #expect(LimitRisk(total: 128, proposed: 112) == .caution)
        #expect(LimitRisk(total: 128, proposed: 116) == .caution)
        #expect(LimitRisk(total: 128, proposed: 120) == .high)
        #expect(LimitRisk(total: 512, proposed: 490) == .high)
    }

    @Test @MainActor func simulatedChangeAndRestoreWithReadback() throws {
        var live = memory()
        var writes: [Int] = []
        let change = try #require(LimitChange(original: live, customGiB: 112))
        #expect(change.targetMiB == 114_688)
        #expect(change.script.contains("/usr/sbin/sysctl -w iogpu.wired_limit_mb=114688"))
        #expect(writes.isEmpty)
        func simulate(_ request: LimitChange) {
            writes.append(request.targetMiB)
            live = memory(request.targetMiB)
        }
        let first = try change.apply(read: { live }, authorize: simulate)
        #expect(first.activeLimit == 112)
        let restore = try #require(LimitChange(original: live, customGiB: nil))
        #expect(restore.restoring && restore.targetMiB == 0)
        #expect(restore.script.contains("= 114688 && /usr/sbin/sysctl -w iogpu.wired_limit_mb=0"))
        let after = try restore.apply(read: { live }, authorize: simulate)
        #expect(writes == [114688, 0])
        #expect(after == memory())
        // Compile the constrained AppleScript only. Never run it on the host.
        for command in [change, restore] {
            let program = try #require(NSAppleScript(source: command.script))
            var error: NSDictionary?
            let ok = program.compileAndReturnError(&error)
            #expect(ok && error == nil)
        }
    }

    @Test @MainActor func rejectedChangesNeverRetryOrOverrideExternalSettings() throws {
        let request = try #require(LimitChange(original: memory(), customGiB: 116))
        var calls = 0
        for external in [memory(118_784), memory(nil), memory(total: 64)] {
            do {
                _ = try request.apply(read: { external }, authorize: { _ in calls += 1 })
                Issue.record("A stale request succeeded")
            } catch { #expect(error as? LimitError == .stale) }
        }
        #expect(calls == 0)
        for failure in [LimitError.cancelled, .denied, .verification] {
            do {
                _ = try request.apply(read: { memory() }, authorize: { _ in
                    calls += 1
                    if failure != .verification { throw failure }
                })
                Issue.record("An unverified request succeeded")
            } catch { #expect(error as? LimitError == failure) }
        }
        #expect(calls == 3)
    }

    @Test func transformerCacheAndWeights() throws {
        var input = ModelInputs()
        input.billions = "8"
        input.layers = "32"
        let eight = try #require(input.estimate)
        #expect(eight.cache == 1)
        #expect(eight.weights == 4_000_000_000 / RAM.gib)
        #expect(abs(eight.total - (eight.weights * 1.1 + 3)) < 0.0001)
        input.cacheBits = 8
        input.weightBits = 8
        #expect(input.estimate?.cache == 0.5 && input.estimate?.weights == eight.weights * 2)
        input.tokens = "32768"
        #expect(input.estimate?.cache == 2)
        input.billions = "7,5"
        input.overhead = "0"
        input.workspace = "0"
        #expect(input.estimate?.extra == 0)
    }

    @Test func invalidEstimates() {
        var inputs = ModelInputs()
        for bad in ["", "0", "-1", "1.2.3", "nan", "inf", "1e200", "many"] {
            inputs.billions = bad
            #expect(inputs.estimate == nil)
        }
        inputs.billions = "70"
        for bad in ["-10", "0", "", "123456789234567890123456789", "4.5", "500000000"] {
            inputs.tokens = bad
            #expect(inputs.estimate == nil)
        }
        inputs.tokens = "8192"
        inputs.heads = "-1"
        #expect(inputs.estimate == nil)
        inputs.heads = "8"
        inputs.overhead = "101"
        #expect(inputs.estimate == nil)
    }

    @Test func sharedTimeAxisRetainsOlderRecords() {
        let points = [sample(0, nil), sample(30, nil), sample(60, memory()), sample(90, memory())]
        let cooling = CoolingHistory(samples: points, sensor: .cpu, liveCount: 1)
        #expect(points.chartTimes == start...start.addingTimeInterval(90))
        #expect(cooling.times == points.chartTimes)
        #expect(points.nearest(to: start.addingTimeInterval(29))?.memory == nil)
        #expect(PressureRun.runs(points).first?.start == start.addingTimeInterval(60))
        #expect([points[0]].chartTimes == start.addingTimeInterval(-60)...start)
    }

    @Test func pressureRunsPreserveSingleSampleEventsAndGaps() {
        let points = [sample(0, memory()), sample(5, memory(pressure: .warning)),
                      sample(10, memory(pressure: .critical)), sample(15, memory()), sample(20, nil),
                      sample(25, memory()), sample(30, memory(), reset: true), sample(115, memory())]
        let runs = PressureRun.runs(points)
        #expect(runs.map(\.level) == [.normal, .warning, .critical, .normal, .normal, .normal, .normal])
        #expect(runs[2].start == points[2].date && runs[2].end == points[3].date)
        #expect(runs[3].end == points[3].date)
        #expect(points.nearest(to: points[2].date)?.memory?.pressure == .critical)
        #expect(points.nearest(to: start.addingTimeInterval(89)) == nil)
    }

    @Test func archivePreservesPressureSpikesAndOverrideTransitions() {
        var h = History()
        let points = [sample(0, memory()), sample(5, memory(free: 10)), sample(10, memory(swap: 4)),
                      sample(15, memory()), sample(20, memory(pressure: .critical)), sample(25, memory()),
                      sample(27, memory(114688)), sample(29, memory())]
        for reading in points { _ = h.add(reading) }
        #expect(h.archived == points)
        #expect(h.archived[4].cpuCelsius == 64)
        #expect(h.archived[4].speed(0) == 1440)
        #expect(h.archived[4].system == 37)
        #expect(Series(h.archived, key: \.usedGiB).maxValue == 118)
        #expect(Series(h.archived, key: \.swapGiB).maxValue == 4)
    }

    @Test func archiveAndCSVSupportMixedVersions() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = sample(0, nil)
        let new = sample(10, memory(114688, pressure: .warning))
        let store = LogStore(directory: directory)
        try await store.append(old)
        try await store.append(new)
        let rows = try await store.load(now: new.date)
        #expect(rows == [old, new])
        let csv = CSV.power(rows).components(separatedBy: "\r\n")
        #expect(csv[0].contains("fan_1_RPM,memory_GiB,app_GiB,wired_GiB"))
        #expect(csv[1].hasSuffix("1440,,,,,,,,,,"))
        #expect(csv[2].hasSuffix(",Warning,107.52,114688"))
        #expect(csv[0].components(separatedBy: ",").count == csv[2].components(separatedBy: ",").count)
    }
}
