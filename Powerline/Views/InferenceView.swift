import SwiftUI

// Sensor curves are normalized independently but share one recording clock.
// Build paths outside playback updates and retain brief spikes on long takes.
struct InferenceTrace {
    let path: CGPath
    let metric: SessionMetric

    init(_ metric: SessionMetric, session: Recording, start: Double, span: Double) {
        self.metric = metric
        let range = session.stats.ranges[metric]
        let top = metric == .gpu ? 100 : max(1, range?.high.value ?? 1)
        let bottom = metric == .gpuTemp ? max(0, (range?.low.value ?? 0) - 3) : 0
        let line = CGMutablePath()
        var active = false
        var bucket = -1
        var minY = 0.0, maxY = 0.0
        func emit() {
            guard bucket >= 0 else { return }
            let x = Double(bucket) / 1200
            let p = CGPoint(x: x, y: minY)
            if active { line.addLine(to: p) } else { line.move(to: p) }
            line.addLine(to: CGPoint(x: x, y: maxY))
            active = true
            bucket = -1
        }
        for frame in session.frames[session.index(at: start)...] {
            if frame.elapsed > start + span { break }
            let value = metric.value(frame)
            if frame.reading.newSegment || value == nil { emit(); active = false }
            guard let value else { continue }
            let x = Int((max(0, frame.elapsed - start) / span * 1200).rounded())
            let y = 0.90 - 0.80 * (value - bottom) / max(1, top - bottom)
            if x != bucket { emit(); bucket = x; minY = y; maxY = y }
            else { minY = min(minY, y); maxY = max(maxY, y) }
        }
        emit()
        self.path = line
    }

    var color: Color {
        switch metric {
        case .gpu: .purple
        case .watts: .orange
        default: .pink
        }
    }
}

struct InferenceView: View {
    let board: SessionBoard
    let time: Double
    let frame: SessionFrame
    let live: Bool
    let fahrenheit: Bool
    let seek: (Double) -> Void
    @State private var selection: LoadedModel.ID?
    @State private var explaining = false
    @State private var detail: SessionBoard.RunDetail?
    private var plots: [RecordingModelPlot] { board.plots.filter { !$0.runs.isEmpty } }
    private var selected: RecordingModelPlot? {
        plots.first { $0.id == selection } ?? plots.first { $0.current(at: time) != nil } ?? plots.first
    }

    var body: some View {
        if let full = selected {
            let plot = detail?.plot ?? full
            Panel(inset: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    header(full)
                    VStack(spacing: 4) {
                        graph(plot, title: "Output speed", value: plot.speed(at: time) ?? Format.missing,
                              path: plot.throughput, color: .charge, filled: true)
                        ForEach(detail?.traces ?? board.inferenceTraces, id: \.metric) { trace in
                            let value = trace.metric.value(frame)
                            graph(plot, title: trace.metric == .gpu ? "GPU utilization" : trace.metric.title,
                                  value: trace.metric.text(value, fahrenheit: fahrenheit), path: trace.path,
                                  color: trace.color, filled: false)
                                .help(trace.metric == .watts ? (frame.usesSMCPower == true ? "System power from the SMC" : "Power controller reading. Updates may be slower than the recording interval.") : trace.metric.title)
                        }
                    }
                    footer(plot)
                }
            }
            .onChange(of: time) {
                if let run = detail?.run, time < run.start || time >= run.end { detail = nil }
            }
        }
    }

    private func jump(_ run: InferenceRun, in plot: RecordingModelPlot) {
        selection = plot.id
        if detail != nil { detail = board.detail(run, in: plot) }
        seek(run.midpoint)
    }

    private func header(_ plot: RecordingModelPlot) -> some View {
        HStack(spacing: 8) {
            Label("Inference", systemImage: "waveform.path.ecg").font(.headline)
            Button("About inference", systemImage: "info.circle") { explaining.toggle() }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                .popover(isPresented: $explaining) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Inference timing").font(.headline)
                        Text("Green bands mark timed requests or observed output. The green line shows rolling speed estimates from local connection counters. Each step holds one reading. Gaps mean no estimate was available.")
                        Text("≈ marks an estimate. When a run has no samples, a solid bar shows its average if available. A request average can include prompt processing.")
                        Text("GPU utilization, power and temperature cover the whole Mac. The cursor uses the latest sensor reading at or before that time. A brief request can fall between readings.")
                        Text("Powerline needs an identifiable model. Very short or buffered replies may have no readings. A gap alone can’t tell you whether a model was idle.")
                    }.padding(18).frame(width: 370)
                }
            if plots.count > 1 {
                Picker("Model", selection: Binding(get: { plot.id }, set: { detail = nil; selection = $0 })) {
                    ForEach(plots) { item in
                        Text(item.track.title + " · " + item.id.server.rawValue).tag(item.id)
                    }
                }.labelsHidden().frame(maxWidth: 300)
            } else {
                Text(plot.track.title).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
            Spacer()
            if !live {
                if plot.range != nil {
                    let title = detail == nil ? "Zoom to run" : "Show full session"
                    Button(title, systemImage: detail == nil ? "plus.magnifyingglass" : "minus.magnifyingglass") {
                        if detail != nil { detail = nil }
                        else if let run = plot.current(at: time) ?? plot.runs.first(where: { $0.start > time }) ?? plot.runs.last {
                            selection = plot.id
                            detail = board.detail(run, in: plot)
                            if time < run.start || time >= run.end { seek(run.midpoint) }
                        }
                    }.labelStyle(.iconOnly).help(title).accessibilityIdentifier("focusRun")
                }
                Menu {
                    ForEach(Array(plot.runs.enumerated()), id: \.element.id) { index, run in
                        Button("Run \(index + 1)  ·  \(InferenceRun.clock(run.start))  ·  \(run.rate != nil ? "Avg " + run.speed : run.source == .sampled ? "Observed output" : "Timed request")") {
                            jump(run, in: plot)
                        }
                    }
                } label: {
                    Text(plot.runs.count == 1 ? "1 run" : "\(plot.runs.count) runs")
                }.fixedSize().accessibilityIdentifier("inferenceRuns")
                Button("Previous run", systemImage: "chevron.left") {
                    if let run = plot.runs.last(where: { $0.midpoint < time - 0.001 }) { jump(run, in: plot) }
                }.labelStyle(.iconOnly).disabled((plot.runs.first?.midpoint ?? 0) >= time - 0.001)
                    .accessibilityIdentifier("previousInference")
                Button("Next run", systemImage: "chevron.right") {
                    if let run = plot.runs.first(where: { $0.midpoint > time + 0.001 }) { jump(run, in: plot) }
                }.labelStyle(.iconOnly).disabled((plot.runs.last?.midpoint ?? 0) <= time + 0.001)
                    .accessibilityIdentifier("nextInference")
            }
        }
    }

    private func graph(_ plot: RecordingModelPlot, title: String, value: String, path: CGPath, color: Color, filled: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                if filled, let range = plot.range {
                    Text("\(Format.number(range.lowerBound))–\(Format.number(range.upperBound)) tok/s")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
            }.frame(width: 122, alignment: .leading)
            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                let transform = CGAffineTransform(scaleX: size.width, y: size.height)
                context.clip(to: Path(roundedRect: rect, cornerRadius: 5))
                context.fill(Path(rect), with: .color(.primary.opacity(0.045)))
                context.fill(Path(plot.bands).applying(transform), with: .color(Color.charge.opacity(0.14)))
                let mark = Path(path).applying(transform)
                if filled {
                    context.fill(mark, with: .color(color.opacity(0.65)))
                    let line = Path(plot.rateLine).applying(transform)
                    context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                    if let sample = plot.speeds.at(time) {
                        let y = plot.rateY(sample.rate) * size.height
                        let x = (time - plot.start) / plot.span * size.width
                        let dot = Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8))
                        context.fill(dot, with: .color(color))
                        context.stroke(dot, with: .color(.primary), lineWidth: 1.4)
                    }
                } else { context.stroke(mark, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round)) }
                let cursor = (time - plot.start) / plot.span * size.width
                context.fill(Path(CGRect(x: max(0, min(size.width - 1.5, cursor - 0.75)), y: 0,
                                         width: 1.5, height: size.height)), with: .color(.primary))
            }.frame(height: filled && plot.range != nil ? 48 : 32)
                .overlay {
                    if !live {
                        GeometryReader { geo in
                            Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                                selection = plot.id
                                let t = plot.start + plot.span * min(1, max(0, drag.location.x / max(1, geo.size.width)))
                                seek(min(t, detail?.run.end.nextDown ?? t))
                            })
                        }
                    }
                }
            Text(value).monospacedDigit().fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.75)
                .frame(width: 134, alignment: .trailing)
                .accessibilityIdentifier("inference-" + title)
        }
    }

    private func footer(_ plot: RecordingModelPlot) -> some View {
        HStack {
            if let run = plot.current(at: time) {
                Image(systemName: "waveform").foregroundStyle(Color.charge)
                if let sample = plot.speeds.at(time) {
                    Text(sample.path == .runner ? "Worker estimate" : "Client stream estimate")
                    if run.rate != nil { Text("·  Avg " + run.speed) }
                } else {
                    Text(run.source.label)
                    if plot.speeds.sampled.contains(run.id), run.rate != nil { Text(run.speed) }
                }
                if let count = run.tokens {
                    Text("·  " + (run.source == .mlx ? "≈" : "") + count.formatted() + " tokens")
                }
                Text("·  \(InferenceRun.clock(run.start)) – \(InferenceRun.clock(run.end))").monospacedDigit()
            } else {
                Text(live ? "Waiting for a rate or timing report." : "Select a run or drag across the graphs to compare readings.")
            }
            Spacer()
            Text(InferenceRun.clock(time)).monospacedDigit()
        }.font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
    }
}
