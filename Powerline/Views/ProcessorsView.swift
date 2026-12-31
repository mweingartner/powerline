import SwiftUI

private func percentText(_ value: Double?, precise: Bool = true) -> String {
    guard let value else { return Format.missing }
    let digits = precise ? 1 : 0
    if value > 0, value < (precise ? 0.1 : 1) { return precise ? "<0.1%" : "<1%" }
    return value.formatted(.number.precision(.fractionLength(digits))) + "%"
}

private enum ProcessorMetric: Hashable {
    case cpu, core(Int), device, renderer, tiler, combined, read, write

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .core(let n): "Core \(n + 1)"
        case .device: "GPU overall"
        case .renderer: "Renderer"
        case .tiler: "Tiler"
        case .combined: "Read + write"
        case .read: "Reads"
        case .write: "Writes"
        }
    }

    var tint: Color {
        switch self {
        case .cpu, .core: .load
        case .device: .green
        case .renderer: .teal
        case .tiler: .input
        case .combined: .indigo
        case .read: .cyan
        case .write: .pink
        }
    }

    func load(_ frame: ProcessorFrame) -> CPULoad? {
        switch self {
        case .cpu: frame.cpu
        case .core(let n): frame.cores.indices.contains(n) ? frame.cores[n] : nil
        case .device: frame.gpu.utilization.map { CPULoad(user: $0, system: 0) }
        case .renderer: frame.gpu.renderer.map { CPULoad(user: $0, system: 0) }
        case .tiler: frame.gpu.tiler.map { CPULoad(user: $0, system: 0) }
        case .combined: frame.neural.combined.map { CPULoad(user: $0, system: 0) }
        case .read: frame.neural.read.map { CPULoad(user: $0, system: 0) }
        case .write: frame.neural.write.map { CPULoad(user: $0, system: 0) }
        }
    }

    var stacked: Bool {
        switch self {
        case .cpu, .core: true
        default: false
        }
    }
}

/// All miniatures and the large overview have the same time bounds and a
/// fixed 0–100% vertical scale. Separate paths leave sampling gaps empty.
private struct ProcessorPlot: View {
    let metric: ProcessorMetric
    let window: ProcessorWindow
    let selected: ProcessorFrame?
    @Binding var cursor: Date?

    var body: some View {
        let large = metric == .cpu
        let tint = metric.tint
        Canvas { context, size in
            let height = max(0, size.height - 4)
            func y(_ percent: Double) -> CGFloat { 2 + height * (1 - percent / 100) }
            let width = size.width
            var grid = Path()
            for n in (large ? [0, 25, 50, 75, 100] : [50]) {
                grid.move(to: CGPoint(x: 0, y: y(Double(n))))
                grid.addLine(to: CGPoint(x: width, y: y(Double(n))))
            }
            if large {
                for n in 1..<6 {
                    grid.move(to: CGPoint(x: width * Double(n) / 6, y: 2))
                    grid.addLine(to: CGPoint(x: width * Double(n) / 6, y: height + 2))
                }
            }
            context.stroke(grid, with: .color(.primary.opacity(0.12)), style: .init(lineWidth: 0.7, dash: [3, 3]))

            var base = [CGPoint](), top = [CGPoint]()
            func drawSegment() {
                guard let first = base.first, let last = base.last else { return }
                defer { base.removeAll(keepingCapacity: true); top.removeAll(keepingCapacity: true) }
                if base.count == 1 {
                    let tip = top.last ?? last
                    context.fill(Path(ellipseIn: CGRect(x: tip.x - 2, y: tip.y - 2, width: 4, height: 4)), with: .color(tint))
                    return
                }
                let user = Path { $0.addLines(base) }
                var fill = user
                fill.addLine(to: CGPoint(x: last.x, y: size.height))
                fill.addLine(to: CGPoint(x: first.x, y: size.height))
                fill.closeSubpath()
                context.fill(fill, with: .linearGradient(Gradient(colors: [tint.opacity(0.8), tint.opacity(0.25)]),
                                                          startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                if !top.isEmpty {
                    let system = Path { $0.addLines(top) }
                    var band = system
                    for p in base.reversed() { band.addLine(to: p) }
                    band.closeSubpath()
                    context.fill(band, with: .color(.orange.opacity(0.72)))
                    context.stroke(system, with: .color(.orange), style: .init(lineWidth: large ? 1.6 : 1, lineJoin: .round))
                }
                context.stroke(user, with: .color(tint), style: .init(lineWidth: large ? 1.8 : 1.3, lineJoin: .round))
            }
            for frame in window.frames {
                if frame.newSegment { drawSegment() }
                guard let load = metric.load(frame) else { drawSegment(); continue }
                let x = window.fraction(frame.date) * width
                base.append(CGPoint(x: x, y: y(load.user)))
                if metric.stacked { top.append(CGPoint(x: x, y: y(load.busy))) }
            }
            drawSegment()
            if let cursor {
                let x = window.fraction(selected?.date ?? cursor) * width
                var guide = Path()
                guide.move(to: CGPoint(x: x, y: 0))
                guide.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(guide, with: .color(.primary.opacity(0.65)), lineWidth: 1)
                if let load = selected.flatMap(metric.load) {
                    context.fill(Path(ellipseIn: CGRect(x: x - 3, y: y(load.busy) - 3, width: 6, height: 6)),
                                 with: .color(.primary))
                }
            }
        }
        .overlay {
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            let fraction = min(1, max(0, point.x / max(1, geometry.size.width)))
                            let date = window.start.addingTimeInterval(window.duration * fraction)
                            let time = window.nearest(date)?.date ?? date
                            if cursor != time { cursor = time }
                        case .ended: cursor = nil
                        }
                    }
            }
        }
        .accessibilityHidden(true)
    }
}

struct ProcessorsView: View {
    @Bindable var monitor: Monitor
    @State private var cursor: Date?
    @State private var explainingGPU = false
    @State private var explainingNeural = false
    private let hardware = ProcessorHardware.current

    var body: some View {
        let window = ProcessorWindow(monitor.processors.samples(in: monitor.processorRange))
        let selected = cursor.map { window.nearest($0) } ?? window.frames.last
        let count = monitor.processors.coreCount
        let groups = hardware.groups.reduce(0) { $0 + $1.cores.count } == count
            ? hardware.groups : [CPUGroup(name: "All", cores: Array(0..<count))]
        VStack(spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "cpu").foregroundStyle(.secondary)
                Text(monitor.power.profile.chip ?? "This Mac").fontWeight(.semibold)
                Text("·  \(count) \(hardware.isLogical ? "logical CPUs" : "CPU cores")").foregroundStyle(.secondary)
                Spacer()
                if let date = selected?.date ?? cursor {
                    HStack(spacing: 5) {
                        if cursor != nil { Image(systemName: "scope") }
                        Text(date.formatted(date: .omitted, time: .standard)).monospacedDigit()
                    }
                    .foregroundStyle(cursor == nil ? Color.secondary : Color.primary)
                    .accessibilityIdentifier(cursor == nil ? "processorTime" : "processorCursor")
                }
                Picker("Time range", selection: $monitor.processorRange) {
                    ForEach(ProcessorRange.allCases) { span in Text(span.label).tag(span) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }.padding(.horizontal, 4)
            Panel(inset: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    cpuSummary(window, selected)
                    ForEach(groups) { group in
                        coreGroup(group, window, selected)
                    }
                }
            }
            Panel(inset: 18) {
                gpuPanel(window, selected)
            }
            if NeuralSensor.coreCount > 0 {
                Panel(inset: 18) {
                    neuralPanel(window, selected)
                }
            }
        }
        .onChange(of: monitor.processorRange) { cursor = nil }
        .onChange(of: window.start) { _, start in if let cursor, cursor < start { self.cursor = nil } }
        .task(id: monitor.paused) { await monitor.watchProcessors() }
    }

    private func cpuSummary(_ window: ProcessorWindow, _ selected: ProcessorFrame?) -> some View {
        let cpu = selected?.cpu
        return VStack(spacing: 10) {
            HStack(spacing: 16) {
                Text("CPU").font(.system(size: 17, weight: .semibold))
                Text(percentText(cpu?.busy)).font(.system(size: 24, weight: .semibold, design: .rounded))
                    .accessibilityIdentifier("processorCPU")
                Spacer()
                key("User", cpu?.user, .load)
                key("System", cpu?.system, .orange)
                key("Idle", cpu?.idle, .secondary)
            }.monospacedDigit()
            HStack(spacing: 10) {
                ProcessorPlot(metric: .cpu, window: window, selected: selected, cursor: $cursor)
                    .accessibilityIdentifier("cpuOverviewPlot")
                VStack(alignment: .trailing) {
                    Text("100%")
                    Spacer()
                    Text("50%")
                    Spacer()
                    Text("0%")
                }.font(.caption2).foregroundStyle(.secondary)
            }.frame(height: 96)
            HStack {
                Text(window.start.formatted(date: .omitted, time: .standard))
                Spacer()
                if cursor != nil, selected == nil { Text("No sample here") }
                else if window.frames.count <= 1 { Text(monitor.paused ? "Monitoring paused" : "Collecting CPU samples…") }
                else if window.frames.last?.cpu == nil { Text("CPU readings unavailable") }
                Spacer()
                Text(window.end.formatted(date: .omitted, time: .standard))
            }.padding(.trailing, 38).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func key(_ name: String, _ value: Double?, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(name).foregroundStyle(.secondary)
            Text(percentText(value)).fontWeight(.medium)
        }.accessibilityElement(children: .combine)
    }

    private func coreGroup(_ group: CPUGroup, _ window: ProcessorWindow, _ selected: ProcessorFrame?) -> some View {
        let n = group.cores.count
        let cols = n <= 6 ? max(n, 3) : n == 8 ? 4 : n == 10 ? 5 : 6
        let mean = selected.flatMap { frame in CPULoad.mean(group.cores.map { frame.cores[$0] }) }
        let name = group.name == "All" ? (hardware.isLogical ? "Logical CPUs" : "All cores") : "\(n) \(group.name) cores"
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text(name).fontWeight(.semibold)
                Spacer()
                Text("\(percentText(mean?.busy)) average").monospacedDigit().foregroundStyle(.secondary)
            }.font(.callout)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 8) {
                ForEach(group.cores, id: \.self) { id in
                    tile(.core(id), window, selected)
                }
            }
        }
    }

    private func gpuPanel(_ window: ProcessorWindow, _ selected: ProcessorFrame?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("GPU").font(.system(size: 17, weight: .semibold))
                if let count = hardware.gpuCount { Text("\(count) cores").foregroundStyle(.secondary) }
                Button("About GPU activity", systemImage: "info.circle") { explainingGPU.toggle() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    .popover(isPresented: $explainingGPU) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("GPU activity").font(.headline)
                            Text("Overall shows how busy the GPU is across all apps. This Mac’s driver doesn’t provide activity for individual GPU cores.")
                            Text("The tiler organizes geometry into tiles. The renderer processes graphics work. These readings can overlap, so adding them won’t give the total.")
                            Text("A dash means the driver didn’t supply a reading.").foregroundStyle(.secondary)
                        }.frame(width: 310).fixedSize(horizontal: false, vertical: true).padding(18)
                    }
                Spacer()
                Text("Across all GPU cores").foregroundStyle(.secondary).font(.callout)
            }
            HStack(spacing: 10) {
                ForEach([ProcessorMetric.device, .renderer, .tiler], id: \.self) { metric in
                    tile(metric, window, selected)
                }
            }
        }
    }

    private func neuralPanel(_ window: ProcessorWindow, _ selected: ProcessorFrame?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Neural Engine").font(.system(size: 17, weight: .semibold))
                Text("\(NeuralSensor.coreCount) cores").foregroundStyle(.secondary)
                Button("About Neural Engine activity", systemImage: "info.circle") { explainingNeural.toggle() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    .popover(isPresented: $explainingNeural) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Neural Engine memory activity").font(.headline)
                            Text("These percentages show how often memory traffic moved above the lowest hardware band, labeled 2 GB/s. Each graph counts samples across the Neural Engine’s memory links.")
                            Text("Read + write uses a separate combined counter. Light workloads can stay in the lowest band. These readings can reveal bursts of activity, but can’t measure how busy each core is.")
                            Text("A dash means no samples were available. Some chips stop reporting when idle.").foregroundStyle(.secondary)
                        }.frame(width: 325).fixedSize(horizontal: false, vertical: true).padding(18)
                    }
                Spacer()
                Text("Memory samples above the 2 GB/s band").font(.callout).foregroundStyle(.secondary)
            }
            if window.frames.contains(where: { $0.neural.combined != nil || $0.neural.read != nil || $0.neural.write != nil }) {
                HStack(spacing: 10) {
                    ForEach([ProcessorMetric.combined, .read, .write], id: \.self) { metric in
                        tile(metric, window, selected)
                    }
                }
            } else {
                Label("No Neural Engine memory samples in this period. Some Macs pause reporting while idle.",
                      systemImage: "chart.line.flattrend.xyaxis").font(.callout).foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
        }
    }

    private func tile(_ metric: ProcessorMetric, _ window: ProcessorWindow, _ selected: ProcessorFrame?) -> some View {
        let load = selected.flatMap(metric.load)
        let small = metric.stacked
        let value = percentText(load?.busy, precise: !small)
        let details = small ? "User \(percentText(load?.user)) · System \(percentText(load?.system)) · Idle \(percentText(load?.idle))" : value
        return VStack(spacing: 5) {
            HStack(spacing: 4) {
                if !small { Circle().fill(metric.tint).frame(width: 8, height: 8) }
                Text(metric.title).foregroundStyle(.secondary)
                Spacer(minLength: 1)
                Text(value).fontWeight(.semibold).monospacedDigit()
            }.font(small ? .callout : .body).lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 9).padding(.top, 8)
            ProcessorPlot(metric: metric, window: window, selected: selected, cursor: $cursor)
                .frame(height: small ? 45 : 63)
        }
        .background(.primary.opacity(0.043))
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.075)))
        .help("\(metric.title) · \(details)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(small ? "\(metric.title), \(value). \(details)" : "\(metric.title), \(value)")
        .accessibilityIdentifier("processor-\(metric.title)")
    }
}
