import Foundation
import Testing
@testable import Powerline

struct TemperatureTests {
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)
    private func sample(_ offset: Double, cpu: Double?, gpu: Double? = nil, pack: Double? = nil, reset: Bool = false) -> Reading {
        var p = Power()
        p.cpuCelsius = cpu
        p.gpuCelsius = gpu
        p.celsius = pack
        return Reading(p, at: origin.addingTimeInterval(offset), newSegment: reset)
    }

    @Test func classificationAndSentinels() {
        #if arch(arm64)
        #expect(TemperatureSensor.identify("Tp00") == .cpu)
        #expect(TemperatureSensor.identify("Te05") == .cpu)
        #expect(TemperatureSensor.identify("Tg08") == .gpu)
        #endif
        #expect(TemperatureSensor.identify("TB0T") == .battery)
        #expect(TemperatureSensor.identify("TS0P") == nil)
        #expect(TemperatureSensor.identify("Tp") == nil)
        for n in [Double.nan, .infinity, -.infinity, -4.0, 0.0, 5.2, 512] {
            #expect(!TemperatureSensor.cpu.valid(n))
        }
        #expect(TemperatureSensor.cpu.valid(97.75))
        #expect(TemperatureSensor.battery.valid(38.2))
    }

    @Test func scalesAndGraphBounds() {
        let c = TemperatureScale(fahrenheit: false)
        let f = TemperatureScale(fahrenheit: true)
        #expect(c.convert(55) == 55)
        #expect(f.convert(55) == 131)
        #expect(c.text(38.2).hasSuffix("°C"))
        #expect(f.text(38.2).hasSuffix("°F"))
        #expect(f.text(nil) == Format.missing)
        #expect(c.text(.nan) == Format.missing)
        #expect(c.domain(low: 45, high: 45) == 40...50)
        #expect(f.domain(low: 20, high: 80).contains(176))
    }

    @Test func archiveRetainsSpikesWithOriginalTimes() {
        var history = History()
        let first = sample(0, cpu: 52, gpu: 44, pack: 34)
        _ = history.add(first)
        let cpuPeak = sample(10, cpu: 86, gpu: 45, pack: 35)
        let gpuPeak = sample(15, cpu: 60, gpu: 72, pack: 38)
        _ = history.add(cpuPeak)
        _ = history.add(gpuPeak)
        let end = sample(30, cpu: 55, gpu: 42, pack: 36)
        let recorded = history.add(end)
        #expect(recorded == [cpuPeak, gpuPeak, end])
        #expect(history.samples == [first, cpuPeak, gpuPeak, end])
        _ = history.add(sample(1050, cpu: 43, reset: true))
        #expect(history.recent.count == 1)
        #expect(Series(history.samples, key: TemperatureSensor.cpu.key).maxValue == 86)
        #expect(Series(history.samples, key: TemperatureSensor.gpu.key).maxValue == 72)
        #expect(Series(history.samples, key: TemperatureSensor.battery.key).maxValue == 38)
        #expect(Set(history.samples.map(\.date)).count == history.samples.count)
    }

    @Test func missingSensorBreaksGraphAndOldLogsLoad() throws {
        let old = Data(#"{"date":1,"state":"Charging","system":15,"estimates":[],"newSegment":false}"#.utf8)
        let legacy = try JSONDecoder().decode(Reading.self, from: old)
        #expect(legacy.cpuCelsius == nil && legacy.gpuCelsius == nil && legacy.batteryCelsius == nil)
        let points = [legacy, sample(5, cpu: 43), sample(10, cpu: nil), sample(15, cpu: 49)]
        let line = Series(points, key: \.cpuCelsius)
        #expect(line.points.map(\.segment) == [1, 2])
        #expect(line.minValue == 43)
        #expect(Series(points, key: \.gpuCelsius).points.isEmpty)
    }

    @Test func roundTripAndExport() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let record = sample(0, cpu: 61.25, gpu: 50.5, pack: 33)
        try await LogStore(directory: dir).append(record)
        let restored = try await LogStore(directory: dir).load(now: origin)
        #expect(restored == [record])
        let csv = CSV.power(restored)
        #expect(csv.contains("cpu_peak_C,gpu_peak_C,battery_C"))
        #expect(csv.contains(",61.25,50.5,33.0\r\n"))
    }

    @Test func hardwareReadIsOptionalAndPreservesPackReading() {
        var power = Power()
        power.celsius = 36.5
        ThermalSensors().read(into: &power)
        #expect(power.celsius == 36.5)
        if let v = power.cpuCelsius { #expect(TemperatureSensor.cpu.valid(v)) }
        if let v = power.gpuCelsius { #expect(TemperatureSensor.gpu.valid(v)) }
    }
}
