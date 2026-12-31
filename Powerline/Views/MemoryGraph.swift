import SwiftUI
import Charts

private enum MemoryMetric: String, CaseIterable {
    case used = "Used", available = "Available", wired = "Wired", swap = "Swap"
    var key: KeyPath<Reading, Double?> {
        switch self {
        case .used: \.usedGiB
        case .available: \.availableGiB
        case .wired: \.wiredGiB
        case .swap: \.swapGiB
        }
    }
}

struct MemoryGraph: View {
    let samples: [Reading]
    @State private var metric: MemoryMetric = .used

    var body: some View {
        let runs = PressureRun.runs(samples)
        let series = Series(samples, key: metric.key)
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionTitle("Memory Pressure")
                    Picker("Memory reading", selection: $metric) {
                        ForEach(MemoryMetric.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if series.points.isEmpty && runs.isEmpty {
                    Text("No memory samples in this period").foregroundStyle(.secondary)
                } else {
                    MemoryPlots(samples: samples, metric: metric, series: series, runs: runs,
                                times: samples.chartTimes)
                }
            }
        }
    }
}

private struct MemoryPlots: View {
    let samples: [Reading]
    let metric: MemoryMetric
    let series: Series
    let runs: [PressureRun]
    let times: ClosedRange<Date>
    @AppStorage("fahrenheit") private var fahrenheit = false
    @State private var hovered: Date?

    var body: some View {
        let point = hovered.flatMap { samples.nearest(to: $0) }
        let sample = point ?? samples.last
        let pressure = sample?.memory?.pressure
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(point == nil ? "Latest pressure" : "Pressure at cursor")
                    .font(.callout).foregroundStyle(.secondary)
                Text(pressure?.title ?? Format.missing).font(.system(size: 17, weight: .medium))
                    .foregroundStyle(pressure?.color ?? .secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
            Metric(title: metric.rawValue, value: RAM.text(sample?[keyPath: metric.key]))
            Metric(title: "Peak " + metric.rawValue.lowercased(), value: RAM.text(series.maxValue))
            Metric(title: "GPU budget", value: RAM.text(sample?.memory?.activeLimit, digits: 2))
        }
        if !runs.isEmpty {
            pressurePlot(point).frame(height: 94).accessibilityLabel("System memory pressure over time")
        } else {
            Text("Pressure unavailable").foregroundStyle(.secondary)
        }
        if !series.points.isEmpty {
            amountPlot(point).frame(height: 137).accessibilityLabel("\(metric.rawValue) memory over time in GiB")
        } else {
            Text("No \(metric.rawValue.lowercased()) readings").foregroundStyle(.secondary)
        }
        HStack {
            if let sample {
                Text(sample.date.formatted(date: .abbreviated, time: .standard)).monospacedDigit()
            }
            Spacer()
            Text("Move over either graph to compare the same reading.")
        }.font(.callout).foregroundStyle(.secondary)
        Divider()
        let scale = TemperatureScale(fahrenheit: fahrenheit)
        HStack(spacing: 8) {
            Metric(title: "Mac power", value: Format.watts(sample?.system))
            Metric(title: "CPU", value: scale.text(sample?.cpuCelsius))
            Metric(title: "GPU", value: scale.text(sample?.gpuCelsius))
            ForEach(0..<min(2, sample?.fanRPM?.count ?? 0), id: \.self) { i in
                Metric(title: "Fan \(i + 1)", value: Fan.text(sample?.speed(i)))
            }
        }
    }

    private func pressurePlot(_ point: Reading?) -> some View {
        Chart {
            ForEach(runs) { run in
                RuleMark(xStart: .value("Start", run.start), xEnd: .value("End", run.end),
                         y: .value("Pressure", run.level.rank))
                    .lineStyle(StrokeStyle(lineWidth: 4, lineCap: .round))
                    .foregroundStyle(run.level.color)
                    .accessibilityValue(run.level.title)
                PointMark(x: .value("Time", run.start), y: .value("Pressure", run.level.rank))
                    .symbolSize(35).foregroundStyle(run.level.color)
            }
            if let point {
                RuleMark(x: .value("Time", point.date)).foregroundStyle(.secondary.opacity(0.7))
                if let level = point.memory?.pressure {
                    PointMark(x: .value("Time", point.date), y: .value("Pressure", level.rank))
                        .symbolSize(75).foregroundStyle(level.color)
                }
            }
        }.modifier(PairedAxes(times: times, domain: 0...2, unit: "", hovered: $hovered, pressure: true))
    }

    private func amountPlot(_ point: Reading?) -> some View {
        let upper = max(1, (series.maxValue ?? 1) * 1.1)
        return Chart {
            ForEach(series.points) { p in
                AreaMark(x: .value("Time", p.date), y: .value("GiB", p.value), series: .value("Session", p.segment))
                    .foregroundStyle(.linearGradient(colors: [.load.opacity(0.22), .load.opacity(0.02)],
                                                     startPoint: .top, endPoint: .bottom))
                    .accessibilityHidden(true)
                LineMark(x: .value("Time", p.date), y: .value("GiB", p.value), series: .value("Session", p.segment))
                    .foregroundStyle(Color.load).lineStyle(StrokeStyle(lineWidth: 2.2, lineJoin: .round))
                if p.date == series.points.last?.date {
                    PointMark(x: .value("Time", p.date), y: .value("GiB", p.value))
                        .foregroundStyle(Color.load).symbolSize(38)
                }
            }
            if let point {
                RuleMark(x: .value("Time", point.date)).foregroundStyle(.secondary.opacity(0.7))
                if let value = point[keyPath: metric.key] {
                    PointMark(x: .value("Time", point.date), y: .value("GiB", value))
                        .foregroundStyle(Color.load).symbolSize(65)
                }
            }
        }.modifier(PairedAxes(times: times, domain: 0...upper, unit: "GiB", hovered: $hovered))
    }
}
