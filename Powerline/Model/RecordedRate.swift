import Foundation

/// A rolling estimate, timestamped when observed on the session clock.
/// Socket addresses, counters and client messages never enter the recording.
struct RecordedRate: Codable, Sendable, Equatable {
    let model: LoadedModel.ID
    let elapsed: Double
    let rate: Double
    let path: RunnerTraffic.Path

    var speed: String { "≈" + Format.number(rate) + " tok/s" }
}

struct PlaybackRates {
    struct Interval {
        let sample: RecordedRate
        var end: Double
        var start: Double { sample.elapsed }
    }

    private(set) var intervals: [Interval] = []
    private(set) var sampled = Set<UUID>()
    private(set) var observed: [InferenceRun] = []

    // Midpoints belong to the inventory at the previous hardware frame.
    // Limit the hold to one sampling interval plus scheduling tolerance.
    static func collect(_ session: Recording) -> [LoadedModel.ID: [Interval]] {
        var result = [LoadedModel.ID: [Interval]]()
        for (i, frame) in session.frames.enumerated() {
            guard let rates = frame.rates else { continue }
            for rate in rates {
                let t = rate.elapsed
                guard t >= 0, t <= frame.elapsed, (0.000001...1e7).contains(rate.rate) else { continue }
                let index = t == frame.elapsed ? i : i - 1
                guard index >= 0, t >= session.frames[index].elapsed,
                      let inventory = session.frames[index].inventory, inventory.enabled,
                      inventory.entry(rate.model) != nil else { continue }
                let next = index + 1
                let limit = next < session.frames.count ? session.frames[next].elapsed : session.length.nextUp
                result[rate.model, default: []].append(Interval(sample: rate, end: min(t + 0.75, limit)))
            }
        }
        return result
    }

    init(_ points: [Interval] = [], runs: [InferenceRun] = []) {
        // Completed timings and sampled throughput describe different things.
        // Where timings are missing (including Stop mid-response), keep each
        // continuous observed stretch navigable without inventing token totals.
        var next = 0, active = [InferenceRun]()
        var lastEnd = -Double.infinity
        for var point in points.sorted(by: { $0.start < $1.start }) {
            let t = point.start
            guard t < point.end, intervals.last?.start != t else { continue }
            if let last = intervals.last, last.end > t { intervals[intervals.count - 1].end = t }
            while next < runs.count, runs[next].start <= t {
                active.append(runs[next])
                next += 1
            }
            for run in active where run.end <= t { lastEnd = max(lastEnd, run.end) }
            active.removeAll { $0.end <= t }
            // A completion can arrive after the last counter snapshot. A
            // trailing flush cannot establish a new two-interval stream.
            if active.isEmpty, t - lastEnd < 0.75 { continue }
            if let run = active.last {
                point.end = min(point.end, run.end)
                sampled.formUnion(active.map(\.id))
            } else {
                if next < runs.count { point.end = min(point.end, runs[next].start) }
                let prior = observed.last.flatMap { $0.end >= t ? observed.removeLast() : nil }
                observed.append(InferenceRun(id: prior?.id ?? UUID(), model: point.sample.model,
                    start: prior?.start ?? t, end: point.end, tokens: nil, rate: nil, source: .sampled))
            }
            intervals.append(point)
        }
    }

    func at(_ time: Double) -> RecordedRate? {
        var low = 0, high = intervals.count
        while low < high {
            let mid = (low + high) / 2
            if intervals[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0, time < intervals[low - 1].end else { return nil }
        return intervals[low - 1].sample
    }
}
