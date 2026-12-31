import SwiftUI

struct TopApps: View {
    let monitor: Monitor
    var compact = false
    var onOpen: (() -> Void)?
    var showEnergy = false
    var body: some View {
        let measured = monitor.report.apps.filter { $0.watts != nil }
        let rows = Array(measured.prefix(compact ? 3 : 5))
        VStack(spacing: compact ? 9 : 11) {
            SectionTitle("Top Apps by Power") { monitor.show(); onOpen?() }
            if showEnergy {
                let count = measured.count(where: \.significant)
                HStack(spacing: 4) {
                    Image(systemName: "bolt.fill").foregroundStyle(count > 0 ? Color.orange : Color.secondary)
                    Text("Using Significant Energy")
                    Spacer()
                    if rows.isEmpty {
                        Text(Format.missing)
                    } else {
                        Text("\(count) \(count == 1 ? "app" : "apps") ≥ \(Int(Usage.significantWatts)) W")
                            .monospacedDigit()
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
                .help("Powerline marks apps estimated to use at least one watt in the latest sample. Apple’s list can differ.")
            }
            if rows.isEmpty {
                Text(monitor.report.interval == nil ? "Sampling app power…" : "App energy counters unavailable")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            ForEach(rows) { row in
                Button {
                    monitor.show(row.id)
                    onOpen?()
                } label: {
                    HStack(spacing: 8) {
                        AppIcon(app: row.app, size: compact ? 21 : 26)
                        Text(row.app.name).lineLimit(1).truncationMode(.tail)
                        if showEnergy && row.significant {
                            Image(systemName: "bolt.fill").foregroundStyle(.orange).font(.caption)
                                .accessibilityLabel("Using significant energy")
                        }
                        Spacer(minLength: 0)
                        GeometryReader { proxy in
                            let ratio = (row.watts ?? 0) / max(rows.first?.watts ?? 1, 0.000001)
                            Capsule().fill(.primary.opacity(0.055))
                            Capsule().fill(Color.charge.gradient).frame(width: max(0, proxy.size.width * ratio))
                        }.frame(width: compact ? 55 : 78, height: 6).accessibilityHidden(true)
                        Text("≈" + row.powerText).monospacedDigit().fontWeight(.medium)
                            .lineLimit(1).minimumScaleFactor(0.86).frame(width: 78, alignment: .trailing)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(row.app.name) · Estimated process power · View usage")
            }
        }
    }
}

struct Overview: View {
    let monitor: Monitor
    @Environment(\.scenePhase) private var scene
    var body: some View {
        let data = Series(monitor.history.recent, key: \.system, limit: 180)
        VStack(spacing: 16) {
            Summary(p: monitor.power) { monitor.page = .battery }
            FlowPanel(p: monitor.power, paused: monitor.paused || scene != .active) {
                monitor.range = .quarter
                monitor.focusCooling = true
                monitor.page = .history
            }
            GPUOverview(monitor: monitor)
            HStack(alignment: .top, spacing: 16) {
                Panel {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle("Mac Power Draw") { monitor.range = .quarter; monitor.page = .history }
                        HStack(alignment: .firstTextBaseline) {
                            Text(Format.watts(monitor.power.system)).font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
                            Spacer()
                            Text("Last 15 min").font(.callout).foregroundStyle(.secondary)
                        }
                        Plot(data: data, color: .load, compact: true).frame(maxHeight: .infinity)
                    }
                }
                Panel { TopApps(monitor: monitor).frame(maxHeight: .infinity, alignment: .top) }
            }.frame(height: 258)
        }
    }
}

struct DetailPanel: View {
    let title: String
    let symbol: String
    let tint: Color
    let rows: [(String, String)]
    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 13) {
                Label { Text(title).font(.system(size: 16, weight: .semibold)) }
                    icon: { Image(systemName: symbol).foregroundStyle(tint).font(.title3) }
                Divider()
                ForEach(rows.indices, id: \.self) { i in
                    LabeledContent(rows[i].0) {
                        Text(rows[i].1).fontWeight(.medium).foregroundStyle(.primary).monospacedDigit().textSelection(.enabled)
                    }.accessibilityElement(children: .combine)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct BatteryView: View {
    let p: Power
    @AppStorage("fahrenheit") var fahrenheit = false
    var temperature: String {
        TemperatureScale(fahrenheit: fahrenheit).text(p.celsius)
    }
    private func value(_ v: Double?, _ unit: String) -> String {
        v.map { Format.number($0, 3) + " " + unit } ?? Format.missing
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Summary(p: p)
            Text(p.explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                GridRow {
                    DetailPanel(title: "Capacity", symbol: "battery.100percent", tint: .charge, rows: [
                        ("Remaining charge", Format.amount(p.remainingMAh)),
                        ("Full charge", Format.amount(p.fullMAh)),
                        ("Design capacity", Format.amount(p.designMAh)),
                        ("Maximum capacity", (p.capacityEstimated ? "≈" : "") + Format.percent(p.capacity)),
                        ("Cycle count", p.cycles?.formatted() ?? Format.missing)])
                    DetailPanel(title: "Battery Sensors", symbol: "waveform.path.ecg", tint: .orange, rows: [
                        ("Battery power", (p.estimates.contains("battery") ? "≈" : "") + Format.watts(p.battery)),
                        ("Voltage", value(p.voltage, "V")),
                        ("Current", value(p.current, "A")),
                        ("Temperature", temperature),
                        ("Sensor update", p.updated?.formatted(date: .omitted, time: .standard) ?? Format.missing)])
                }
                GridRow {
                    DetailPanel(title: "Power Adapter", symbol: "powerplug.fill", tint: .input, rows: [
                        ("Connection", p.external ? p.adapterName ?? "Connected" : "Unplugged"),
                        ("Connection limit", p.adapterRating.map { "\($0) W" } ?? Format.missing),
                        ("Negotiated voltage", value(p.adapterVoltage, "V")),
                        ("Current limit", value(p.adapterCurrent, "A")),
                        ("Input voltage", value(p.inputVoltage, "V")),
                        ("Input current", value(p.inputCurrent, "A")),
                        ("Input to Mac", (p.estimates.contains("input") ? "≈" : "") + Format.watts(p.input)),
                        ("Estimated wall draw", Format.watts(p.wall)),
                        ("Estimated loss", Format.watts(p.loss)),
                        ("Estimated efficiency", p.efficiency.map { Format.number($0) + "%" } ?? Format.missing)])
                    DetailPanel(title: "System & Pack", symbol: "laptopcomputer", tint: .load, rows: [
                        ("Mac model", p.profile.model ?? Format.missing),
                        ("Processor", p.profile.chip ?? Format.missing),
                        ("Power source", p.source ?? Format.missing),
                        ("System load", (p.estimates.contains("system") ? "≈" : "") + Format.watts(p.system)),
                        ("Low Power Mode", p.lowPower ? "On" : "Off"),
                        ("Thermal state", p.thermal),
                        ("Condition", p.condition ?? Format.missing),
                        ("Manufactured", p.profile.manufactured ?? Format.missing),
                        ("First use", p.profile.firstUse ?? Format.missing),
                        ("Firmware", p.profile.firmware ?? Format.missing)])
                }
            }
            Text("The connection limit can be lower than the charger’s nameplate wattage. Negative current and battery power indicate discharge. Raw charge values can differ from the percentage macOS displays. ≈ marks a calculated value. A dash means macOS supplied no reading.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
