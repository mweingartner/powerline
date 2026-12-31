import SwiftUI
import Charts

private enum GPUTrace: String, CaseIterable, Identifiable {
    case models = "Model runners"
    case inUse = "GPU in use"
    case allocated = "GPU allocated"
    var id: Self { self }

    var key: KeyPath<Reading, Double?> {
        switch self {
        case .models: \.modelGraphicsGiB
        case .inUse: \.gpuInUseGiB
        case .allocated: \.gpuAllocatedGiB
        }
    }

    var color: Color {
        switch self {
        case .models: .purple
        case .inUse: .load
        case .allocated: .teal
        }
    }

    var stroke: StrokeStyle {
        let dash: [CGFloat] = switch self {
        case .models: []
        case .inUse: [7, 4]
        case .allocated: [2, 4]
        }
        return StrokeStyle(lineWidth: self == .models ? 2.7 : 2, lineCap: .round, lineJoin: .round, dash: dash)
    }

    func bytes(_ gpu: GPUMemory?) -> UInt64? {
        switch self {
        case .models: gpu?.models
        case .inUse: gpu?.inUse
        case .allocated: gpu?.allocated
        }
    }
}

private struct GPUTitle: View {
    let budget: Double?
    @State private var about = false
    var body: some View {
        HStack(spacing: 8) {
            Text("GPU Memory").font(.system(size: 16, weight: .semibold))
            Button("About GPU memory", systemImage: "info.circle") { about.toggle() }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                .popover(isPresented: $about) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Reading GPU memory").font(.headline)
                        Text("Model runners sums the resident graphics memory macOS charges to the selected processes. It can include caches and runtime buffers. Some shared or mapped model data may be charged elsewhere.")
                        Text("GPU in use and GPU allocated come from the system-wide graphics driver. An idle model can keep allocations after the driver’s in-use count falls.")
                        Text("Each percentage compares a separate reading to the active GPU budget. The readings overlap. macOS doesn’t report the exact wired share for each model.")
                        Text("A dash means the counter was unavailable. History keeps runner totals and individual model readings separately. Editing the runner list affects future totals.")
                    }.frame(width: 345).fixedSize(horizontal: false, vertical: true).padding()
                }
            Text("\(RAM.text(budget, digits: 2)) budget").font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

private struct GPUMeters: View {
    let gpu: GPUMemory?
    let budget: Double?
    var chart = false

    var body: some View {
        HStack(spacing: 24) {
            ForEach(GPUTrace.allCases) { trace in
                let bytes = trace.bytes(gpu)
                let share = GPUMemory.share(bytes, of: budget)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if chart {
                            Path { p in
                                p.move(to: CGPoint(x: 0, y: 2))
                                p.addLine(to: CGPoint(x: 24, y: 2))
                            }.stroke(trace.color, style: trace.stroke).frame(width: 24, height: 4)
                        } else {
                            Circle().fill(trace.color).frame(width: 8, height: 8)
                        }
                        Text(trace.rawValue).font(.callout).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        if share != nil {
                            Text(GPUMemory.percent(share))
                                .font(.callout).foregroundStyle((share ?? 0) > 1 ? Color.orange : .secondary)
                        }
                    }
                    Text(GPUMemory.text(bytes)).font(.system(size: 18, weight: .semibold, design: .rounded))
                    if !chart {
                        GeometryReader { geometry in
                            Capsule().fill(.primary.opacity(0.075))
                            if let share, share > 0 {
                                Capsule().fill(trace.color.gradient)
                                    .frame(width: min(geometry.size.width, max(2, geometry.size.width * share)))
                            }
                        }.frame(height: 5).accessibilityHidden(true)
                    }
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .help(trace == .models ? "Resident graphics footprint across selected model processes" : "System-wide driver counter for all apps")
            }
        }
    }
}

struct GPUOverview: View {
    let monitor: Monitor
    @State private var edit = false

    private func history() {
        monitor.range = .quarter
        monitor.focusGPU = true
        monitor.page = .history
    }

    var body: some View {
        let gpu = monitor.power.gpu
        let budget = monitor.power.memory?.activeLimit
        Panel(inset: 17) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    GPUTitle(budget: budget)
                    Spacer()
                    if (gpu?.unreadable ?? 0) > 0 {
                        Text("Runner data incomplete").foregroundStyle(.orange).font(.callout)
                    }
                    Button(monitor.directory.models.isEmpty ? "Models" : "Models (\(monitor.directory.models.count))",
                           systemImage: "cube.transparent") { monitor.page = .models }
                        .accessibilityIdentifier("localModels").help("Show loaded models and GPU memory by server")
                    Button("Runners (\(gpu?.runners ?? 0))", systemImage: "slider.horizontal.3") { edit.toggle() }
                        .accessibilityIdentifier("editRunners").help("View or change the processes counted as model runners")
                        .popover(isPresented: $edit) { RunnerPicker(monitor: monitor) }
                    Button("GPU memory history", systemImage: "chart.xyaxis.line", action: history)
                        .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.tint)
                        .help("Compare the last 15 minutes of GPU memory readings")
                        .accessibilityIdentifier("gpuHistory")
                }
                Button(action: history) {
                    GPUMeters(gpu: gpu, budget: budget).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("gpuReadings")
                    .accessibilityHint("Open GPU memory history")
                if !monitor.directory.models.isEmpty { ModelPreview(monitor: monitor) }
            }
        }
    }
}

struct RunnerPicker: View {
    let monitor: Monitor
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var candidates: [GPUProcess] {
        let selection = monitor.runnerOverrides
        return monitor.report.gpuProcesses.filter { process in
            if !query.isEmpty {
                return process.name.localizedCaseInsensitiveContains(query) || String(process.id.pid).contains(query)
            }
            return process.automatic || selection[process.id] != nil || (process.bytes ?? 0) > 0
        }.sorted { a, b in
            if a.included(selection) != b.included(selection) { return a.included(selection) }
            if a.bytes != b.bytes { return (a.bytes ?? 0) > (b.bytes ?? 0) }
            return a.id.pid < b.id.pid
        }
    }

    var body: some View {
        let rows = candidates
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Model Runners").font(.headline)
                Spacer()
                Text(GPUMemory.text(monitor.power.gpu?.models)).fontWeight(.semibold).monospacedDigit()
            }
            Text("Selected processes contribute their resident graphics footprint. Search by name or PID to include a custom server or Python process. Manual choices last until the process or Powerline quits.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Search all readable processes", text: $query)
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("runnerFilter")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if rows.isEmpty { Text("No matching processes").foregroundStyle(.secondary) }
                    ForEach(rows) { process in
                        HStack {
                            Toggle(isOn: Binding(get: {
                                process.included(monitor.runnerOverrides)
                            }, set: { enabled in
                                monitor.track(process, include: enabled)
                            })) {
                                Text(process.name).lineLimit(1).truncationMode(.middle)
                            }
                            .toggleStyle(.checkbox).disabled(monitor.paused)
                            .accessibilityIdentifier("runner-\(process.id.pid)")
                            if process.automatic, monitor.runnerOverrides[process.id] == nil {
                                Text("Auto").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("PID \(String(process.id.pid))").foregroundStyle(.secondary).font(.caption)
                            Text(GPUMemory.text(process.bytes)).monospacedDigit()
                                .frame(width: 90, alignment: .trailing)
                        }
                    }
                }.padding(3)
            }.frame(height: 235)
            Divider()
            HStack {
                Button("Reset to Automatic") { monitor.resetRunners() }
                    .disabled(monitor.runnerOverrides.isEmpty || monitor.paused)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 438).padding()
    }
}

struct GPUHistoryGraph: View {
    let samples: [Reading]
    var body: some View {
        let lines = GPUTrace.allCases.map { GPUHistoryLine(trace: $0, data: Series(samples, key: $0.key, limit: 360)) }
        Panel {
            GPUPlots(samples: samples, lines: lines)
        }
    }
}

private struct GPUHistoryLine: Identifiable {
    let trace: GPUTrace
    let data: Series
    var id: GPUTrace { trace }
}

private struct GPUPlots: View {
    let samples: [Reading]
    let lines: [GPUHistoryLine]
    @State private var hovered: Date?
    @State private var pinned = false

    private var peak: Reading? {
        guard let line = lines.first(where: { $0.trace == .models }),
              let high = line.data.maxValue, high > 0,
              let date = line.data.points.first(where: { $0.value == high })?.date else { return nil }
        return samples.nearest(to: date)
    }

    var body: some View {
        let selection = pinned ? peak : hovered.flatMap { samples.nearest(to: $0) }
        let point = selection ?? samples.last
        let upper = max(1, (lines.compactMap(\.data.maxValue).max() ?? 1) * 1.1)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                GPUTitle(budget: point?.memory?.activeLimit)
                Spacer()
                if let point {
                    Text(point.date.formatted(date: .abbreviated, time: .standard))
                        .monospacedDigit().font(.callout).foregroundStyle(.secondary)
                }
            }
            if lines.contains(where: { !$0.data.points.isEmpty }) {
                GPUMeters(gpu: point?.gpu, budget: point?.memory?.activeLimit, chart: true)
                graph(selection, upper: upper).frame(height: 190)
                    .accessibilityLabel("GPU memory history in GiB")
                HStack {
                    if let count = point?.gpu?.runners {
                        Text(count == 1 ? "1 selected runner" : "\(count) selected runners")
                    } else {
                        Text("No GPU sample at this time")
                    }
                    Spacer()
                    if let peak {
                        Button(pinned ? "Show latest" : "Model peak  \(GPUMemory.text(peak.gpu?.models))",
                               systemImage: pinned ? "pin.slash" : "pin") { pinned.toggle() }
                            .buttonStyle(.link).accessibilityIdentifier("gpuPeak")
                    }
                }.font(.callout).foregroundStyle(.secondary)
                Divider()
                HStack(spacing: 10) {
                    Metric(title: "Mac power", value: Format.watts(point?.system))
                    Metric(title: "Memory pressure", value: point?.memory?.pressure?.title ?? Format.missing)
                    Metric(title: "Available RAM", value: RAM.text(point?.availableGiB))
                    Metric(title: "Swap", value: RAM.text(point?.swapGiB))
                }
            } else {
                Text("No GPU memory readings in this period").foregroundStyle(.secondary)
            }
        }
        .onChange(of: peak?.date) { _, date in if date == nil { pinned = false } }
    }

    private func graph(_ selection: Reading?, upper: Double) -> some View {
        Chart {
            ForEach(lines) { line in
                ForEach(line.data.points) { p in
                    LineMark(x: .value("Time", p.date), y: .value("GiB", p.value),
                             series: .value("Reading", "\(line.trace.rawValue)-\(p.segment)"))
                        .lineStyle(line.trace.stroke)
                        .foregroundStyle(line.trace.color)
                        .accessibilityLabel(line.trace.rawValue)
                        .accessibilityValue(RAM.text(p.value, digits: 2))
                    if p.date == line.data.points.last?.date {
                        PointMark(x: .value("Time", p.date), y: .value("GiB", p.value))
                            .foregroundStyle(line.trace.color).symbolSize(32)
                    }
                }
            }
            if let selection {
                RuleMark(x: .value("Time", selection.date)).foregroundStyle(.secondary.opacity(0.7))
                ForEach(lines) { line in
                    if let value = selection[keyPath: line.trace.key] {
                        PointMark(x: .value("Time", selection.date), y: .value("GiB", value))
                            .foregroundStyle(line.trace.color).symbolSize(65)
                    }
                }
            }
        }.modifier(PairedAxes(times: samples.chartTimes, domain: 0...upper, unit: "GiB", hovered: $hovered))
    }
}
