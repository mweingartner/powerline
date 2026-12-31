import Testing
import Foundation
@testable import Powerline

struct HistoryTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    func point(_ t: Double, _ watts: Double? = 12, reset: Bool = false) -> Reading {
        var p = Power()
        p.percent = 73
        p.state = .discharging
        p.system = watts
        p.battery = watts.map { -$0 }
        return Reading(p, at: now.addingTimeInterval(t), newSegment: reset)
    }

    @Test func observedEnergy() {
        let data = [point(0, 10), point(30, 20), point(90, 40)]
        let series = Series(data, key: \.system)
        #expect(series.wattHours == 0.625)
        #expect(series.mean == 25)
        #expect(series.maxValue == 40)
        #expect(series.minValue == 10)
    }

    @Test func breaksBetweenObservations() throws {
        let samples = [point(0), point(60), point(300), point(302, reset: true), point(304, nil), point(306)]
        let s = Series(samples, key: \.system)
        #expect(s.points.map(\.segment) == [1, 1, 2, 3, 4])
        let wh = try #require(s.wattHours)
        #expect(abs(wh - 0.2) < 1e-10)
        #expect(Series(samples, key: \.input).wattHours == nil)
    }

    @Test func chartRetainsPeakAndEndpoints() {
        let all = (0..<2_000).map { point(Double($0), $0 == 230 ? 98 : 4) }
        let s = Series(all, key: \.system, limit: 100)
        #expect(s.points.count <= 102)
        #expect(s.points.first?.date == all.first?.date)
        #expect(s.points.last?.date == all.last?.date)
        #expect(s.points.contains { $0.value == 98 })
        #expect(s.points.map(\.date) == s.points.map(\.date).sorted())
    }

    @Test func retentionAndResolution() {
        var h = History()
        let added = h.add(point(-700_000))
        #expect(added.count == 1)
        for t in stride(from: 0, through: 1800, by: 5) { _ = h.add(point(Double(t))) }
        #expect(h.recent.count == 181)
        #expect(h.archived.count == 61)
        #expect(h.samples.count == 211)
        #expect(Set(h.samples.map(\.date)).count == h.samples.count)
        #expect(h.samples.first?.date == now)
    }

    @Test func diskRoundTripAndTornLine() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = LogStore(directory: dir)
        try await log.append(point(-720_000))
        try await log.append(point(-300))
        try await log.append(point(-30))
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let file = try #require(files.first)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"partial\"".utf8))
        try handle.close()
        let reopened = LogStore(directory: dir)
        try await reopened.append(point(-1))
        let entries = try await reopened.load(now: now)
        #expect(entries == [point(-300), point(-30), point(-1)])
    }

    @Test func extendedReadingsAndLegacyLog() throws {
        var power = Power()
        power.adapterRating = 94
        power.inputVoltage = 19.7
        power.inputCurrent = 4.2
        power.wall = 91.6
        power.loss = 8.95
        let text = CSV.power([Reading(power, at: now)])
        #expect(text.contains(",94,19.7,4.2,91.6,8.95,"))
        let old = Data(#"{"date":1,"state":"Charging","system":15,"estimates":[],"newSegment":false}"#.utf8)
        let legacy = try JSONDecoder().decode(Reading.self, from: old)
        #expect(legacy.wall == nil)
        #expect(legacy.system == 15)
    }

    @Test func localFileDate() throws {
        let zone = try #require(TimeZone(secondsFromGMT: -28800))
        let instant = Date(timeIntervalSince1970: 7200)
        #expect(CSV.filename(apps: true, at: instant, timeZone: zone) == "Powerline-apps-1969-12-31.csv")
    }

    @Test func export() {
        let text = CSV.power([point(0)])
        #expect(text.contains("battery_W_positive_charging"))
        #expect(text.contains("73,\"Discharging\",12.0,,-12.0"))
        #expect(CSV.field("a,\"b") == "\"a,\"\"b\"")
        #expect(CSV.field("=1+1") == "\"'=1+1\"")
        #expect(CSV.apps([], date: now).hasPrefix("timestamp,name,pids,estimated_W"))
    }
}
