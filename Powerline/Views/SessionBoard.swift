import CoreGraphics
import CoreText
import Foundation

// A common drawing surface keeps the player and the exported movie in sync.
// Time-series geometry is built once per recording, independent of the cursor.
struct SessionBoard {
    static let width = 1600, height = 900
    private let tracks: [(SessionMetric, CGPath, Double, Double)]
    let plots: [RecordingModelPlot]
    let inferenceTraces: [InferenceTrace]
    private let sampleTimes: [Double]

    struct RunDetail {
        let run: InferenceRun
        let plot: RecordingModelPlot
        let traces: [InferenceTrace]
    }

    // Rebuild just the selected run at full resolution. Stretching the
    // session overview would lose short spikes in hour-long recordings.
    func detail(_ run: InferenceRun, in plot: RecordingModelPlot) -> RunDetail {
        let span = max(0.001, run.end - run.start)
        let samples = plot.speeds.intervals.filter { run.start <= $0.start && $0.start < run.end }
        let rates = PlaybackRates(samples, runs: [run])
        let focused = RecordingModelPlot(plot.track, start: run.start, span: span, runs: [run], speeds: rates)
        let traces = inferenceTraces.map { InferenceTrace($0.metric, session: session, start: run.start, span: span) }
        return RunDetail(run: run, plot: focused, traces: traces)
    }

    func adjacentSample(at time: Double, by delta: Int) -> Double {
        var low = 0, high = sampleTimes.count
        while low < high {
            let mid = (low + high) / 2
            if sampleTimes[mid] <= time { low = mid + 1 } else { high = mid }
        }
        let current = max(0, low - 1)
        let target = delta < 0 && time > sampleTimes[current] + 0.05 ? current : current + delta
        return sampleTimes[min(sampleTimes.count - 1, max(0, target))]
    }
    var movieEvents: [Double] {
        plots.prefix(movieRows).flatMap { plot in
            plot.runs.flatMap { [$0.start, $0.end] } + plot.speeds.intervals.flatMap { [$0.start, $0.end] }
        }
    }
    // Add rows below the original dashboard for model-aware movies. Limit
    // very tall videos to a practical encoder size. The player shows all rows.
    private var movieRows: Int { min(plots.count, 24) }
    private var movieRowHeight: Int { plots.prefix(movieRows).contains { $0.range != nil } ? 100 : 68 }
    var movieHeight: Int { plots.isEmpty ? Self.height : Self.height + 88 + movieRows * movieRowHeight }
    private let session: Recording
    private let fahrenheit: Bool
    private let span: Double
    private let start: Double

    init(_ session: Recording, fahrenheit: Bool, live: Bool = false, includeModels: Bool = true) {
        self.session = session
        self.fahrenheit = fahrenheit
        let start = live ? max(0, session.length - 60) : 0
        let span = max(session.length - start, 0.1)
        self.span = span
        self.start = start
        let inference = includeModels ? InferenceTimeline(session) : nil
        plots = includeModels ? SessionModelTimeline(session).tracks.map {
            RecordingModelPlot($0, start: start, span: span, runs: inference?.byModel[$0.id] ?? [],
                               speeds: inference?.rates[$0.id] ?? PlaybackRates())
        } : []
        let midpoints = plots.flatMap { $0.speeds.intervals.map(\.start) }
        let times = session.frames.map(\.elapsed)
        sampleTimes = midpoints.isEmpty ? times : Set(times + midpoints).sorted()
        inferenceTraces = plots.allSatisfy { $0.runs.isEmpty } ? [] : [SessionMetric.gpu, .watts, .gpuTemp].map {
            InferenceTrace($0, session: session, start: start, span: span)
        }
        let frames = session.frames[session.index(at: start)...]
        tracks = SessionMetric.tracks.map { metric in
            let path = CGMutablePath()
            let range = session.stats.ranges[metric]
            let low: Double, high: Double
            switch metric {
            case .memory, .gpuMemory, .charge:
                let pad = metric == .charge ? 1.0 : 0.05
                low = max(0, (range?.low.value ?? 0) - pad)
                high = (range?.high.value ?? 0) + pad
            case .fans, .watts: low = 0; high = max(1, range?.high.value ?? 0)
            default: low = 0; high = 100
            }

            // Keep isolated spikes in long recordings, even at movie resolution.
            var bucket = -1, minimum = 1.0, maximum = 0.0
            var connected = false
            func flush() {
                guard bucket >= 0 else { return }
                let p = CGPoint(x: Double(bucket), y: 54 * (1 - minimum))
                if connected { path.addLine(to: p) } else { path.move(to: p) }
                path.addLine(to: CGPoint(x: Double(bucket), y: 54 * (1 - maximum)))
                connected = true
                bucket = -1
            }
            for f in frames {
                let value = metric.value(f)
                if f.reading.newSegment || value == nil { flush(); connected = false }
                guard let value else { continue }
                let x = Int((max(0, f.elapsed - start) * 630 / span).rounded())
                let y = (value - low) / (high - low)
                if x != bucket {
                    flush()
                    bucket = x
                    minimum = y
                    maximum = y
                } else { minimum = min(minimum, y); maximum = max(maximum, y) }
            }
            flush()
            return (metric, path, low, high)
        }
    }

    func draw(_ c: CGContext, at time: Double, movie: Bool = false) {
        guard !session.frames.isEmpty else { return }
        let f = session.frames[session.index(at: time)]
        let info = session.info
        let white = 0xF5F8FF, dim = 0xABBDD3, mint = 0x5CE5BC, grid = 0x2F3E54
        let palette = [0x66BDFF, 0xBA9AFF, 0xFF9CDD, mint, 0x5ADCE9, 0xFFD078, 0x8CD3FA, 0xB4E986]
        func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                    blue: Double(hex & 255) / 255, alpha: alpha)
        }
        func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ fill: Int, _ radius: Double = 0) {
            guard w > 0 else { return }
            c.setFillColor(color(fill))
            c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                             cornerWidth: radius, cornerHeight: radius, transform: nil))
            c.fillPath()
        }
        func label(_ s: String, _ x: Double, _ y: Double, _ size: Double, _ ink: Int,
                   _ limit: Double, right: Bool = false, bold: Bool = false) {
            let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue-Medium") as CFString, size, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(ink)
            ]
            func line(_ s: String) -> CTLine {
                CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attributes))
            }
            let original = line(s)
            let clipped = CTLineCreateTruncatedLine(original, limit, .end, line("…")) ?? original
            let width = CTLineGetTypographicBounds(clipped, nil, nil, nil)
            c.saveGState()
            c.translateBy(x: x - (right ? width : 0), y: y)
            c.scaleBy(x: 1, y: -1)
            c.textMatrix = .identity
            c.textPosition = .zero
            CTLineDraw(clipped, c)
            c.restoreGState()
        }

        c.saveGState()
        defer { c.restoreGState() }
        rect(0, 0, 1600, 900, 0x101925)
        label("Powerline", 38, 57, 34, mint, 170, bold: true)
        label(info.title, 237, 56, 32, white, 728, bold: true)
        label(info.chip, 1280, 55, 26, dim, 300, right: true)
        label(SessionInfo.clock(time), 1558, 57, 36, white, 255, right: true, bold: true)
        rect(24, 90, 1020, 702, 0x192638, 24)
        rect(1062, 90, 514, 702, 0x192638, 24)
        let cursor = 390 + 630 * min(1, max(0, (time - start) / span))
        for i in 0...4 { rect(390 + 157.5 * Double(i), 110, 1, 662, grid) }
        rect(cursor - 1, 104, 2, 673, 0x90A1B7)
        for (i, track) in tracks.enumerated() {
            let (metric, path, low, high) = track
            let y = 145 + Double(i) * 85
            let ink = palette[i]
            let value = metric.value(f)
            let estimate = metric == .watts && f.reading.estimates.contains("system")
            let text = (estimate ? "≈" : "") + metric.text(value, fahrenheit: fahrenheit)
            label(metric.title, 48, y + 9, 26, dim, 180)
            label(text, 372, y + 10, 26, ink, 150, right: true, bold: true)
            if i < 7 { rect(48, y + 42, 971, 1, grid) }
            c.saveGState()
            c.translateBy(x: 390, y: y - 27)
            c.setLineJoin(.round)
            c.setLineCap(.round)
            c.setLineWidth(4)
            c.setStrokeColor(color(ink, 0.42))
            c.addPath(path)
            c.strokePath()
            c.clip(to: CGRect(x: -3, y: -5, width: cursor - 390 + 3, height: 64))
            c.setStrokeColor(color(ink))
            c.addPath(path)
            c.strokePath()
            c.restoreGState()
            if let value {
                let cy = y + 27 - (value - low) / (high - low) * 54
                rect(cursor - 8, cy - 8, 16, 16, ink, 8)
            }
        }

        label("CPU cores", 1088, 139, 30, white, 224, bold: true)
        label("0 – 100%", 1550, 138, 24, dim, 218, right: true)
        let count = f.cores.count
        let columns = max(1, (count + 19) / 20)
        let rows = max(1, (count + columns - 1) / columns)
        let column = 476.0 / Double(columns)
        let step = min(44, 618.0 / Double(rows))
        for (i, load) in f.cores.enumerated() {
            let y = 161 + step * (Double(i % rows) + 0.5)
            let x = 1088 + column * Double(i / rows)
            let group = info.cpuGroups.first { $0.cores.contains(i) }?.name
            let ink = group == "Super" ? 0xBA9AFF : group == "Efficiency" ? mint : palette[0]
            let name = columns == 1 ? "\(group == "All" ? "Core" : group ?? "Core") \(i + 1)" : "\(i + 1)"
            let offset = columns == 1 ? 192.0 : 38.0
            let width = column - offset - 91
            label(name, x, y + 8, 23, dim, offset - 5)
            rect(x + offset, y - 7, width, 14, grid, 7)
            if let load { rect(x + offset, y - 7, width * load / 100, 14, ink, 7) }
            label(SessionMetric.core(i).text(load, fahrenheit: fahrenheit), x + column - 14,
                  y + 8, 24, white, 76, right: true)
        }
        let units = TemperatureScale(fahrenheit: fahrenheit)
        label("CPU   " + units.text(f.reading.cpuCelsius), 42, 853, 26, white, 217)
        label("GPU   " + units.text(f.reading.gpuCelsius), 278, 853, 26, white, 210)
        label("Input   " + Format.watts(f.reading.input), 520, 853, 26, white, 245)
        label("ANE traffic  ·  Observations above the 2 GB/s band", 1556, 853, 26, dim, 780, right: true)
        if movie, !plots.isEmpty {
            rect(0, 900, 1600, Double(movieHeight - 900), 0x101925)
            rect(24, 900, 1552, Double(movieHeight - 924), 0x192638, 24)
            let extra = plots.count - movieRows
            let detail = extra > 0 ? "  ·  +\(extra) more in Powerline" : ""
            label("Local models" + detail, 48, 942, 28, white, 700, bold: true)
            let legend = movieRowHeight == 100 ? "GPU memory   ·   Green = output speed   ·   ≈ estimate" :
                inferenceTraces.isEmpty ? "GPU memory   ·   ≈ worker estimate" : "GPU memory   ·   Green = inference   ·   ≈ estimate"
            label(legend, 1550, 942, 24, dim, 750, right: true)
            for (i, plot) in plots.prefix(movieRows).enumerated() {
                let y = 960 + (Double(i) + 0.5) * Double(movieRowHeight)
                let ink = plot.id.server == .ollama ? palette[0] : plot.id.server == .studio ? palette[1] : mint
                label(plot.track.title, 48, y - 3, 25, white, 508, bold: true)
                label(plot.id.server.rawValue, 48, y + 22, 21, dim, 508)
                let trace = plot.range != nil
                plot.draw(c, in: CGRect(x: 580, y: y - (trace ? 40 : 19), width: 700, height: trace ? 32 : 40),
                          time: time, ink: color(ink), cursor: color(white), bandsVisible: !trace)
                if trace {
                    let box = CGRect(x: 580, y: y - 4, width: 700, height: 44)
                    c.saveGState()
                    c.clip(to: box)
                    let transform = CGAffineTransform(translationX: box.minX, y: box.minY)
                        .scaledBy(x: box.width, y: box.height)
                    c.concatenate(transform)
                    c.addPath(plot.bands)
                    c.setFillColor(color(mint, 0.11))
                    c.fillPath()
                    c.addPath(plot.rateLine)
                    c.concatenate(transform.inverted())
                    c.setStrokeColor(color(mint))
                    c.setLineWidth(2.6)
                    c.setLineJoin(.round)
                    c.strokePath()
                    c.setFillColor(color(white))
                    c.fill(CGRect(x: box.minX + (time - start) / span * box.width - 1, y: box.minY,
                                  width: 2, height: box.height))
                    c.restoreGState()
                }
                let current = f.inventory?.entry(plot.id)
                let amount = current?.bytes == nil && current != nil ? "Loaded  ·  —" : f.inventory?.state(plot.id) ?? "No reading"
                if let activity = plot.activity(at: time) {
                    label(amount, 1550, y - 2, 23, ink, 258, right: true, bold: true)
                    label(activity, 1550, y + 24, 23, mint, 255, right: true, bold: true)
                } else {
                    label(amount, 1550, y + 10, 26, current == nil ? dim : ink, 258, right: true, bold: true)
                }
            }
        }
    }
}
