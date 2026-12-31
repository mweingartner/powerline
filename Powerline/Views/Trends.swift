import SwiftUI
import Charts

struct Plot: View {
    let data: Series
    let color: Color
    var percent = false
    var compact = false
    var window: ClosedRange<Date>?
    var empty = "No readings in this period"
    @State private var selected: Date?

    private func value(_ n: Double) -> String {
        return percent ? "\(Int(n))%" : Format.watts(n)
    }
    private var suffix: String {
        return percent ? "%" : " W"
    }
    private var domain: ClosedRange<Double> {
        if percent { return 0...100 }
        return min(0, (data.minValue ?? 0) * 1.12)...max(1, (data.maxValue ?? 1) * 1.12)
    }
    private var times: ClosedRange<Date> {
        if let window { return window }
        let end = data.points.last?.date ?? .now
        let start = min(end.addingTimeInterval(-60), data.points.first?.date ?? end)
        return start...end
    }
    private var nearest: Series.Point? {
        guard let selected else { return nil }
        return data.points.min { abs($0.date.timeIntervalSince(selected)) < abs($1.date.timeIntervalSince(selected)) }
    }

    var body: some View {
        if data.points.isEmpty {
            Text(empty).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let span = times.upperBound.timeIntervalSince(times.lowerBound)
            let fmt: Date.FormatStyle = span > 86400 ? .dateTime.month(.abbreviated).day() :
                (span < 360 ? .dateTime.hour().minute().second() : .dateTime.hour().minute())
            Chart {
                ForEach(data.points) { p in
                    AreaMark(x: .value("Time", p.date), yStart: .value("Base", 0.0), yEnd: .value("Reading", p.value),
                             series: .value("Period", p.segment))
                        .foregroundStyle(.linearGradient(colors: [color.opacity(0.26), color.opacity(0.015)], startPoint: .top, endPoint: .bottom))
                        .accessibilityHidden(true)
                    LineMark(x: .value("Time", p.date), y: .value("Reading", p.value), series: .value("Period", p.segment))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round))
                        .accessibilityLabel(p.date.formatted(date: .abbreviated, time: .standard))
                        .accessibilityValue(value(p.value))
                    if p.id == data.points.last?.id {
                        PointMark(x: .value("Time", p.date), y: .value("Reading", p.value))
                            .foregroundStyle(color).symbolSize(46)
                    }
                }
                if let point = nearest {
                    RuleMark(x: .value("Time", point.date)).foregroundStyle(.secondary.opacity(0.55))
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(value(point.value)).bold()
                                Text(point.date.formatted(date: span > 86400 ? .abbreviated : .omitted, time: .standard))
                                    .font(.caption).foregroundStyle(.secondary)
                            }.monospacedDigit().padding(8).background(.regularMaterial, in: .rect(cornerRadius: 9))
                        }
                    PointMark(x: .value("Time", point.date), y: .value("Reading", point.value)).foregroundStyle(color)
                }
            }
            .chartXScale(domain: times, range: .plotDimension(padding: 6))
            .chartYScale(domain: domain, range: .plotDimension(padding: 4))
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: compact ? 3 : 5)) { mark in
                    AxisGridLine(stroke: StrokeStyle(dash: [3, 3]))
                    AxisValueLabel {
                        if let n = mark.as(Double.self) {
                            Text("\(n.formatted(.number.precision(.fractionLength(0...2))))\(suffix)")
                                .frame(width: compact ? nil : 58, alignment: .trailing)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: compact ? 3 : 6)) { _ in AxisValueLabel(format: fmt) }
            }
            .chartXSelection(value: $selected)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Color.clear.contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                if let frame = proxy.plotFrame {
                                    selected = proxy.value(atX: location.x - geo[frame].minX)
                                }
                            case .ended: selected = nil
                            }
                        }
                }
            }
            .chartLegend(.hidden)
        }
    }
}

struct HistoryView: View {
    @Bindable var monitor: Monitor
    @State private var metric = 0
    var body: some View {
        let span = monitor.span
        VStack(spacing: 16) {
            HStack {
                Text("\(span.count.formatted()) \(span.count == 1 ? "reading" : "readings")").foregroundStyle(.secondary)
                Spacer()
                Picker("Time period", selection: $monitor.range) {
                    ForEach(TimeRange.allCases, id: \.self) { r in Text(r.title).tag(r) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .padding(.horizontal, 24).padding(.top, 12)
            ScrollViewReader { proxy in
                ScrollView {
                    graphs(span)
                        .padding(.horizontal, 24).padding(.bottom, 24).padding(.top, 2)
                }
                .onAppear {
                    if monitor.focusModels {
                        proxy.scrollTo("modelTimeline", anchor: .top)
                        monitor.focusModels = false
                    } else if monitor.focusCooling {
                        proxy.scrollTo("cooling", anchor: .top)
                        monitor.focusCooling = false
                    } else if monitor.focusMemory {
                        proxy.scrollTo("memory", anchor: .top)
                        monitor.focusMemory = false
                    } else if monitor.focusGPU {
                        proxy.scrollTo("gpu", anchor: .top)
                        monitor.focusGPU = false
                    }
                }
            }
        }
    }

    private func graphs(_ span: [Reading]) -> some View {
        let load = Series(span, key: \.system)
        let charge = Series(span, key: \.charge)
        let key: KeyPath<Reading, Double?> = switch metric {
        case 1: \.battery
        case 2: \.input
        default: \.wall
        }
        let plot = metric == 0 ? load : Series(span, key: key)
        return VStack(spacing: 16) {
            if let error = monitor.historyIssue {
                Label("Couldn’t save power history. \(error)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            Panel {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Metric(title: "Average draw", value: Format.watts(load.mean))
                        Metric(title: "Peak draw", value: Format.watts(load.maxValue))
                        Metric(title: "Mac energy", value: load.wattHours.map { Format.number($0, 2) + " Wh" } ?? Format.missing)
                        Metric(title: "Charge range", value: charge.minValue.map { $0 == charge.maxValue ? "\(Int($0))%" : "\(Int($0))–\(Int(charge.maxValue ?? $0))%" } ?? Format.missing)
                    }
                    Divider()
                    HStack {
                        SectionTitle("Power")
                        Picker("Power reading", selection: $metric) {
                            Text("This Mac").tag(0)
                            Text("Battery").tag(1)
                            Text("Adapter").tag(2)
                            Text("Wall estimate").tag(3)
                        }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    Plot(data: plot, color: [.load, .charge, .input, .orange][metric], window: span.chartTimes,
                         empty: metric == 3 ? "No wall power estimate in this period" : metric == 2 ? "No adapter input recorded in this period" : "No power readings in this period").frame(height: 186)
                    if metric == 1 { Text("Positive values show charging. Negative values show discharge.").font(.callout).foregroundStyle(.secondary) }
                }
            }
            CoolingGraph(samples: span, power: monitor.power).id("cooling")
            MemoryGraph(samples: span).id("memory")
            GPUHistoryGraph(samples: span).id("gpu")
            ModelHistoryView(monitor: monitor, samples: span, end: monitor.lastSample ?? .now).id("modelTimeline")
            Panel {
                VStack(alignment: .leading, spacing: 16) {
                    SectionTitle("Battery Level")
                    Plot(data: charge, color: .charge, percent: true, window: span.chartTimes).frame(height: 150)
                }
            }
            Text("History covers observed time only. Gaps exclude sleep, pauses and time when Powerline was closed. Powerline keeps seven days of local power, temperature, fan and memory data, with finer detail for the most recent 15 minutes.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// Keep plot frames aligned even when the digit counts on the two axes differ.
struct PairedAxes: ViewModifier {
    let times: ClosedRange<Date>
    let domain: ClosedRange<Double>
    let unit: String
    @Binding var hovered: Date?
    var pressure = false

    func body(content: Content) -> some View {
        content
            .modifier(HistoryTimeAxis(times: times, hovered: $hovered))
            .chartYScale(domain: domain, range: .plotDimension(padding: 5))
            .chartYAxis {
                AxisMarks(position: .leading, values: pressure ? .automatic(desiredCount: 3) : .automatic(desiredCount: 4)) { mark in
                    AxisGridLine(stroke: StrokeStyle(dash: [3, 3]))
                    AxisValueLabel {
                        if let n = mark.as(Double.self) {
                            Text(pressure ? (MemoryPressure.allCases.first { $0.rank == n }?.title ?? "") : n.formatted(.number.precision(.fractionLength(0...1))) + (unit.isEmpty ? "" : " " + unit))
                                .frame(width: 58, alignment: .trailing)
                        }
                    }
                }
            }
    }
}

struct HistoryTimeAxis: ViewModifier {
    let times: ClosedRange<Date>
    @Binding var hovered: Date?

    func body(content: Content) -> some View {
        let span = times.upperBound.timeIntervalSince(times.lowerBound)
        let fmt: Date.FormatStyle = span > 86400 ? .dateTime.month(.abbreviated).day() :
            (span < 360 ? .dateTime.hour().minute().second() : .dateTime.hour().minute())
        content
            .chartLegend(.hidden)
            .chartXScale(domain: times, range: .plotDimension(padding: 6))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.35))
                    AxisValueLabel(format: fmt)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Color.clear.contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                guard let frame = proxy.plotFrame, geo[frame].contains(location) else {
                                    hovered = nil
                                    return
                                }
                                hovered = proxy.value(atX: location.x - geo[frame].minX, as: Date.self)
                            case .ended: hovered = nil
                            }
                        }
                }
            }
    }
}
