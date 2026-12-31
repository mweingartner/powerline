import Foundation
import Testing
@testable import Powerline

struct FanTests {
    let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func sample(_ time: TimeInterval, _ speeds: [Int?]?, cpu: Double = 47, reset: Bool = false) -> Reading {
        var power = Power()
        power.cpuCelsius = cpu
        power.fans = speeds?.enumerated().map { Fan(id: $0.offset, rpm: $0.element, maximumRPM: 6250) }
        return Reading(power, at: base.addingTimeInterval(time), newSegment: reset)
    }

    @Test func readSMCSpeeds() {
        func float(_ value: Float) -> Int? {
            let data = [UInt8(0), 0] + withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) }
            return Fan.decode(type: "flt ", bytes: data[2...])
        }
        #expect(float(1350.8) == 1351)
        #expect(float(0) == 0)
        for bad: Float in [-1, .nan, .infinity, -.infinity, 31_000] { #expect(float(bad) == nil) }
        #expect(Fan.decode(type: "fpe2", bytes: [0x15, 0x18]) == 1350)
        #expect(Fan.decode(type: "fpe2", bytes: [0x15]) == nil)
        #expect(Fan.decode(type: "sp78", bytes: [0x15, 0x18]) == nil)
        #expect(Fan.decode(type: "flt ", bytes: []) == nil)
    }

    @Test func stoppedMissingAndSpeedScaling() throws {
        let off = Fan(id: 0, rpm: 0, maximumRPM: 6250)
        let missing = Fan(id: 1, rpm: nil, maximumRPM: nil)
        let slow = Fan(id: 0, rpm: 1250, maximumRPM: 6250)
        let fast = Fan(id: 1, rpm: 6820, maximumRPM: 6750)
        #expect(off.fraction == 0 && off.secondsPerTurn == nil)
        #expect(missing.fraction == nil && missing.secondsPerTurn == nil)
        #expect(Fan.text(0) != Fan.text(nil))
        #expect(slow.fraction == 0.2 && fast.fraction == 1)
        let slower = try #require(slow.secondsPerTurn)
        let faster = try #require(fast.secondsPerTurn)
        #expect(slower > faster && faster > 0)
        #expect(Fan(id: 0, rpm: 200, maximumRPM: 0).fraction == nil)
    }

    @Test func startsRequireAContinuousReading() {
        let rows = [
            sample(0, [1700, 0]), sample(5, [1700, 1350], cpu: 71),
            sample(10, [0, 0]), sample(15, [nil, 0]),
            sample(20, [1200, 1200], reset: true), sample(25, [0, 0]),
            sample(120, [1000, 1200]), sample(125, [0, nil]),
            sample(130, [1200, 1450], cpu: 68)
        ]
        let h = CoolingHistory(samples: rows, sensor: .cpu, liveCount: 2)
        #expect(h.traces[0].starts == [rows[8]])
        #expect(h.traces[1].starts == [rows[1]])
        #expect(h.traces[1].starts.first?.cpuCelsius == 71)
        #expect(h.traces[0].peak == 1700 && h.speedLimit > 1700)
        #expect(h.traces[0].series.points.map(\.segment) == [1, 1, 1, 2, 2, 3, 3, 3])
    }

    @Test func archivePreservesShortFanRunAndAssociatedTemperatures() {
        var history = History()
        let first = sample(0, [0, 0])
        let before = sample(5, [0, 0], cpu: 61)
        let start = sample(10, [1380, 0], cpu: 67)
        let fast = sample(15, [2500, 0], cpu: 64)
        let slow = sample(20, [1500, 0], cpu: 55)
        let stop = sample(25, [0, 0], cpu: 51)
        _ = history.add(first)
        _ = history.add(before)
        let startBatch = history.add(start)
        #expect(startBatch == [before, start])
        _ = history.add(fast)
        _ = history.add(slow)
        let endBatch = history.add(stop)
        #expect(endBatch == [fast, slow, stop])
        _ = history.add(sample(1100, [1400, 1600], reset: true))
        let trace = FanTrace(index: 0, samples: history.samples)
        #expect(trace.peak == 2500)
        #expect(trace.peakReading == fast)
        #expect(trace.starts == [start])
        #expect(FanTrace(index: 1, samples: history.samples).starts.isEmpty)
    }

    @Test func independentPeaksInOneInterval() {
        var history = History()
        let a = sample(5, [4900, 1800]), b = sample(10, [2600, 6000]), c = sample(15, [2300, 2000], cpu: 80)
        _ = history.add(sample(0, [1500, 1400]))
        for row in [a,b,c] { _ = history.add(row) }
        let end = sample(30, [1600, 1500])
        let batch = history.add(end)
        #expect(batch == [a, b, c, end])
    }

    @Test func cursorSelectsActualSampleAcrossDownsampledCharts() {
        let records = (0..<1500).map { sample(Double($0 * 5), [1400 + $0 % 2, 1500], cpu: Double(50 + $0 % 3)) }
        let history = CoolingHistory(samples: records, sensor: .cpu, liveCount: 0)
        #expect(history.traces.count == 2)
        #expect(history.traces[0].series.points.count < 500)
        #expect(history.temperature.points.count < 600)
        for i in [1, 230, 570, 1071, 1499] {
            let nearest = history.nearest(to: records[i].date.addingTimeInterval(-1))
            #expect(nearest == records[i])
        }
        #expect(history.nearest(to: base.addingTimeInterval(-1)) == nil)
        #expect(history.nearest(to: base.addingTimeInterval(9000)) == nil)
    }

    @Test func cursorDoesNotExtrapolateAcrossSessions() {
        let rows = [sample(0, [0]), sample(10, [1450], reset: true), sample(110, [2000])]
        let history = CoolingHistory(samples: rows, sensor: .gpu, liveCount: 1)
        #expect(history.temperature.points.isEmpty)
        #expect(history.nearest(to: base.addingTimeInterval(8)) == nil)
        #expect(history.nearest(to: base.addingTimeInterval(80)) == nil)
        #expect(history.nearest(to: rows[1].date) == rows[1])
        #expect(history.traces[0].starts.isEmpty)
        #expect(CoolingHistory(samples: [sample(0, [])], sensor: .cpu, liveCount: 0).traces.isEmpty)
    }

    @Test func peakKeepsTheFirstMatchingSample() {
        let firstHigh = sample(5, [1700, 1450, nil], cpu: 75)
        let nextHigh = sample(10, [1700, 1550, nil], cpu: 70)
        let data = CoolingHistory(samples: [sample(0, nil), firstHigh, nextHigh], sensor: .cpu, liveCount: 3)
        #expect(data.traces[0].peakReading == firstHigh)
        #expect(data.traces[1].peakReading == nextHigh)
        #expect(data.traces[2].peakReading == nil)
    }

    @Test func oldHistoryMissingSensorsAndExport() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LogStore(directory: dir)
        let records = [sample(0, nil), sample(5, [0, nil]), sample(10, [1500, 1600])]
        for record in records { try await store.append(record) }
        let restored = try await store.load(now: base.addingTimeInterval(12))
        #expect(restored == records)
        #expect(restored[0].fanRPM == nil)
        #expect(restored[1].speed(1) == nil && restored[1].speed(0) == 0)
        let rows = CSV.power(restored).components(separatedBy: "\r\n")
        #expect(rows[0].hasSuffix(",fan_1_RPM,fan_2_RPM"))
        #expect(rows[1].hasSuffix(",,") && rows[2].hasSuffix(",0,"))
        #expect(rows[3].hasSuffix(",1500,1600"))
    }
}
