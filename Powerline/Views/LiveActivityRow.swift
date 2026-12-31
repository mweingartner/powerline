import SwiftUI

extension Color {
    static func liveOutput(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .charge : Color(red: 0.0, green: 0.39, blue: 0.28)
    }
}

struct LiveActivityRow: View {
    let reading: LiveReading
    let instance: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tint: Color {
        switch reading.phase {
        case .loaded: .secondary
        case .prompt: scheme == .dark ? .load : .indigo
        case .decoding, .generating: .liveOutput(scheme)
        }
    }

    private var symbol: String {
        switch reading.phase {
        case .loaded: "circle"
        case .prompt: "text.alignleft"
        case .decoding, .generating: "waveform"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .symbolEffect(.variableColor.iterative, options: .repeating,
                                  isActive: reading.phase == .generating && !reduceMotion)
                    .accessibilityHidden(true)
                Text(reading.phase.label)
                    .accessibilityIdentifier("livePhase-\(instance)")
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(tint.opacity(0.1), in: Capsule())
            .fixedSize()

            switch reading.phase {
            case .loaded:
                if let run = reading.last {
                    let date = run.finished
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 5) {
                            lastRate(run)
                            Text("·")
                            Text(date, style: .time)
                        }.fixedSize()
                        lastRate(run)
                    }.help("\(run.source.label) at \(date.formatted(date: .omitted, time: .standard))")
                }
            case .prompt(let done, let total):
                Text("\(done.formatted()) of \(total.formatted())").monospacedDigit()
            case .decoding:
                Text("Rate pending").help("Waiting for a measurable output stream or a completed rate.")
            case .generating:
                if let rate = reading.rateText {
                    Text(rate).font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary).monospacedDigit().fixedSize()
                        .accessibilityIdentifier("liveRate-\(instance)")
                    if reading.streams > 1 {
                        Text("\(reading.streams) streams")
                    } else if reading.history.count >= 2 {
                        RateTrace(values: reading.history).frame(maxWidth: 90, maxHeight: 20)
                    }
                } else {
                    Text("Measuring…")
                }
            }
        }
        .lineLimit(1).font(.callout).foregroundStyle(.secondary)
        .help(detail)
    }

    private func lastRate(_ run: GenerationMetric) -> some View {
        Text(run.rate == nil ? "Last request" : "Last \(InferenceRun.speed(run.rate, run.source))")
            .monospacedDigit().accessibilityIdentifier("lastRate-\(instance)")
    }

    private var detail: String {
        switch reading.phase {
        case .loaded: "In memory. No generation signal observed. Some clients only report completed requests."
        case .prompt: "The runner is processing the input."
        case .decoding: "Prompt processing has finished. Some engines report speed only after the response ends."
        case .generating:
            switch reading.automatic {
            case .runner: "Automatic estimate from local worker output. A packet can contain more or less than one token."
            case .client: "Automatic estimate from local server output. Batching can make this less accurate than the completed rate."
            case nil:
                reading.approximate ? "Estimated from output fragments. Fragments can span multiple tokens."
                    : "Output tokens received per second over the last 1.5 seconds, summed across active streams."
            }
        }
    }
}

private struct RateTrace: View {
    let values: [Double]
    var body: some View {
        Canvas { context, size in
            guard let peak = values.max(), peak > 0, values.count > 1 else { return }
            let floor = min(values.min() ?? 0, peak * 0.85)
            var line = Path()
            for (index, value) in values.enumerated() {
                let x = (size.width - 4) * Double(index) / Double(values.count - 1)
                let y = 3 + (size.height - 6) * (peak - value) / (peak - floor)
                let point = CGPoint(x: x, y: y)
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width - 4, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [.charge.opacity(0.3), .clear]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(.charge), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
            if let end = line.currentPoint {
                context.fill(Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)), with: .color(.charge))
            }
        }
        .accessibilityHidden(true)
    }
}

struct LiveRatesHelp: View {
    @Binding var disabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Show live inference", isOn: Binding(get: { !disabled }, set: { disabled = !$0 }))
                .toggleStyle(.switch).font(.headline).accessibilityIdentifier("showLiveInference")
            Text("Ollama and LM Studio are monitored automatically while Local Models is open. You can keep using your usual AI apps.")
            Divider()
            Label("Generating", systemImage: "waveform").font(.headline)
            Text("≈ marks a live estimate from local output packets. Runtimes can group tokens together or split them up. Last shows the completed average when available.")
            Label("Loaded", systemImage: "circle").font(.headline)
            Text("The model is in memory with no observed generation. Very short or buffered replies may have no live speed. If several models could match, the speed stays blank.")
            Divider()
            Label("Recordings can capture these estimates even with this panel closed. Manage inference timing in Settings → Privacy. Powerline never inspects packet contents or saves prompts or replies.", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary)
        }.frame(width: 330, alignment: .leading).padding(18).fixedSize(horizontal: false, vertical: true)
    }
}
