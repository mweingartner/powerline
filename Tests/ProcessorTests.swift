import Foundation
import Testing
@testable import Powerline

struct ProcessorTests {
    private func ticks(_ user: UInt32, _ system: UInt32, _ idle: UInt32, _ nice: UInt32 = 0) -> CPUTicks {
        CPUTicks(user: user, system: system, idle: idle, nice: nice)
    }

    private func reading(_ second: Int, _ ticks: [CPUTicks]?, _ neural: NeuralCounters? = nil) -> ProcessorSample {
        ProcessorSample(date: Date(timeIntervalSince1970: Double(second)), ticks: ticks,
                        gpu: GPUCounters(["Device Utilization %": 76, "Renderer Utilization %": 72, "Tiler Utilization %": 18]),
                        neural: neural)
    }

    @Test func tickPercentagesAndCounterResets() throws {
        let zero = ticks(0, 0, 0)
        let sample = ticks(12, 13, 71, 4)
        let load = try #require(sample.change(since: zero))
        #expect(load.user == 16 && load.system == 13 && load.busy == 29 && load.idle == 71)
        #expect(ticks(50, 50, 0).change(since: zero)?.busy == 100)
        #expect(ticks(0, 0, 50).change(since: zero)?.busy == 0)
        #expect(sample.change(since: sample) == nil)
        #expect(zero.change(since: sample) == nil)
        #expect(ticks(4, 0, 90).change(since: ticks(.max - 5, 0, 0))?.busy == 10)
        #expect(CPULoad.mean([nil, load, .init(user: 0, system: 5)])?.busy == 17)
        #expect(CPULoad.mean([nil]) == nil)
    }

    @Test func dynamicCoreGroupsValidateBothSources() {
        let m5 = ProcessorHardware.groups(count: 3, types: [2: "P", 1: "M", 0: "M"], levels: ["Super": 1, "Performance": 2])
        #expect(m5 == [.init(name: "Performance", cores: [0,1]), .init(name: "Super", cores: [2])])
        let earlier = ProcessorHardware.groups(count: 3, types: [2: "E", 1: "P", 0: "E"], levels: ["Efficiency": 2, "Performance": 1])
        #expect(earlier == [.init(name: "Efficiency", cores: [0,2]), .init(name: "Performance", cores: [1])])
        for types in [[0: "P"], [1: "Q", 0: "M"], [0: "P", 1: "P"]] {
            let grouped = ProcessorHardware.groups(count: 2, types: types, levels: ["Super": 1, "Performance": 1])
            #expect(grouped == [.init(name: "All", cores: [0,1])])
        }
    }

    @Test func retentionAndRange() {
        var log = ProcessorHistory()
        for i: UInt32 in 0...1200 {
            log.add(reading(Int(i), [ticks(i, i, i * 2)]))
        }
        #expect(log.frames.count == 901)
        #expect(log.samples(in: .minute).count == 61)
        #expect(log.samples(in: .five).count == 301)
        #expect(log.samples(in: .fifteen).count == 901)
        #expect(log.frames.first?.cpu?.busy == 50)
        log.add(reading(1200, [ticks(0,0,0)]))
        #expect(log.frames.last?.cpu?.busy == 50)
        log.add(reading(0, [ticks(0,0,0)]))
        #expect(log.frames.count == 1 && log.frames.last?.cpu == nil)
    }

    @Test func nearestReadingDoesNotBridgePausesOrSleep() throws {
        var log = ProcessorHistory()
        log.add(reading(0, [ticks(0,0,0)]))
        log.add(reading(5, [ticks(1,1,8)]))
        log.interrupt()
        log.add(reading(10, [ticks(1,1,18)]))
        log.add(reading(15, [ticks(2,4,24)]))
        log.add(reading(130, [ticks(40,4,100)]))
        let window = ProcessorWindow(log.frames)
        #expect(log.frames.map(\.newSegment) == [true, false, true, false, true])
        #expect(log.frames.map { $0.cpu?.busy } == [nil,20,nil,40,nil])
        #expect(window.nearest(Date(timeIntervalSince1970: 4))?.cpu?.busy == 20)
        #expect(window.nearest(Date(timeIntervalSince1970: 7)) == nil)
        #expect(window.nearest(Date(timeIntervalSince1970: 100)) == nil)
        #expect(window.nearest(Date(timeIntervalSince1970: 130))?.gpu.renderer == 72)
        #expect(window.fraction(window.end) == 1 && window.fraction(window.start) == 0)
        log.add(reading(131, [ticks(0,0,0), ticks(0,0,0)]))
        #expect(log.frames.count == 1 && log.coreCount == 2 && log.frames[0].cpu == nil)
    }

    @Test func validatesIndependentGPUChannels() {
        let values = GPUCounters(["Renderer Utilization %": 100.0, "Tiler Utilization %": 0])
        #expect(values.renderer == 100 && values.tiler == 0 && values.utilization == nil)
        for bad: Any in [true, false, "0", -1, 101, Double.nan, Double.infinity] {
            let invalid = GPUCounters(["Renderer Utilization %": bad, "Tiler Utilization %": bad])
            #expect(invalid.renderer == nil && invalid.tiler == nil)
        }
    }

    private func counters(_ a: [Int64], _ b: [Int64]) -> NeuralCounters {
        NeuralCounters(links: [
            "PMP0/ANE L0 RD+WR": .init(traffic: .combined, bins: a)!,
            "PMP0/ANE L1 RD+WR": .init(traffic: .combined, bins: b)!,
            "PMP0/ANE L0 RD": .init(traffic: .read, bins: [a[0], 0])!
        ])
    }

    @Test func memorySamplesAreWeightedAcrossLinks() {
        let old = counters([100,50,10], [45,0,0])
        let now = counters([120,60,10], [95,10,10])
        let traffic = NeuralActivity(current: now, previous: old)
        #expect(traffic.combined == 30 && traffic.read == 0 && traffic.write == nil)
        #expect(NeuralActivity(current: old, previous: old).combined == nil)
        #expect(NeuralActivity(current: old, previous: now).combined == nil)
        #expect(NeuralActivity(current: now, previous: nil).combined == nil)
        #expect(NeuralActivity(current: nil, previous: old).read == nil)
        #expect(NeuralActivity(current: now, previous: NeuralCounters(links: [:])).combined == nil)
        #expect(NeuralActivity(current: now, previous: counters([10,10], [10,0])).combined == nil)
    }

    @Test func excludesInvalidAndUnrelatedCounters() {
        #expect(NeuralSensor.identify("ANE L0 RD+WR") == .combined)
        #expect(NeuralSensor.identify("ANE L1 RD") == .read)
        #expect(NeuralSensor.identify("ANE L1 WR") == .write)
        for name in ["ANE Engine", "ANE0", "AGX L0 RD", "ANE L0 STATUS", "ANE L RD", "ANE L1 RD extra"] {
            #expect(NeuralSensor.identify(name) == nil)
        }
        #expect(NeuralCounters.Histogram(traffic: .read, bins: [-1,4]) == nil)
        #expect(NeuralCounters.Histogram(traffic: .combined, bins: [88]) == nil)
    }

    @Test func cpuFailureIsIndependentOfNeuralAndGPUReadings() throws {
        var log = ProcessorHistory()
        log.add(reading(0, [ticks(0,0,0)], counters([0,0], [0,0])))
        log.add(reading(1, nil, counters([1,1], [1,1])))
        log.add(reading(2, nil, counters([2,2], [2,2])))
        let last = try #require(log.frames.last)
        #expect(last.neural.combined == 50 && last.gpu.utilization == 76 && last.cpu == nil)
        #expect(!last.newSegment)
        log.interrupt()
        log.add(reading(3, nil, counters([3,3], [3,3])))
        #expect(log.frames.last?.neural.combined == nil)
        log.add(reading(4, [ticks(2,2,3)]))
        #expect(log.frames.last?.cpu == nil)
    }

    @Test func processorCSVSeparatesScopesAndPreservesMissingData() {
        var log = ProcessorHistory()
        log.add(reading(0, [ticks(0,0,0),ticks(1,0,0)], counters([0,0], [0,0])))
        log.add(reading(1, [ticks(10,5,85),ticks(1,0,100)], counters([17,3], [83,97])))
        let rows = CSV.processors(log.frames).components(separatedBy: "\r\n").dropLast().map { $0.components(separatedBy: ",") }
        #expect(rows.count == 3 && rows.allSatisfy { $0.count == 13 })
        #expect(rows[0].suffix(2) == ["core_1_percent","core_2_percent"])
        #expect(rows[1][2] == "" && rows[1][12] == "")
        #expect(Array(rows[2].dropFirst(2)) == ["7.5","5.0","2.5","76.0","72.0","18.0","50.0","0.0","","15.0","0.0"])
    }

    @Test func liveMachCountersAndLayoutAgree() throws {
        let counters = try #require(CPUTicks.read())
        #expect(counters.count == ProcessInfo.processInfo.processorCount)
        #expect(ProcessorHardware.current.groups.flatMap(\.cores).sorted() == Array(counters.indices))
        #expect(!counters.isEmpty)
    }
}
