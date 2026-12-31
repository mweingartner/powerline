import SwiftUI

// Precompute the step plots once per session so the playhead can move
// without repeatedly walking every memory change in a long recording.
struct RecordingModelPlot: Identifiable {
    let track: SessionModelTimeline.Track
    let start: Double
    let span: Double
    let runs: [InferenceRun]
    let speeds: PlaybackRates
    let rateLine: CGPath
    let rateY: (Double) -> Double
    let range: ClosedRange<Double>?
    let bands: CGPath
    let throughput: CGPath
    func current(at time: Double) -> InferenceRun? { InferenceTimeline.current(runs, at: time) }

    func speed(at time: Double) -> String? {
        if let sample = speeds.at(time) { return sample.speed }
        guard let run = current(at: time), !speeds.sampled.contains(run.id), run.rate != nil else { return nil }
        return run.speed
    }

    func activity(at time: Double) -> String? {
        if let sample = speeds.at(time) { return sample.speed }
        guard let run = current(at: time) else { return nil }
        if speeds.sampled.contains(run.id) { return "In request" }
        return run.rate == nil ? "Timed request" : "Avg " + run.speed
    }

    private let loaded: CGPath
    private let level: CGPath
    private let unknown: CGPath
    var id: LoadedModel.ID { track.id }

    init(_ track: SessionModelTimeline.Track, start: Double, span: Double, runs: [InferenceRun] = [],
         speeds: PlaybackRates = PlaybackRates()) {
        self.runs = runs
        self.speeds = speeds
        let regions = CGMutablePath(), rates = CGMutablePath(), line = CGMutablePath()
        let values = speeds.intervals.map { $0.sample.rate }
        let averages = runs.filter { !speeds.sampled.contains($0.id) }.compactMap(\.rate)
        let top = max(1, values.max() ?? 0, averages.max() ?? 0)
        let floor = values.isEmpty ? 0 : max(0, min(values.min() ?? top, averages.min() ?? top, top * 0.9))
        self.range = values.min().flatMap { low in values.max().map { low...$0 } }
        func ordinate(_ value: Double) -> Double { 0.90 - 0.80 * (value - floor) / (top - floor) }
        self.rateY = ordinate
        var lastEnd: Double?
        for point in speeds.intervals where point.end > start {
            let x = max(0, (point.start - start) / span)
            let y = ordinate(point.sample.rate)
            let p = CGPoint(x: x, y: y)
            if lastEnd == point.start { line.addLine(to: p) } else { line.move(to: p) }
            line.addLine(to: CGPoint(x: min(1, (point.end - start) / span), y: y))
            lastEnd = point.end
        }
        self.rateLine = line
        for run in runs {
            let left = max(0, (run.start - start) / span)
            let right = min(1, (run.end - start) / span)
            guard right > left else { continue }
            let width = max(0.002, right - left)
            regions.addRect(CGRect(x: left, y: 0, width: width, height: 1))
            if let speed = run.rate, !speeds.sampled.contains(run.id) {
                let height = 1 - ordinate(speed)
                rates.addRect(CGRect(x: left, y: 1 - height, width: width, height: height))
            }
        }
        self.bands = regions
        self.throughput = rates
        self.track = track
        self.start = start
        self.span = span
        let loaded = CGMutablePath(), level = CGMutablePath(), unknown = CGMutablePath()
        let peak = max(1, Double(track.peak?.entry?.bytes ?? 0))
        var connected = false
        for (index, point) in track.changes.enumerated() {
            guard let entry = point.entry else { connected = false; continue }
            let end = index + 1 < track.changes.count ? track.changes[index + 1].time : start + span
            let x = max(0, (point.time - start) / span)
            let right = min(1, max(x + 0.002, (end - start) / span))
            guard right >= x else { continue }
            loaded.addRect(CGRect(x: x, y: 0, width: right - x, height: 1))
            if let bytes = entry.bytes {
                let y = 0.88 - 0.74 * Double(bytes) / peak
                if connected && point.kind == .memory { level.addLine(to: CGPoint(x: x, y: y)) }
                else { level.move(to: CGPoint(x: x, y: y)) }
                level.addLine(to: CGPoint(x: right, y: y))
                connected = true
            } else {
                unknown.move(to: CGPoint(x: x, y: 0.5))
                unknown.addLine(to: CGPoint(x: right, y: 0.5))
                connected = false
            }
        }
        self.loaded = loaded
        self.level = level
        self.unknown = unknown
    }

    func draw(_ c: CGContext, in rect: CGRect, time: Double, ink: CGColor, cursor: CGColor,
              bandsVisible: Bool = true) {
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: rect.minX, y: rect.minY)
        let w = rect.width, h = rect.height
        c.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: rect.size), cornerWidth: 5, cornerHeight: 5, transform: nil))
        c.clip()
        c.setFillColor(cursor.copy(alpha: 0.055) ?? cursor)
        c.fill(CGRect(origin: .zero, size: rect.size))
        func path(_ p: CGPath) {
            c.saveGState()
            c.scaleBy(x: w, y: h)
            c.addPath(p)
            c.restoreGState()
        }
        c.setFillColor(ink.copy(alpha: 0.19) ?? ink)
        path(loaded)
        c.fillPath()
        c.setStrokeColor(ink)
        c.setLineWidth(h * 0.064)
        c.setLineJoin(.round)
        path(level)
        c.strokePath()
        c.setLineDash(phase: 0, lengths: [h * 0.16, h * 0.12])
        path(unknown)
        c.strokePath()
        if bandsVisible && !runs.isEmpty {
            c.saveGState()
            c.translateBy(x: 0, y: h * 0.83)
            c.scaleBy(x: 1, y: 0.17)
            c.setFillColor(CGColor(red: 0.02, green: 0.73, blue: 0.52, alpha: 1))
            path(bands)
            c.fillPath()
            c.restoreGState()
        }
        c.setFillColor(cursor)
        let width = max(1.5, h / 18)
        c.fill(CGRect(x: min(w - width, max(0, (time - start) / span * w - width / 2)),
                      y: 0, width: width, height: h))
    }
}

struct SessionModelsView: View {
    let plots: [RecordingModelPlot]
    let inventory: SessionInventory?
    let time: Double
    let live: Bool
    let seek: (Double) -> Void
    @State private var expanded: Set<LoadedModel.ID> = []
    @State private var explanation = false
    @Environment(\.self) private var environment
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if plots.isEmpty {
            HStack(spacing: 6) {
                Label("Local models", systemImage: "cube.transparent")
                Text("·")
                Text(inventory?.summary ?? "No model data in this recording")
                Spacer()
            }.font(.callout).foregroundStyle(.secondary)
        } else {
            Panel(inset: 16) {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Label("Local models", systemImage: "cube.transparent").font(.headline)
                        Button("About recorded models", systemImage: "info.circle") { explanation = true }
                            .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                            .popover(isPresented: $explanation) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("GPU memory by model").font(.headline)
                                    Text("Shading shows when a server reported a loaded instance. Each line scales to its own peak. Dashes mark a loaded model whose memory is unknown.")
                                    Text("≈ indicates the graphics footprint of a matched worker, which can include runtime buffers. Missing replies interrupt coverage. Load and unload times are the first observations of each change.")
                                    Text("Green marks timed requests and observed output. ≈ rates estimate delivery speed. Avg shows the completed average when there are no samples for that run.")
                                }.padding(18).frame(width: 345)
                            }
                        Text("·  " + (inventory?.summary ?? "No reading")).foregroundStyle(.secondary)
                            .accessibilityIdentifier("sessionModelCount")
                        Spacer()
                        Text("GPU memory at " + SessionInfo.clock(time)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    ForEach(plots) { plot in
                        Divider()
                        row(plot)
                    }
                    if plots.allSatisfy({ $0.runs.isEmpty }) {
                        Text(live ? "Rates appear when Powerline detects sustained output or receives a timing report." : "No inference timing captured. Loaded models can be idle or running.")
                            .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private func row(_ plot: RecordingModelPlot) -> some View {
        let model = plot.track
        let entry = inventory?.entry(model.id)
        let open = expanded.contains(model.id)
        let color: Color = switch model.id.server {
        case .ollama: .blue
        case .studio: .purple
        case .chatter: .teal
        }
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Button {
                    if open { expanded.remove(model.id) } else { expanded.insert(model.id) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption.bold())
                            .frame(width: 12).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                            HStack(spacing: 5) {
                                Text(model.id.server.rawValue).foregroundStyle(.secondary)
                                if let activity = plot.activity(at: time) {
                                    Text(activity).foregroundStyle(Color.charge)
                                } else if !plot.runs.isEmpty { Text(plot.runs.count == 1 ? "·  1 run" : "·  \(plot.runs.count) runs").foregroundStyle(.secondary) }
                            }.font(.callout).lineLimit(1).minimumScaleFactor(0.78)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).frame(width: 205)
                    .help(model.title + " · Show loading times")
                    .accessibilityIdentifier("recordedModel-" + model.id.instance)
                Canvas { context, size in
                    let ink = color.resolve(in: environment).cgColor
                    let marker = Color.primary.resolve(in: environment).cgColor
                    context.withCGContext { c in
                        plot.draw(c, in: CGRect(origin: .zero, size: size), time: time, ink: ink, cursor: marker)
                    }
                }.frame(height: 32)
                    .overlay {
                        if !live {
                            GeometryReader { geo in
                                Color.clear.contentShape(Rectangle())
                                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                                        let portion = min(1, max(0, value.location.x / max(1, geo.size.width)))
                                        seek(plot.start + plot.span * portion)
                                    })
                            }
                        }
                    }
                VStack(alignment: .trailing, spacing: 3) {
                    Text(inventory?.state(model.id) ?? "No reading")
                        .font(.body.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(entry == nil ? Color.secondary : Color.primary)
                        .accessibilityIdentifier("recordedBytes-" + model.id.instance)
                    Text(entry?.attribution ?? (inventory?.reporting.contains(model.id.server) == true ? "Server confirmed" : "Unconfirmed"))
                        .font(.callout).foregroundStyle(.secondary)
                }.lineLimit(1).minimumScaleFactor(0.85).frame(width: 145, alignment: .trailing)
            }
            if open {
                HStack {
                    Text(model.title).fontWeight(.medium).textSelection(.enabled)
                    Spacer()
                    if let peak = model.peak, let row = peak.entry {
                        Button("Peak  " + row.amount + "  ·  " + SessionInfo.clock(peak.time)) { seek(peak.time) }
                            .buttonStyle(.link).disabled(live).accessibilityIdentifier("sessionModelPeak")
                    }
                }
                ForEach(model.transitions) { change in
                    Button {
                        seek(change.time)
                    } label: {
                        HStack {
                            Text(SessionInfo.clock(change.time)).monospacedDigit().foregroundStyle(color)
                            Text(change.kind.rawValue)
                            Spacer()
                            if let reading = change.entry {
                                Text(reading.bytes == nil ? reading.attribution : reading.amount).monospacedDigit()
                            }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(live)
                        .accessibilityIdentifier("modelChange-" + change.kind.rawValue)
                }
            }
        }
    }
}
