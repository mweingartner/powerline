import SwiftUI

struct EnergyModeChooser: View {
    let monitor: Monitor
    @State private var setting: EnergySetting?
    @State private var issue: String?
    @State private var changing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Energy Mode").font(.headline)
                Spacer()
                if let setting {
                    Text(setting.mode.title).font(.callout).foregroundStyle(.secondary)
                        .accessibilityIdentifier("currentEnergyMode")
                }
            }
            if let setting {
                HStack(spacing: 6) {
                    ForEach(setting.choices, id: \.rawValue) { choice in
                        let selected = choice == setting.mode
                        Button {
                            guard !selected else { return }
                            change(setting, to: choice)
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: choice.symbol).font(.system(size: 16, weight: .medium))
                                Text(choice.title).font(.callout.weight(.medium)).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 9)
                            .foregroundStyle(selected ? Color.white : .primary)
                            .background(selected ? Color.accentColor : Color.primary.opacity(0.065),
                                        in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(choice.title)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("energyMode-\(choice.rawValue)")
                            .help(selected ? "Current mode for \(setting.source.title)" :
                                    "Change Energy Mode for \(setting.source.title). Requires administrator approval.")
                    }
                }.disabled(changing)
            } else {
                Text("See Battery Settings for available energy modes.").font(.callout).foregroundStyle(.secondary)
            }
            if let issue {
                Text(issue).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            issue = nil
            while !Task.isCancelled {
                let value = await Task.detached(priority: .userInitiated) { EnergySetting.read() }.value
                guard !Task.isCancelled else { return }
                if !changing { setting = value }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func change(_ original: EnergySetting, to target: EnergyMode) {
        issue = nil
        changing = true
        defer { changing = false }
        do {
            setting = try original.change(to: target)
            if !monitor.paused { monitor.refresh(manual: true) }
        } catch {
            issue = error.localizedDescription
            setting = EnergySetting.read()
        }
    }
}
