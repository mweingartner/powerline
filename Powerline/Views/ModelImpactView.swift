import SwiftUI
import Charts

extension ImpactSignal {
    var color: Color {
        switch self {
        case .utilization: .green
        case .power: .orange
        case .gpu: .pink
        case .fan(let index): Color.fan(index)
        }
    }
    var stroke: StrokeStyle {
        let dash: [CGFloat] = switch self {
        case .utilization: []
        case .power: []
        case .gpu: [7, 3]
        case .fan(let n): n.isMultiple(of: 2) ? [2, 3] : [8, 3, 2, 3]
        }
        return StrokeStyle(lineWidth: self == .utilization ? 2.4 : 1.85, lineCap: .round, lineJoin: .round, dash: dash)
    }
}

struct ImpactControls: View {
    let traces: [ImpactTrace]
    let scale: TemperatureScale
    let reading: Reading?
    let inspecting: Bool
    @Binding var hidden: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(inspecting ? "Mac readings at cursor" : "Mac peaks while loaded")
                    .fontWeight(.medium).accessibilityIdentifier("impactMode")
                    .help(inspecting ? "A dash indicates no matching reading at this time." : "Each peak is the highest reading in the selected model’s loaded periods. The peaks may occur at different times.")
                Spacer()
                Text("Includes other apps and models").foregroundStyle(.secondary)
            }.font(.callout)
            let groups = min(5, max(1, traces.count))
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(Array(stride(from: 0, to: traces.count, by: groups)), id: \.self) { start in
                    GridRow {
                        ForEach(traces[start..<min(traces.count, start + groups)]) { trace in
                            control(trace)
                        }
                    }
                }
            }
        }
    }

    private func control(_ trace: ImpactTrace) -> some View {
        let signal = trace.signal
        let available = !trace.segments.isEmpty
        let visible = !hidden.contains(signal.id) && available
        let sample = inspecting ? reading : trace.peak
        let value = signal.text(sample, scale: scale)
        let scope = signal == .utilization ? " GPU utilization includes all apps. A spike alone can't identify which model ran inference." : ""
        return Button {
            if visible { hidden.insert(signal.id) } else { hidden.remove(signal.id) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 2))
                        path.addLine(to: CGPoint(x: 17, y: 2))
                    }.stroke(signal.color, style: signal.stroke).frame(width: 17, height: 4)
                    Text(signal.title).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    Image(systemName: visible ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(visible ? signal.color : Color.secondary)
                }.font(.callout)
                Text(value).monospacedDigit().font(.system(size: 15, weight: .semibold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }.padding(.vertical, 7).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(visible ? signal.color.opacity(0.08) : .primary.opacity(0.025), in: .rect(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(visible ? signal.color.opacity(0.33) : .secondary.opacity(0.17)))
                .opacity(visible ? 1 : 0.68).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!available)
        .help(!available ? "No readings in this period" : "\(visible ? "Hide" : "Show") \(signal.title) on the graph." + scope)
        .accessibilityLabel(signal.title)
        .accessibilityValue("\(value), \(visible ? "shown" : "hidden")")
        .accessibilityAddTraits(visible ? .isSelected : [])
        .accessibilityIdentifier("impact-\(signal.id)")
    }
}

/// Map physical units to common grid positions. Keep labelled scales outside
/// the plot so that a line height never has to be read as a memory value.
struct ImpactAxes: ViewModifier {
    let traces: [ImpactTrace]
    let scale: TemperatureScale
    let memoryMax: Double?
    let memoryUnit: String
    let ticks: [Double] = [0, 0.25, 0.5, 0.75, 1]

    func body(content: Content) -> some View {
        content
            .chartYScale(domain: 0.0...1.0, range: .plotDimension(padding: 9))
            .chartYAxis {
                AxisMarks(position: .leading, values: ticks) { axis in
                    AxisGridLine(stroke: StrokeStyle(dash: [3, 3]))
                    if let fraction = axis.as(Double.self) {
                        AxisValueLabel {
                            HStack(spacing: 8) {
                                if let memoryMax {
                                    let amount = (memoryMax * fraction).formatted(.number.precision(.fractionLength(0...2)))
                                    Text("\(amount) \(memoryUnit)").foregroundStyle(Color.load)
                                }
                                if traces.contains(where: { $0.signal == .utilization }) {
                                    Text("\(Int(fraction * 100))%").foregroundStyle(ImpactSignal.utilization.color)
                                        .frame(width: 34, alignment: .trailing)
                                }
                            }.font(.caption).monospacedDigit()
                        }
                    }
                }
                if traces.contains(where: { $0.signal != .utilization }) {
                    AxisMarks(position: .trailing, values: ticks) { axis in
                        if let fraction = axis.as(Double.self) {
                            AxisValueLabel {
                                labels(fraction)
                            }
                        }
                    }
                }
            }
    }

    private func labels(_ fraction: Double) -> some View {
        HStack(spacing: 7) {
            if let power = traces.first(where: { $0.signal == .power }) {
                Text("\(Int((fraction * power.ceiling).rounded())) W").foregroundStyle(ImpactSignal.power.color)
                    .frame(width: 42, alignment: .trailing)
            }
            if let gpu = traces.first(where: { $0.signal == .gpu }) {
                Text("\(Int(scale.convert(fraction * gpu.ceiling).rounded())) \(scale.unit)")
                    .foregroundStyle(ImpactSignal.gpu.color).frame(width: 46, alignment: .trailing)
            }
            if let fan = traces.first(where: { if case .fan = $0.signal { true } else { false } }) {
                Text(Fan.text(Int((fraction * fan.ceiling).rounded()))).foregroundStyle(.primary.opacity(0.78))
                    .frame(width: 69, alignment: .trailing)
            }
        }.font(.caption).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
    }
}

struct ImpactMarks: ChartContent {
    let trace: ImpactTrace
    let reading: Reading?

    var body: some ChartContent {
        ForEach(trace.segments) { segment in
            if segment.points.count > 1 {
                // Charts otherwise joins distinct plots into a single path.
                LinePlot(segment.points, x: .value("Time", \.date), y: .value(trace.signal.title, \.fraction),
                         series: .value("Signal", "\(trace.id)-\(segment.id)"))
                    .foregroundStyle(trace.signal.color)
                    .lineStyle(trace.signal.stroke)
                    .accessibilityHidden(true)
            } else if let point = segment.points.first {
                PointMark(x: .value("Time", point.date), y: .value(trace.signal.title, point.fraction))
                    .foregroundStyle(trace.signal.color).symbolSize(16)
            }
        }
        if let reading, let y = trace.fraction(reading) {
            PointMark(x: .value("Time", reading.date), y: .value(trace.signal.title, y))
                .foregroundStyle(trace.signal.color).symbolSize(56)
        }
    }
}
