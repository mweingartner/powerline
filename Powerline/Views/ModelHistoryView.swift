import SwiftUI
import Charts

private func stamp(_ date: Date, day: Bool = false) -> String {
    date.formatted(date: day ? .abbreviated : .omitted, time: .standard)
}

private extension ModelTrack {
    var status: String {
        if live { return "Loaded" }
        return sessions.last?.unloaded == nil ? "Last seen" : "Unloaded"
    }
    var tint: Color {
        switch model.server {
        case .ollama: .load
        case .studio: .input
        case .chatter: .teal
        }
    }
}

struct ModelHistoryView: View {
    @Bindable var monitor: Monitor
    let samples: [Reading]
    let end: Date
    @State private var expanded = false

    var body: some View {
        let history = monitor.modelHistory
        let latest = max(end, history.latest ?? end)
        let window = latest.addingTimeInterval(-Double(monitor.range.rawValue))...latest
        let rows = history.tracks(in: window)
        let selection = rows.first(where: { $0.id == monitor.selectedModel }) ?? rows.first
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionTitle("Model History")
                    if !monitor.recordModels {
                        Text("Recording off").font(.callout).foregroundStyle(.secondary)
                    }
                    Button("Local Models", systemImage: "cube.transparent") { monitor.page = .models }
                        .fixedSize()
                }
                if let error = monitor.modelHistoryIssue {
                    Label("Couldn’t access model history. \(error)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                if let selection {
                    HStack(spacing: 6) {
                        Circle().fill(Color.charge).frame(width: 8, height: 8)
                        Text("Loaded")
                        Rectangle().fill(Color.orange).frame(width: 8, height: 8).padding(.leading, 8)
                        Text("Unloaded")
                        Spacer()
                        Text(stamp(window.lowerBound, day: monitor.range == .week))
                        Image(systemName: "arrow.right")
                        Text(stamp(window.upperBound, day: monitor.range == .week))
                    }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    VStack(spacing: 3) {
                        let first = Array(rows.prefix(5))
                        let compact = first.contains { $0.id == selection.id } ? first : Array(first.prefix(4)) + [selection]
                        let shown = expanded ? rows : compact
                        ForEach(shown) { row in
                            TrackLane(row: row, window: window, selected: row.id == selection.id) {
                                monitor.selectedModel = row.id
                            }
                        }
                        if rows.count > 5 {
                            Button(expanded ? "Show fewer" : "Show all \(rows.count) instances") { expanded.toggle() }
                                .buttonStyle(.link)
                        }
                    }
                    ModelDetail(track: selection, window: window, samples: samples, hidden: $monitor.hiddenImpactSignals)
                        .id(selection.id)
                } else {
                    Label(monitor.recordModels ? "No models observed in this period" : "Model history is off",
                          systemImage: "chart.xyaxis.line").font(.headline)
                    Text(monitor.recordModels
                         ? "When an enabled server reports a loaded model, its sessions will appear here. Check Local Models for server status or choose a longer time range."
                         : "Turn on Record model history in Settings to keep seven days of model activity on this Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct TrackLane: View {
    let row: ModelTrack
    let window: ClosedRange<Date>
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text("\(row.model.server.rawValue)  ·  \(row.status)").font(.caption).foregroundStyle(.secondary)
                }.frame(width: 216, alignment: .leading)
                Canvas { context, size in
                    let mid = size.height / 2
                    let duration = window.upperBound.timeIntervalSince(window.lowerBound)
                    func x(_ date: Date) -> Double {
                        5 + (size.width - 10) * min(1, max(0, date.timeIntervalSince(window.lowerBound) / duration))
                    }
                    context.fill(Path(CGRect(x: 5, y: mid - 0.5, width: max(0, size.width - 10), height: 1)),
                                 with: .color(.secondary.opacity(0.28)))
                    for session in row.sessions {
                        let left = x(session.start.date), right = x(session.end)
                        let bar = CGRect(x: left, y: mid - 4, width: max(2, right - left), height: 8)
                        context.fill(Path(roundedRect: bar, cornerRadius: 3), with: .color(row.tint.opacity(0.7)))
                        if session.start.event == .loaded && window.contains(session.start.date) {
                            context.fill(Path(ellipseIn: CGRect(x: left - 4, y: mid - 4, width: 8, height: 8)), with: .color(.charge))
                        }
                        if session.unloaded != nil {
                            context.fill(Path(CGRect(x: right - 4, y: mid - 4, width: 8, height: 8)), with: .color(.orange))
                        }
                    }
                }.frame(height: 24).accessibilityHidden(true)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(GPUMemory.text(row.peak)).monospacedDigit().fontWeight(.semibold)
                    Text("Peak GPU").font(.caption).foregroundStyle(.secondary)
                }.frame(width: 96, alignment: .trailing)
            }.padding(.vertical, 7).padding(.horizontal, 10)
                .background(row.tint.opacity(selected ? 0.11 : 0), in: .rect(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(row.tint.opacity(selected ? 0.42 : 0)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help("Show \(row.title) on \(row.model.server.rawValue)")
            .accessibilityIdentifier("track-\(row.model.server.rawValue)-\(row.model.instance)")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ModelDetail: View {
    let track: ModelTrack
    let window: ClosedRange<Date>
    let samples: [Reading]
    @Binding var hidden: Set<String>
    @State private var focused: Date?
    @State private var expanded = false

    private var session: ModelSession? { track.sessions.first { $0.id == focused } }

    private var zoom: ClosedRange<Date> {
        guard let session else { return window }
        return ModelImpact.zoom(session, within: window)
    }

    var body: some View {
        let sessions = session.map { [$0] } ?? track.sessions
        let domain = zoom
        VStack(alignment: .leading, spacing: 10) {
            ModelInspector(track: track, sessions: sessions, domain: domain,
                           lines: ModelTrace.lines(sessions, in: domain),
                           impact: ModelImpact(samples: samples, sessions: sessions, domain: domain),
                           hidden: $hidden, focused: $focused)
                .id(focused)
            Divider()
            HStack {
                Text("Sessions").font(.headline)
                Text(track.sessions.count.formatted()).foregroundStyle(.secondary)
                Spacer()
                Text("Select a session to zoom").font(.callout).foregroundStyle(.secondary)
            }
            let recent = Array(track.sessions.reversed().prefix(expanded ? track.sessions.count : 3))
            ForEach(recent) { item in
                SessionRow(item: item, selected: focused == item.id) {
                    focused = focused == item.id ? nil : item.id
                }
            }
            if track.sessions.count > 3 {
                Button(expanded ? "Show fewer sessions" : "Show all \(track.sessions.count) sessions") { expanded.toggle() }
                    .buttonStyle(.link)
            }
            Text("Times reflect server checks. First seen and last seen mark the limits of observation. Gaps can mean sleep, a pause or a server going offline.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: window.upperBound.timeIntervalSince(window.lowerBound)) { _, _ in focused = nil }
    }

}

// Keep cursor state below the projection step. Only a new sample, selection
// or time window should rebuild the reduced traces.
private struct ModelInspector: View {
    let track: ModelTrack
    let sessions: [ModelSession]
    let domain: ClosedRange<Date>
    let lines: [ModelTrace]
    let impact: ModelImpact
    @Binding var hidden: Set<String>
    @Binding var focused: Date?
    @State private var hovered: Date?
    @AppStorage("fahrenheit") private var fahrenheit = false

    var body: some View {
        let latest = sessions.last?.points.last
        let scale = TemperatureScale(fahrenheit: fahrenheit)
        let visible = impact.traces.filter { !$0.segments.isEmpty && !hidden.contains($0.id) }
        let reading = hovered.flatMap { impact.reading(at: $0, sessions: sessions) }
        let cursor = reading?.date ?? hovered
        let current = cursor.flatMap { date in
            sessions.last(where: { $0.start.date <= date })?.value(at: date)
        }
        let point = hovered == nil ? latest : current
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(track.title).lineLimit(1).truncationMode(.middle).font(.headline)
                    .textSelection(.enabled).help(track.title)
                Spacer()
                if focused != nil {
                    Button("Show range") { focused = nil }.buttonStyle(.link).accessibilityIdentifier("resetModelZoom")
                }
                Text(stamp(cursor ?? sessions.last?.lastSeen ?? domain.upperBound, day: true))
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack {
                if let point {
                    Circle().fill(Color.load).frame(width: 8, height: 8)
                    Text(GPUMemory.text(point.bytes)).font(.system(size: 19, weight: .semibold, design: .rounded))
                        .accessibilityIdentifier("selectedModelMemory")
                    Text(source(point)).font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("No loaded model observed here").foregroundStyle(.secondary)
                }
            }.frame(height: 23)
            ImpactControls(traces: impact.traces, scale: scale, reading: reading, inspecting: hovered != nil, hidden: $hidden)
            ModelMemoryPlot(sessions: sessions, lines: lines, domain: domain, traces: visible,
                            scale: scale, reading: reading, cursor: cursor, hovered: $hovered)
        }
    }

    private func source(_ point: ModelRecord) -> String {
        let label = hovered == nil ? "Last reading" : "At cursor"
        switch point.source {
        case .reported: return "\(label) · Server-reported GPU memory"
        case .worker: return "\(label) · Worker GPU footprint, including buffers and caches"
        case .unknown: return "Loaded · GPU memory unavailable"
        }
    }
}

private struct ModelMemoryPlot: View {
    let sessions: [ModelSession]
    let lines: [ModelTrace]
    let domain: ClosedRange<Date>
    let traces: [ImpactTrace]
    let scale: TemperatureScale
    let reading: Reading?
    let cursor: Date?
    @Binding var hovered: Date?

    var body: some View {
        let peak = lines.compactMap { $0.points.map(\.bytes).max() }.max() ?? 0
        let useMiB = peak > 0 && peak < 536_870_912
        let divisor = useMiB ? 1_048_576.0 : RAM.gib
        let peakUnits = Double(peak) / divisor
        let step: Double = peakUnits <= 1 ? 1 : (peakUnits <= 4 ? 2 : 4)
        let upper = max(step, ceil(peakUnits * 1.04 / step) * step)
        let tint = Color.load
        if lines.isEmpty && traces.isEmpty {
            Label("Load times recorded. No GPU readings for this session.", systemImage: "chart.line.flattrend.xyaxis")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 20)
        } else {
            Chart {
                ForEach(sessions) { session in
                    RectangleMark(xStart: .value("Start", max(session.start.date, domain.lowerBound)),
                                  xEnd: .value("End", min(session.end, domain.upperBound)))
                        .foregroundStyle(tint.opacity(0.055))
                        .accessibilityHidden(true)
                }
                ForEach(traces) { trace in
                    ImpactMarks(trace: trace, reading: reading)
                }
                ForEach(lines) { line in
                    ForEach(line.points) { point in
                        LineMark(x: .value("Time", point.date), y: .value("GPU memory", Double(point.bytes) / divisor / upper),
                                 series: .value("Interval", line.id.timeIntervalSinceReferenceDate))
                            .interpolationMethod(.stepEnd)
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: line.source == .worker ? [6, 3] : []))
                            .foregroundStyle(tint)
                            .accessibilityValue(GPUMemory.text(point.bytes))
                        if point.date == line.points.last?.date {
                            PointMark(x: .value("Time", point.date), y: .value("GPU memory", Double(point.bytes) / divisor / upper))
                                .foregroundStyle(tint).symbolSize(26)
                        }
                    }
                }
                ForEach(sessions) { session in
                    if session.start.event == .loaded, domain.contains(session.start.date) {
                        RuleMark(x: .value("Loaded", session.start.date)).foregroundStyle(Color.charge.opacity(0.8))
                            .lineStyle(StrokeStyle(dash: [3, 3]))
                    }
                    if let end = session.unloaded, domain.contains(end) {
                        RuleMark(x: .value("Unloaded", end)).foregroundStyle(Color.orange.opacity(0.85))
                            .lineStyle(StrokeStyle(dash: [3, 3]))
                    }
                }
                if let hovered = cursor {
                    RuleMark(x: .value("Time", hovered)).foregroundStyle(.secondary)
                    if let bytes = sessions.last(where: { $0.start.date <= hovered })?.value(at: hovered)?.bytes {
                        PointMark(x: .value("Time", hovered), y: .value("GPU memory", Double(bytes) / divisor / upper))
                            .symbolSize(64).foregroundStyle(tint)
                    }
                }
            }
            .modifier(HistoryTimeAxis(times: domain, hovered: $hovered))
            .modifier(ImpactAxes(traces: traces, scale: scale, memoryMax: lines.isEmpty ? nil : upper,
                                 memoryUnit: useMiB ? "MiB" : "GiB"))
            .frame(height: 214)
            .accessibilityLabel("Model GPU memory and Mac sensor history")
            .accessibilityIdentifier("modelImpactPlot")
        }
    }
}

private struct SessionRow: View {
    let item: ModelSession
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 9) {
                entry(item.start.event == .loaded ? "Loaded" : "First seen", stamp(item.start.date, day: true))
                entry(item.live ? "Still loaded" : item.unloaded == nil ? "Last seen" : "Unloaded",
                      item.live ? "Now" : stamp(item.end, day: true))
                entry("Observed", Duration.seconds(item.duration).formatted(.time(pattern: .hourMinuteSecond)))
                    .frame(width: 98)
                entry("Peak GPU", GPUMemory.text(item.peak)).frame(width: 93)
                Image(systemName: selected ? "minus.magnifyingglass" : "plus.magnifyingglass")
                    .foregroundStyle(.secondary)
            }.padding(8).background(Color.primary.opacity(selected ? 0.09 : 0.035), in: .rect(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("modelSession")
    }

    private func entry(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
