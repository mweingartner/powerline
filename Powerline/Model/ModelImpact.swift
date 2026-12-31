import Foundation

/// Mac-wide signals share a clock with model history but have independent
/// physical units. Both fans use the same RPM scale, including when one is hidden.
enum ImpactSignal: Hashable, Identifiable {
    case utilization, power, gpu, fan(Int)

    var id: String {
        switch self {
        case .utilization: "utilization"
        case .power: "power"
        case .gpu: "gpu"
        case .fan(let n): "fan\(n + 1)"
        }
    }

    var title: String {
        switch self {
        case .utilization: "GPU utilization"
        case .power: "Mac power"
        case .gpu: "GPU temp"
        case .fan(let n): "Fan \(n + 1)"
        }
    }

    func value(_ sample: Reading) -> Double? {
        switch self {
        case .utilization: sample.gpuUtilization
        case .power: sample.system
        case .gpu: sample.gpuCelsius
        case .fan(let n): sample.speed(n).map(Double.init)
        }
    }

    func text(_ sample: Reading?, scale: TemperatureScale) -> String {
        guard let sample, let value = value(sample) else { return Format.missing }
        switch self {
        case .utilization: return value.formatted(.number.precision(.fractionLength(0...1))) + "%"
        case .power: return (sample.estimates.contains("system") ? "≈" : "") + Format.watts(value)
        case .gpu: return scale.text(value)
        case .fan(let n): return Fan.text(sample.speed(n))
        }
    }
}

struct ImpactTrace: Identifiable {
    let signal: ImpactSignal
    var id: String { signal.id }
    let peak: Reading?
    let segments: [Segment]
    let ceiling: Double

    struct Segment: Identifiable {
        let id: Int
        let points: [Point]
    }

    struct Point {
        let date: Date
        let fraction: Double
    }

    func fraction(_ sample: Reading?) -> Double? {
        sample.flatMap(signal.value).map { $0 / ceiling }
    }
}

struct ModelImpact {
    let samples: [Reading]
    let traces: [ImpactTrace]

    /// Show enough of the surroundings to see changes in power and cooling.
    /// Keep the model selection and the actual chart within the chosen range.
    static func zoom(_ session: ModelSession, within window: ClosedRange<Date>) -> ClosedRange<Date> {
        let margin = min(180, max(30, session.duration * 0.15))
        return max(window.lowerBound, session.start.date.addingTimeInterval(-margin))...min(window.upperBound, session.end.addingTimeInterval(margin))
    }

    init(samples all: [Reading], sessions: [ModelSession], domain: ClosedRange<Date>, limit: Int = 480) {
        let samples = all.filter { domain.contains($0.date) }
        self.samples = samples
        let count = all.lazy.compactMap { $0.fanRPM?.count }.max() ?? 0
        var signals: [ImpactSignal] = [.power, .gpu] + (0..<count).map(ImpactSignal.fan)
        if all.contains(where: { $0.gpuUtilization != nil }) {
            signals.insert(.utilization, at: 0)
        }
        // Timeline sessions and power samples are independently timestamped.
        // Compute the peaks from raw samples, excluding the surrounding context
        // and the first poll where a model is known to have disappeared.
        var index = 0
        var peaks: [ImpactSignal: Reading] = [:]
        for sample in samples {
            while index < sessions.count && sessions[index].end < sample.date { index += 1 }
            guard index < sessions.count else { break }
            let session = sessions[index]
            guard session.start.date <= sample.date, sample.date != session.unloaded else { continue }
            for signal in signals {
                if let value = signal.value(sample), value > (peaks[signal].flatMap(signal.value) ?? -.infinity) {
                    peaks[signal] = sample
                }
            }
        }
        let series = signals.map { signal in Series(samples, limit: limit, value: signal.value) }
        let fanPeak = series.suffix(count).compactMap(\.maxValue).max() ?? 0
        let rpm = max(1_000, ceil(fanPeak * 1.05 / 1_000) * 1_000)
        traces = zip(signals, series).map { signal, data in
            let high = data.maxValue ?? 0
            let ceiling: Double
            switch signal {
            case .utilization: ceiling = 100
            case .power:
                let quantum: Double = high > 80 ? 40 : (high > 20 ? 20 : 4)
                ceiling = max(quantum, ceil(high * 1.05 / quantum) * quantum)
            case .gpu:
                // A Celsius scale converted at each tick preserves the physical
                // position of the trace when switching temperature units.
                ceiling = max(100, ceil(high * 1.03 / 20) * 20)
            case .fan: ceiling = rpm
            }
            var segments = [ImpactTrace.Segment]()
            var points = [ImpactTrace.Point]()
            var previous: Int?
            for point in data.points {
                if let previous, previous != point.segment {
                    segments.append(.init(id: previous, points: points))
                    points = []
                }
                points.append(.init(date: point.date, fraction: point.value / ceiling))
                previous = point.segment
            }
            if let previous { segments.append(.init(id: previous, points: points)) }
            return ImpactTrace(signal: signal, peak: peaks[signal], segments: segments, ceiling: ceiling)
        }
    }

    /// Snap all enabled sensors to the same original sample. Never interpolate
    /// through sleep, a new monitoring run or an absent sensor.
    func reading(at date: Date, sessions: [ModelSession] = []) -> Reading? {
        guard let closest = samples.nearest(to: date) else { return nil }
        // A brief model session or allocation change may fall between two
        // sensor checks. Don't snap the cursor across that boundary.
        if !sessions.isEmpty {
            func step(at time: Date) -> Date? {
                sessions.last(where: { $0.start.date <= time })?.value(at: time)?.date
            }
            guard step(at: date) == step(at: closest.date) else { return nil }
        }
        return closest
    }
}
