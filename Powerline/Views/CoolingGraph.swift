import SwiftUI
import Charts

struct CoolingGraph: View {
    let samples: [Reading]
    let power: Power
    @State private var sensor: TemperatureSensor = .cpu
    @AppStorage("fahrenheit") private var fahrenheit = false

    var body: some View {
        // Compute the reduced series once per sample or sensor change, outside
        // the views that redraw as the pointer moves across the plot.
        let history = CoolingHistory(samples: samples, sensor: sensor, liveCount: power.fans?.count ?? 0)
        Panel {
            CoolingPlots(data: history, power: power, scale: TemperatureScale(fahrenheit: fahrenheit),
                         sensor: $sensor)
        }
    }
}

private struct CoolingPlots: View {
    let data: CoolingHistory
    let power: Power
    let scale: TemperatureScale
    @Binding var sensor: TemperatureSensor
    @State private var hovered: Date?
    @State private var showStarts = false
    @State private var pinnedFan: Int?

    private var pinned: Reading? {
        guard let pinnedFan else { return nil }
        return data.traces.first(where: { $0.id == pinnedFan })?.peakReading
    }

    private var selection: Reading? {
        pinned ?? hovered.flatMap { data.nearest(to: $0) }
    }
    private var span: Double { data.times.upperBound.timeIntervalSince(data.times.lowerBound) }

    private func stamp(_ date: Date) -> String {
        date.formatted(date: span >= 86400 ? .abbreviated : .omitted, time: .standard)
    }

    var body: some View {
        let temp = data.temperature
        let reading = selection
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("Temperature", systemImage: "thermometer.medium")
                    .font(.system(size: 16, weight: .semibold)).tint(.orange)
                Spacer()
                if let reading {
                    Text(stamp(reading.date)).fontWeight(.medium).monospacedDigit()
                } else {
                    Text("Move over either graph to compare").font(.callout).foregroundStyle(.secondary)
                }
                Picker("Temperature sensor", selection: $sensor) {
                    ForEach(TemperatureSensor.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }.pickerStyle(.segmented).labelsHidden().fixedSize().padding(.leading, 6)
            }
            HStack(spacing: 12) {
                Metric(title: reading == nil ? "Current" : (pinned == nil ? "At cursor" : "At fan peak"),
                       value: scale.text(reading.map { $0[keyPath: sensor.key] } ?? sensor.current(power)))
                Metric(title: "Average", value: scale.text(temp.mean))
                Metric(title: "Peak", value: scale.text(temp.maxValue))
                Metric(title: "Thermal state now", value: power.thermal)
                    .help("Current system-wide thermal pressure reported by macOS")
            }
            if !temp.points.isEmpty {
                temperaturePlot(temp, reading)
                    .frame(height: 136)
                    .accessibilityLabel("\(sensor.rawValue) temperature history")
            } else {
                placeholder("No \(sensor.rawValue) temperature readings in this period")
            }
            HStack {
                Text(sensor.description)
                Spacer()
                if let peak = temp.points.max(by: { $0.value < $1.value }) {
                    Text("Peak at \(stamp(peak.date))")
                }
            }.font(.callout).foregroundStyle(.secondary)
            Divider().padding(.vertical, 2)
            HStack {
                Label("Fan Speed", systemImage: "fanblades.fill")
                    .font(.system(size: 16, weight: .semibold)).tint(.teal)
                Spacer()
                if let pinned, let pinnedFan {
                    Text("Fan \(pinnedFan + 1) peak at \(stamp(pinned.date))")
                        .fontWeight(.medium).monospacedDigit()
                    Button("Show latest", systemImage: "xmark.circle.fill") { self.pinnedFan = nil }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityIdentifier("clearPeak").help("Return to live readings")
                } else if let reading {
                    Text(stamp(reading.date)).fontWeight(.medium).monospacedDigit()
                } else if let last = data.samples.last {
                    Text("Latest at \(stamp(last.date))").font(.callout).foregroundStyle(.secondary)
                }
            }
            if !data.traces.isEmpty {
                LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 8) {
                    ForEach(data.traces) { trace in
                        legend(trace, reading: reading ?? data.samples.last)
                    }
                }
            }
            if data.traces.contains(where: { !$0.series.points.isEmpty }) {
                fanPlot(reading)
                    .frame(height: 135)
                    .accessibilityLabel("Fan speed history in RPM")
                starts
            } else {
                placeholder(power.fans == [] ? "This Mac has no fans" : "No fan speeds reported in this period")
            }
        }
    }

    private func placeholder(_ message: String) -> some View {
        Text(message).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 65)
    }

    private func stroke(_ index: Int) -> StrokeStyle {
        StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round,
                    dash: index.isMultiple(of: 2) ? [] : [5, 4])
    }

    private func legend(_ trace: FanTrace, reading: Reading?) -> some View {
        HStack(spacing: 8) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 2))
                path.addLine(to: CGPoint(x: 24, y: 2))
            }.stroke(Color.fan(trace.id), style: stroke(trace.id))
                .frame(width: 24, height: 4).accessibilityHidden(true)
            Text("Fan \(trace.id + 1)").foregroundStyle(.secondary)
            Text(Fan.text(reading?.speed(trace.id))).font(.system(size: 15, weight: .semibold, design: .rounded))
            if let peak = trace.peak {
                let active = pinnedFan == trace.id
                Button {
                    pinnedFan = active ? nil : trace.id
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: active ? "pin.fill" : "pin")
                        Text("Peak \(Fan.text(peak))")
                    }.font(.callout)
                }
                .buttonStyle(.link)
                .accessibilityIdentifier("peakFan\(trace.id + 1)")
                .accessibilityLabel("Fan \(trace.id + 1) peak, \(Fan.text(peak))")
                .help(active ? "Return to live readings" : "Compare temperature and fan speeds at this peak")
            }
        }
        .lineLimit(1).minimumScaleFactor(0.8).monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func temperaturePlot(_ series: Series, _ reading: Reading?) -> some View {
        let domain = scale.domain(low: series.minValue ?? 0, high: series.maxValue ?? 0)
        return Chart {
            ForEach(series.points) { p in
                AreaMark(x: .value("Time", p.date), yStart: .value("Base", domain.lowerBound),
                         yEnd: .value("Temperature", scale.convert(p.value)), series: .value("Period", p.segment))
                    .foregroundStyle(.linearGradient(colors: [.orange.opacity(0.26), .orange.opacity(0.015)],
                                                     startPoint: .top, endPoint: .bottom))
                    .accessibilityHidden(true)
                LineMark(x: .value("Time", p.date), y: .value("Temperature", scale.convert(p.value)),
                         series: .value("Period", p.segment))
                    .foregroundStyle(.orange)
                    .lineStyle(stroke(0))
                    .accessibilityValue(scale.text(p.value))
                if p.date == series.points.last?.date {
                    PointMark(x: .value("Time", p.date), y: .value("Temperature", scale.convert(p.value)))
                        .foregroundStyle(.orange).symbolSize(36)
                }
            }
            if let reading {
                cursor(reading)
                if let c = reading[keyPath: sensor.key] {
                    PointMark(x: .value("Time", reading.date), y: .value("Temperature", scale.convert(c)))
                        .foregroundStyle(.orange).symbolSize(65)
                }
            }
        }.modifier(PairedAxes(times: data.times, domain: domain, unit: scale.unit, hovered: $hovered))
    }

    private func fanPlot(_ reading: Reading?) -> some View {
        Chart {
            if let reading { cursor(reading) }
            ForEach(data.traces) { trace in
                ForEach(trace.series.points) { p in
                    LineMark(x: .value("Time", p.date), y: .value("RPM", p.value),
                             series: .value("Fan and period", "\(trace.id)-\(p.segment)"))
                        .foregroundStyle(Color.fan(trace.id))
                        .lineStyle(stroke(trace.id))
                        .interpolationMethod(.stepEnd)
                        .accessibilityLabel("Fan \(trace.id + 1)")
                        .accessibilityValue(Fan.text(Int(p.value)))
                    if p.date == trace.series.points.last?.date {
                        PointMark(x: .value("Time", p.date), y: .value("RPM", p.value))
                            .foregroundStyle(Color.fan(trace.id)).symbolSize(36)
                    }
                }
                ForEach(trace.starts.suffix(100)) { start in
                    if let speed = start.speed(trace.id) {
                        PointMark(x: .value("Time", start.date), y: .value("RPM", Double(speed)))
                            .symbol(.diamond).symbolSize(70).foregroundStyle(Color.fan(trace.id))
                            .accessibilityLabel("Fan \(trace.id + 1) started")
                    }
                }
                if let reading, let rpm = reading.speed(trace.id) {
                    PointMark(x: .value("Time", reading.date), y: .value("RPM", Double(rpm)))
                        .foregroundStyle(Color.fan(trace.id)).symbolSize(65)
                }
            }
        }.modifier(PairedAxes(times: data.times, domain: 0...data.speedLimit, unit: "", hovered: $hovered))
    }

    private func cursor(_ reading: Reading) -> some ChartContent {
        RuleMark(x: .value("Time", reading.date)).foregroundStyle(.secondary.opacity(0.7))
    }

    private func startText(_ reading: Reading, index: Int) -> String {
        let temperature = scale.text(reading[keyPath: sensor.key])
        return "Fan \(index + 1)  ·  \(stamp(reading.date))  ·  \(sensor.rawValue) \(temperature)  ·  \(Fan.text(reading.speed(index)))"
    }

    @ViewBuilder private var starts: some View {
        let count = data.traces.reduce(0) { $0 + $1.starts.count }
        if let trace = data.traces.filter({ !$0.starts.isEmpty })
            .max(by: { ($0.starts.last?.date ?? .distantPast) < ($1.starts.last?.date ?? .distantPast) }),
           let last = trace.starts.last {
            HStack {
                Image(systemName: "diamond.fill").foregroundStyle(Color.fan(trace.id))
                Text("Last start   " + startText(last, index: trace.id))
                Spacer()
                Button(count == 1 ? "1 start" : "\(count) starts") { showStarts.toggle() }
                    .buttonStyle(.link)
                    .popover(isPresented: $showStarts) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Observed fan starts").font(.headline)
                            Text("First nonzero speed after a stopped reading. Both values come from the same sample.")
                                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 8) {
                                    ForEach(data.traces) { item in
                                        ForEach(item.starts.reversed()) { sample in
                                            Text(startText(sample, index: item.id)).monospacedDigit()
                                        }
                                    }
                                }
                            }.frame(height: min(230, CGFloat(count) * 27))
                        }.frame(width: 430).padding()
                    }
            }.font(.callout)
        } else {
            Text("No starts observed. A start is the first nonzero reading after 0 RPM.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
