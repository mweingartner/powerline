import Foundation
import Testing
@testable import Powerline

struct GPUActivityTests {
    private func sample(_ seconds: Int, _ utilization: Double?, reset: Bool = false) -> Reading {
        var power = Power()
        power.gpuUtilization = utilization
        power.fans = [Fan(id: 0, rpm: 0, maximumRPM: nil)]
        return Reading(power, at: Date(timeIntervalSinceReferenceDate: Double(seconds)), newSegment: reset)
    }

    @Test func onlyDeviceUtilizationIsAccepted() {
        let key = "Device Utilization %"
        for value: Double in [0, 10.5, 99, 100] {
            #expect(GPUCounters([key: value]).utilization == value)
        }
        for invalid: Any in [-1, 101, true, "98", Double.nan, Double.infinity, NSNull()] {
            #expect(GPUCounters([key: invalid]).utilization == nil)
        }
        #expect(GPUCounters(["Renderer Utilization %": 100, "Tiler Utilization %": 50]).utilization == nil)
        #expect(GPUCounters(nil).utilization == nil)
    }

    @Test func archivesBothActivityAndIdle() {
        var history = History()
        let rows = [sample(0, 32), sample(5, 0), sample(10, 51), sample(15, 93), sample(20, 43), sample(30, 45)]
        for row in rows { _ = history.add(row) }
        #expect(history.archived.map(\.gpuUtilization) == [32, 0, 93, 45])
        #expect(history.archived == [rows[0], rows[1], rows[3], rows[5]])
    }

    @Test func missingActivityAndSleepBreakTheLine() throws {
        var history = History()
        let rows = [sample(0, 32), sample(5, 7), sample(10, nil), sample(15, 0), sample(20, 99, reset: true)]
        for row in rows { _ = history.add(row) }
        #expect(history.archived == rows)
        let impact = ModelImpact(samples: history.archived, sessions: [], domain: rows[0].date...rows[4].date)
        let load = try #require(impact.traces.first { $0.signal == .utilization })
        #expect(load.segments.count == 3)
        #expect(load.peak == nil && load.fraction(rows[2]) == nil && load.fraction(rows[3]) == 0)
        #expect(impact.traces.last?.ceiling == 1000)
        #expect(impact.reading(at: rows[3].date.addingTimeInterval(2)) == nil)
    }

    @Test func activityInsideSessionAndFixedScale() throws {
        let rows = [sample(0, 100), sample(5, 0), sample(10, 51.5), sample(15, 18), sample(20, 98)]
        let point = ModelRecord(model: .init(server: .ollama, key: "test", instance: "test"),
                                name: "example", date: rows[1].date, event: .loaded, bytes: 1024, source: .reported)
        let session = ModelSession(start: point, points: [point], lastSeen: rows[3].date, unloaded: rows[4].date, live: false)
        let impact = ModelImpact(samples: rows, sessions: [session], domain: rows[0].date...rows[4].date)
        let load = try #require(impact.traces.first { $0.signal == .utilization })
        #expect(load.peak == rows[2])
        #expect(load.ceiling == 100 && load.fraction(rows[2]) == 0.515)
        #expect(load.signal.text(rows[1], scale: .init(fahrenheit: true)) == "0%")
        #expect(load.signal.text(rows[4], scale: .init(fahrenheit: false)) == "98%")
        #expect(load.signal.text(nil, scale: .init(fahrenheit: false)) == Format.missing)
    }

    @Test func oldHistoryAndCSV() throws {
        let old = sample(0, nil)
        let rows = [old, sample(10, 0), sample(20, 95)]
        let data = try JSONEncoder().encode(rows)
        let restored = try JSONDecoder().decode([Reading].self, from: data)
        #expect(restored == rows)
        #expect(!CSV.power([old]).contains("gpu_utilization_percent"))
        let csv = CSV.power(restored).components(separatedBy: "\r\n").dropLast().map { $0.components(separatedBy: ",") }
        #expect(csv.map { $0.last ?? "" } == ["gpu_utilization_percent", "", "0.0", "95.0"])
        #expect(Set(csv.map(\.count)).count == 1)
    }
}
