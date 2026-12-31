import SwiftUI

extension MemoryPressure {
    var color: Color {
        switch self {
        case .normal: .charge
        case .warning: .orange
        case .critical: .red
        }
    }
}

private struct Portion: Identifiable {
    let name: String
    let value: Double
    let color: Color
    var id: String { name }
}

private struct Distribution: View {
    let portions: [Portion]
    let capacity: Double

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { geometry in
                let scale = geometry.size.width / max(0.01, capacity, portions.map(\.value).reduce(0,+))
                HStack(spacing: 0) {
                    ForEach(portions) { part in
                        Rectangle().fill(part.color.gradient).frame(width: max(0, part.value * scale))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.065)).clipShape(Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.06)))
            }.frame(height: 15).accessibilityHidden(true)
            HStack(spacing: 10) {
                ForEach(portions) { part in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Circle().fill(part.color).frame(width: 8, height: 8)
                            Text(part.name).font(.callout).foregroundStyle(.secondary)
                        }
                        Text(RAM.text(part.value)).font(.system(size: 16, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1).minimumScaleFactor(0.8).accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct Explanation: View {
    let label: String
    let message: String
    @State private var showing = false
    var body: some View {
        Button(label, systemImage: "info.circle") { showing.toggle() }
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            .popover(isPresented: $showing) {
                Text(message).frame(width: 320).fixedSize(horizontal: false, vertical: true).padding()
            }
    }
}

struct MemoryView: View {
    @Bindable var monitor: Monitor
    @State private var preview: Int?
    @State private var review: LimitChange?
    @State private var result: String?

    var body: some View {
        if let sample = monitor.power.memory {
            VStack(spacing: 16) {
                systemPanel(sample)
                limitPanel(sample)
                ModelEstimator(inputs: $monitor.modelInputs, sample: sample, preview: preview)
            }
            .sheet(item: $review) { change in
                LimitReview(change: change, paused: monitor.paused) {
                    review = nil
                    apply(change)
                }
            }
            .onChange(of: sample.overrideMiB) { _, _ in preview = nil }
        } else {
            ProgressView("Reading memory…").frame(maxWidth: .infinity, minHeight: 230)
        }
    }

    private func apply(_ change: LimitChange) {
        // This is the only path from the UI to the live administrator request.
        guard !monitor.paused else { return }
        do {
            try monitor.applyLimit(change)
            preview = nil
            result = change.restoring ? "System default restored." :
                "Verified \(RAM.text(change.targetGiB)). The change lasts until restart or restore."
        } catch {
            result = error.localizedDescription
        }
    }

    private func systemPanel(_ m: MemorySample) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 7) {
                    Text(m.unified ? "Unified Memory" : "Physical Memory").font(.system(size: 16, weight: .semibold))
                    Explanation(label: "About memory", message: "Apps estimates nonpurgeable anonymous memory. Wired pages stay in RAM. Compressed is the physical space used by the compressor. Available includes free and reclaimable memory. Other accounts for the remaining pages. Swap is on disk and is excluded from the bar. These estimates can differ from Activity Monitor.")
                    if let layout = m.layout {
                        Text("\(RAM.text(layout.used)) of \(RAM.text(m.total)) used")
                            .foregroundStyle(.secondary).monospacedDigit().padding(.leading, 5)
                    }
                    Spacer()
                    Circle().fill(m.pressure?.color ?? .secondary).frame(width: 9, height: 9)
                    Text("Pressure · \(m.pressure?.title ?? Format.missing)").fontWeight(.medium)
                    Button("Memory history", systemImage: "chart.xyaxis.line") {
                        monitor.range = .hour
                        monitor.focusMemory = true
                        monitor.page = .history
                    }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.tint).padding(.leading, 6)
                    .help("View memory pressure in History").accessibilityIdentifier("memoryHistory")
                }
                if let layout = m.layout {
                    Distribution(portions: [
                        Portion(name: "Apps", value: layout.apps, color: .load),
                        Portion(name: "Wired", value: layout.wired, color: .input),
                        Portion(name: "Compressed", value: layout.compressed, color: .orange),
                        Portion(name: "Other", value: layout.other, color: .gray),
                        Portion(name: "Available", value: layout.available, color: .charge)
                    ], capacity: m.total)
                } else {
                    Text("Memory breakdown unavailable").foregroundStyle(.secondary)
                }
                HStack {
                    Text("Swap used   \(RAM.text(m.swap))")
                    Spacer()
                    Text("Metal recommendation   \(RAM.text(m.metal, digits: 2))")
                }.font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private func limitPanel(_ m: MemorySample) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    Text("GPU Wired Memory Limit").font(.system(size: 16, weight: .semibold))
                    Explanation(label: "About GPU memory limits", message: "This system-wide ceiling controls how much memory the GPU can keep resident. Raising it does not reserve RAM, increase installed memory or force a model runner to use it. At the system default, Powerline uses Metal’s recommended working set as a planning estimate. A custom limit takes effect only after confirmation and administrator authorization. Restarting clears Powerline’s override.")
                    Spacer()
                    if let value = m.overrideMiB {
                        Text(value == 0 ? "System Default" : "Custom limit").fontWeight(.medium)
                            .accessibilityIdentifier("activeLimitMode")
                        if preview != nil {
                            Text(RAM.text(m.activeLimit, digits: 2))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                if let range = m.customRange, let active = m.activeLimit {
                    limitEditor(m, range: range, active: active)
                } else {
                    Text("Custom limits require a supported unified-memory GPU and a readable macOS limit.")
                        .foregroundStyle(.secondary)
                }
                if let result {
                    HStack {
                        Text(result).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Dismiss", systemImage: "xmark") { self.result = nil }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }.font(.callout)
                }
            }
        }
    }

    private func limitEditor(_ m: MemorySample, range: ClosedRange<Int>, active: Double) -> some View {
        let proposed = preview.map(Double.init) ?? active
        let risk = LimitRisk(total: m.total, proposed: proposed)
        let color: Color = risk == .high ? .red : risk == .caution ? .orange : .accentColor
        let rangeDouble = Double(range.lowerBound)...Double(range.upperBound)
        let apply = preview.flatMap { LimitChange(original: m, customGiB: $0) }
        let restore = LimitChange(original: m, customGiB: nil)
        let value = Binding<Double>(get: {
            min(rangeDouble.upperBound, max(rangeDouble.lowerBound, proposed))
        }, set: { newValue in
            let target = Int(newValue.rounded())
            guard range.contains(target) else { return }
            preview = Double(target) == active ? nil : target
            result = nil
        })
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(preview == nil ? (m.overrideMiB == 0 ? "GPU budget" : "Current") : "Preview").foregroundStyle(.secondary)
                Text(RAM.text(proposed, digits: 2))
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                if preview != nil {
                    Button("Discard") { preview = nil }.buttonStyle(.link)
                        .accessibilityIdentifier("discardLimit")
                }
                Spacer()
                Text(RAM.text(max(0, m.total - proposed), digits: 2)).fontWeight(.semibold)
                    .foregroundStyle(risk == .standard ? Color.primary : color)
                Text("left for macOS and apps at full use").foregroundStyle(.secondary)
            }.monospacedDigit()
            HStack(spacing: 10) {
                Text("\(range.lowerBound) GiB").foregroundStyle(.secondary)
                Slider(value: value, in: rangeDouble) { Text("Preview GPU limit") }
                    .labelsHidden().tint(color).accessibilityIdentifier("gpuLimitSlider")
                    .accessibilityValue(RAM.text(proposed, digits: 2))
                Text("\(range.upperBound) GiB").foregroundStyle(.secondary)
                // Metal's recommendation can be fractional. Start at the
                // adjacent whole GiB in the chosen direction.
                Stepper("Preview GPU limit", onIncrement: proposed >= rangeDouble.upperBound ? nil : {
                    value.wrappedValue = max(rangeDouble.lowerBound, floor(proposed) + 1)
                }, onDecrement: proposed <= rangeDouble.lowerBound ? nil : {
                    value.wrappedValue = min(rangeDouble.upperBound, ceil(proposed) - 1)
                })
                .labelsHidden().accessibilityValue(RAM.text(proposed, digits: 2))
                .accessibilityIdentifier("gpuLimitStep")
            }
            HStack(spacing: 7) {
                Image(systemName: risk == .standard ? "info.circle" : "exclamationmark.triangle.fill")
                    .foregroundStyle(risk == .standard ? Color.secondary : color)
                Text(risk == .standard ? "Preview only until applied. Changes last until restart or restore." : risk.message)
                    .font(.callout).foregroundStyle(risk == .standard ? Color.secondary : color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Restore System Default…") { review = restore }
                    .disabled(restore == nil || monitor.paused).accessibilityIdentifier("restoreGPU")
                Spacer()
                if monitor.paused { Text("Resume monitoring to apply changes.").foregroundStyle(.secondary) }
                Button("Apply Limit…", systemImage: "lock") { review = apply }
                    .buttonStyle(.borderedProminent).disabled(apply == nil || monitor.paused)
                    .accessibilityIdentifier("applyGPU")
            }
        }
    }
}

private struct LimitReview: View {
    let change: LimitChange
    let paused: Bool
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(change.restoring ? "Restore System Default?" : "Change GPU Wired Memory Limit?", systemImage: "lock.shield")
                .font(.title2.bold())
            LabeledContent("Current", value: RAM.text(change.original.activeLimit, digits: 2))
            LabeledContent("Requested", value: change.restoring ? "System Default" : RAM.text(change.targetGiB))
            if !change.restoring {
                let risk = LimitRisk(total: change.original.total, proposed: change.targetGiB)
                LabeledContent("Remaining at full use", value: RAM.text(change.original.total - change.targetGiB))
                Text(risk.message).foregroundStyle(risk == .high ? Color.red : risk == .caution ? .orange : .primary)
            }
            Divider()
            Text("This affects every app on this Mac. Save your work and stop large model jobs before changing the limit. macOS requires administrator authorization. Powerline never reapplies a limit at startup.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(change.restoring ? "Authorize Restore" : "Authorize Change", action: confirm)
                    .buttonStyle(.borderedProminent).disabled(paused).accessibilityIdentifier("authorizeGPU")
            }
        }.fixedSize(horizontal: false, vertical: true).padding(24).frame(width: 440)
    }
}

private struct ModelEstimator: View {
    @Binding var inputs: ModelInputs
    let sample: MemorySample
    let preview: Int?
    @State private var advanced = false

    var body: some View {
        let budget = preview.map(Double.init) ?? sample.activeLimit
        let estimate = inputs.estimate
        Panel {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 7) {
                    Text("Local Model Estimate").font(.system(size: 16, weight: .semibold))
                    Explanation(label: "About model estimates", message: "Estimate for one full-attention sequence. Weights use the total parameter count, including inactive experts. Context cache includes a key and value per layer, KV head and token. Adjust the attention dimensions to match the model. Actual runtime workspace, metadata and cache formats vary. This estimate cannot guarantee that a model will load.")
                    Spacer()
                    if let estimate {
                        Text("≈ \(RAM.text(estimate.total))")
                            .font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
                            .accessibilityIdentifier("modelTotal")
                    }
                }
                HStack(spacing: 16) {
                    field("Parameters (billions)", text: $inputs.billions, id: "parameters")
                    bits("Weight precision", selection: $inputs.weightBits, choices: [2,3,4,5,6,8,16,32])
                    field("Context tokens", text: $inputs.tokens, id: "context")
                    bits("KV cache precision", selection: $inputs.cacheBits, choices: [4,8,16,32])
                }
                DisclosureGroup(isExpanded: $advanced) {
                    HStack(spacing: 12) {
                        field("Layers", text: $inputs.layers, id: "layers")
                        field("KV heads", text: $inputs.heads, id: "heads")
                        field("Head size", text: $inputs.dimension, id: "dimension")
                        field("Metadata (%)", text: $inputs.overhead, id: "overhead")
                        field("Workspace (GiB)", text: $inputs.workspace, id: "workspace")
                    }.padding(.vertical, 5)
                } label: {
                    HStack {
                        Text("Architecture & overhead")
                        if !advanced {
                            Text("\(inputs.layers) layers · \(inputs.heads) KV heads · \(inputs.dimension) per head · \(inputs.overhead)% + \(inputs.workspace) GiB")
                                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        }
                    }.font(.callout)
                }
                if let estimate {
                    Distribution(portions: [
                        Portion(name: "Weights", value: estimate.weights, color: .load),
                        Portion(name: "KV cache", value: estimate.cache, color: .input),
                        Portion(name: "Overhead", value: estimate.extra, color: .teal)
                    ], capacity: budget ?? sample.total)
                    HStack {
                        if let budget {
                            comparison(estimate.total, to: budget, label: preview != nil ? "preview" : "GPU budget")
                        }
                        Spacer()
                        if let available = sample.layout?.available {
                            comparison(estimate.total, to: available, label: "available RAM")
                        }
                    }.font(.callout)
                } else {
                    Text("Enter positive parameters, tokens and attention dimensions. Use 0–100% metadata and 0–4096 GiB workspace.")
                        .font(.callout).foregroundStyle(.orange).accessibilityIdentifier("invalidEstimate")
                }
            }
        }
    }

    private func comparison(_ size: Double, to capacity: Double, label: String) -> some View {
        let fits = size <= capacity
        return Label("\(RAM.text(abs(capacity - size))) \(fits ? "below" : "over") \(label)",
                     systemImage: fits ? "checkmark.circle" : "exclamationmark.triangle")
            .foregroundStyle(fits ? Color.secondary : .orange)
    }

    private func field(_ title: String, text: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).foregroundStyle(.secondary).font(.callout)
            TextField(title, text: text).labelsHidden().textFieldStyle(.roundedBorder)
                .monospacedDigit().accessibilityIdentifier(id)
        }.frame(maxWidth: .infinity)
    }

    private func bits(_ title: String, selection: Binding<Int>, choices: [Int]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).foregroundStyle(.secondary).font(.callout)
            Picker(title, selection: selection) {
                ForEach(choices, id: \.self) { n in Text("\(n)-bit").tag(n) }
            }.labelsHidden().frame(maxWidth: .infinity)
        }.frame(maxWidth: .infinity)
    }
}
