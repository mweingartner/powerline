import Foundation
import Testing
@testable import Powerline

struct ModelImpactTests {
    private func date(_ seconds: Int) -> Date { Date(timeIntervalSinceReferenceDate: Double(seconds)) }

    private func reading(_ t: Int, _ watts: Double? = 8, gpu: Double? = 45,
                         rpm: [Int?]? = [0, 0], reset: Bool = false, estimated: Bool = false) -> Reading {
        var p = Power()
        p.system = watts
        if estimated { p.estimates.insert("system") }
        p.gpuCelsius = gpu
        p.cpuCelsius = 110
        p.input = 140
        p.fans = rpm?.enumerated().map { Fan(id: $0.offset, rpm: $0.element, maximumRPM: nil) }
        return Reading(p, at: date(t), newSegment: reset)
    }

    private func session(_ start: Int, _ end: Int, unloaded: Bool = true) -> ModelSession {
        let point = ModelRecord(model: .init(server: .studio, key: "gpu", instance: "test"),
                                name: "model", date: date(start), event: .loaded, bytes: nil, source: .unknown)
        return ModelSession(start: point, points: [point], lastSeen: date(end),
                            unloaded: unloaded ? date(end) : nil, live: !unloaded)
    }

    @Test func scopeAndPeaksUseOnlyObservedLoadedPeriods() {
        let samples = [
            reading(0, 104), reading(10, 28, gpu: 45, rpm: [1200, 1000]),
            reading(20, 19, gpu: 61, rpm: [900, 1800]), reading(30, 120, gpu: 88, rpm: [5400, 5000]),
            reading(40, 98, gpu: 90, rpm: [3000, 3100]), reading(50, 11, gpu: 50, rpm: [0, 0]),
            reading(60, 21, gpu: 78, rpm: [1700, 1200]), reading(70, 150)
        ]
        let data = ModelImpact(samples: samples, sessions: [session(10, 30), session(50, 60, unloaded: false)],
                               domain: date(0)...date(65))
        #expect(data.samples.count == 7)
        #expect(data.traces.map(\.signal) == [.power, .gpu, .fan(0), .fan(1)])
        #expect(data.traces.map { $0.peak?.date } == [date(10), date(60), date(60), date(20)])
        #expect(data.traces[0].peak?.system == 28 && data.traces[1].peak?.gpuCelsius == 78)
        #expect(data.traces[0].ceiling >= 120)
        #expect(data.traces[2].ceiling == data.traces[3].ceiling)
        #expect(data.traces[3].ceiling >= 5400)
        #expect(data.reading(at: date(40))?.system == 98)
        #expect(data.reading(at: date(70)) == nil)
    }

    @Test func gapsStoppedFansAndMissingSensors() {
        let samples = [
            reading(0, 11, gpu: 42, rpm: [0,nil]), reading(5, nil, gpu: 47, rpm: [0,nil]),
            reading(10, 20, gpu: nil, rpm: [nil,nil]), reading(15, 9, gpu: 44, rpm: [0,nil]),
            reading(20, 21, reset: true), reading(110, 7, gpu: 53, rpm: nil)
        ]
        let data = ModelImpact(samples: samples, sessions: [session(0, 20)], domain: date(0)...date(110))
        #expect(data.reading(at: date(18)) == nil)
        #expect(data.reading(at: date(35)) == nil)
        #expect(data.reading(at: date(6))?.system == nil)
        #expect(data.traces[0].segments.count == 4)
        #expect(data.traces[1].segments.count == 4)
        #expect(data.traces[2].fraction(data.reading(at: date(5))) == 0)
        #expect(data.traces[3].fraction(data.reading(at: date(5))) == nil)
        #expect(data.traces[2].peak?.speed(0) == 0 && data.traces[3].peak == nil)
    }

    @Test func cursorFindsRawSampleAfterChartReduction() throws {
        let samples = (0..<1500).map { i in
            reading(i, i == 201 ? 120 : 20, gpu: Double(i % 48) + 40, rpm: [i, i+5])
        }
        let data = ModelImpact(samples: samples, sessions: [session(0, 1500)], domain: date(0)...date(1500), limit: 60)
        let row = try #require(data.reading(at: date(543)))
        #expect(row.date == date(543) && row.speed(1) == 548 && row.gpuCelsius == 55)
        #expect(data.traces.allSatisfy { $0.segments[0].points.count <= 62 })
        #expect(data.traces[0].segments[0].points.contains { $0.date == date(201) })
        #expect(data.traces[0].peak?.system == 120)
        #expect(data.traces[2].fraction(row) == Double(543) / data.traces[2].ceiling)
    }

    @Test func supportsFanlessAndMissingData() {
        let rows = [reading(0, nil, gpu: nil, rpm: nil), reading(5, 0, gpu: nil, rpm: [])]
        let data = ModelImpact(samples: rows, sessions: [session(2, 3)], domain: date(0)...date(10))
        #expect(data.traces.count == 2 && data.traces[1].segments.isEmpty)
        #expect(data.traces[0].peak == nil && data.traces[0].fraction(rows[1]) == 0)
        #expect(data.traces[1].fraction(rows[1]) == nil)
        #expect(data.traces[0].segments.first?.points.count == 1)
    }

    @Test func zoomShowsContextAndRespectsWindow() {
        let window = date(0)...date(900)
        #expect(ModelImpact.zoom(session(100, 140), within: window) == date(70)...date(170))
        #expect(ModelImpact.zoom(session(-10, 900), within: window) == window)
        #expect(ModelImpact.zoom(session(890, 900, unloaded: false), within: window) == date(860)...date(900))
    }

    @Test func unitsAndEstimates() {
        let row = reading(0, 44, gpu: 40, rpm: [0], estimated: true)
        let c = TemperatureScale(fahrenheit: false), f = TemperatureScale(fahrenheit: true)
        #expect(ImpactSignal.gpu.text(row, scale: c) == c.text(40))
        #expect(ImpactSignal.gpu.text(row, scale: f) == f.text(40))
        #expect(ImpactSignal.power.text(row, scale: c) == "≈" + Format.watts(44))
        #expect(ImpactSignal.fan(0).text(row, scale: f) == "0 RPM")
        #expect(ImpactSignal.fan(1).text(row, scale: f) == Format.missing)
    }

    @Test func shortMacPowerSpikeIsSavedWithItsSensorValues() throws {
        var history = History()
        let peak = reading(5, 85, gpu: 54, rpm: [1520,1700])
        for sample in [reading(0, 10, gpu: 51, rpm: [1400,1500]), peak,
                       reading(10, 18, gpu: 59, rpm: [2100,2200]), reading(30, 21, gpu: 65, rpm: [3200,3500])] {
            _ = history.add(sample)
        }
        let archived = try #require(history.archived.first { $0.date == peak.date })
        #expect(archived == peak)
        #expect(history.archived.count == 3)
    }

    @Test func cursorDoesNotSnapOutOfBriefSessionOrAcrossMemoryChange() {
        let rows = [reading(0), reading(10), reading(20), reading(30)]
        var run = session(8, 22)
        var step = run.start
        step.date = date(17)
        step.event = .sample
        run.points.append(step)
        let sessions = [session(2, 4), run]
        let data = ModelImpact(samples: rows, sessions: sessions, domain: date(0)...date(30))
        #expect(data.reading(at: date(3), sessions: sessions) == nil)
        #expect(data.reading(at: date(7), sessions: sessions) == nil)
        #expect(data.reading(at: date(9), sessions: sessions)?.date == date(10))
        #expect(data.reading(at: date(16), sessions: sessions) == nil)
        #expect(data.reading(at: date(18), sessions: sessions)?.date == date(20))
        #expect(data.reading(at: date(29), sessions: sessions)?.date == date(30))
    }
}
