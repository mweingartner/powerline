import Foundation

struct Fan: Identifiable, Sendable, Equatable {
    let id: Int
    let rpm: Int?
    let maximumRPM: Int?

    var title: String { "Fan \(id + 1)" }
    var fraction: Double? {
        guard let rpm, let maximumRPM, maximumRPM > 0 else { return nil }
        return min(1, Double(rpm) / Double(maximumRPM))
    }

    // Slow the visual rotation so blades remain distinguishable. Actual
    // speeds are shown numerically, even when system motion is disabled.
    var secondsPerTurn: Double? {
        guard let rpm, rpm > 0 else { return nil }
        return 1 / min(1.45, max(0.12, Double(rpm) / 4_800))
    }

    static func text(_ rpm: Int?) -> String {
        rpm.map { $0.formatted() + " RPM" } ?? Format.missing
    }

    static func decode(type: String, bytes: ArraySlice<UInt8>) -> Int? {
        let speed: Double
        switch (type, bytes.count) {
        case ("flt ", 4):
            let bits = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            speed = Double(Float(bitPattern: UInt32(littleEndian: bits)))
        case ("fpe2", 2):
            let bits = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }
            speed = Double(UInt16(bigEndian: bits)) / 4
        default:
            return nil
        }
        guard speed.isFinite, (0...30_000).contains(speed) else { return nil }
        return Int(speed.rounded())
    }
}

extension Reading {
    func speed(_ index: Int) -> Int? {
        guard let fanRPM, fanRPM.indices.contains(index) else { return nil }
        return fanRPM[index]
    }

    // The first sample, a gap, or a missing tachometer cannot establish a start.
    func starts(_ index: Int, after previous: Reading) -> Bool {
        !newSegment && (0...75).contains(date.timeIntervalSince(previous.date))
            && previous.speed(index) == 0 && (speed(index) ?? 0) > 0
    }

    func fanStateChanged(from previous: Reading) -> Bool {
        let count = max(fanRPM?.count ?? 0, previous.fanRPM?.count ?? 0)
        return (0..<count).contains { i in
            speed(i).map { $0 > 0 } != previous.speed(i).map { $0 > 0 }
        }
    }
}

struct FanTrace: Identifiable, Sendable {
    let id: Int
    let series: Series
    let starts: [Reading]
    let peakReading: Reading?

    init(index: Int, samples: [Reading]) {
        id = index
        series = Series(samples, limit: 400) { $0.speed(index).map(Double.init) }
        if let high = series.maxValue {
            peakReading = samples.first { $0.speed(index) == Int(high) }
        } else {
            peakReading = nil
        }
        starts = zip(samples, samples.dropFirst()).compactMap { prior, next in
            next.starts(index, after: prior) ? next : nil
        }
    }

    var peak: Int? { series.maxValue.map { Int($0) } }
}

struct CoolingHistory {
    let samples: [Reading]
    let temperature: Series
    let traces: [FanTrace]
    let times: ClosedRange<Date>
    let speedLimit: Double

    init(samples: [Reading], sensor: TemperatureSensor, liveCount: Int) {
        self.samples = samples
        let temp = Series(samples, key: sensor.key)
        temperature = temp
        let count = max(liveCount, samples.lazy.compactMap { $0.fanRPM?.count }.max() ?? 0)
        let lines = (0..<count).map { FanTrace(index: $0, samples: samples) }
        traces = lines
        times = samples.chartTimes
        let peak = lines.compactMap(\.series.maxValue).max() ?? 0
        speedLimit = max(1_000, ceil(peak * 1.08 / 500) * 500)
    }

    func nearest(to date: Date) -> Reading? { samples.nearest(to: date) }
}
