import Testing
import Foundation
@testable import Powerline

struct UsageTests {
    private let app = AppIdentity(pid: 11, name: "Test", path: "/Applications/Test.app", visible: true)
    private func counter(_ energy: UInt64, start: UInt64 = 1, cpu: Double = 0) -> ProcessCounter {
        .init(app: app, start: start, nanojoules: energy, cpuSeconds: cpu, footprint: 1_024, wakeups: UInt64(cpu * 20), name: "Test")
    }

    @Test func helperGrouping() {
        let path = "/Applications/Test.app/Contents/Helpers/Renderer.app/Contents/MacOS/Renderer"
        #expect(AppIdentity.fromExecutable(path, pid: 45, name: "Render").group == app.group)
        #expect(!AppIdentity.fromExecutable("/usr/bin/syslog", pid: 9, name: "syslog").visible)
    }

    @Test func powerIsEnergyPerSecond() throws {
        var metrics = UsageAccumulator()
        let first = metrics.update([11: counter(1), 12: counter(1)], apps: [app], at: 10, total: 8)
        #expect(first.rows.first?.watts == nil)
        let report = metrics.update([11: counter(2_000_000_001, cpu: 2), 12: counter(1_000_000_001, cpu: 1)], apps: [app], at: 12, total: 8)
        let group = try #require(report.apps.first)
        #expect(group.watts == 1.5)
        #expect(group.cpu == 150)
        #expect(group.wakes == 30)
        #expect(group.bytes == 2048)
        #expect(group.processes.count == 2)
        #expect(abs((group.wattHours ?? -1) * 3600 - 3) < 0.00001)
        #expect(report.readable == 2)
        #expect(report.total == 8)
    }

    @Test func noCountersIsNotZero() {
        var metrics = UsageAccumulator()
        _ = metrics.update([11: counter(0)], apps: [app], at: 2, total: 1)
        #expect(metrics.update([11: counter(0)], apps: [app], at: 4, total: 1).rows.first?.watts == nil)
        let hidden = metrics.update([:], apps: [app], at: 6, total: 1)
        #expect(hidden.rows.count == 1)
        #expect(hidden.rows.first?.watts == nil)
        #expect(hidden.rows.first?.partial == true)
    }

    @Test func resetsAndGaps() {
        var tracker = UsageAccumulator()
        _ = tracker.update([11: counter(100)], apps: [], at: 0, total: 1)
        #expect(tracker.update([11: counter(110, start: 2)], apps: [], at: 5, total: 1).rows.first?.watts == nil)
        #expect(tracker.update([11: counter(10, start: 2)], apps: [], at: 10, total: 1).rows.first?.watts == nil)
        #expect(tracker.update([11: counter(10, start: 2)], apps: [], at: 20, total: 1).rows.first?.watts == 0)
        #expect(tracker.update([11: counter(100, start: 2)], apps: [], at: 200, total: 1).rows.first?.watts == nil)
        tracker.resetBaseline()
        #expect(tracker.update([11: counter(110, start: 2)], apps: [], at: 205, total: 1).rows.first?.watts == nil)
    }

    @Test func localSampler() {
        var sampler = ProcessSampler()
        let report = sampler.read(apps: [], reset: true)
        #expect(report.total > 0)
        #expect(report.readable > 0)
        #expect(report.rows.contains { $0.processes.contains { $0.id == getpid() } })
    }
}
