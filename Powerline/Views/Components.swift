import SwiftUI

extension Color {
    static let charge = Color(red: 0.02, green: 0.73, blue: 0.52)
    static let load = Color(red: 0.17, green: 0.53, blue: 1)
    static let input = Color(red: 0.55, green: 0.38, blue: 0.96)
}

struct Panel<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var inset: CGFloat = 20
    @ViewBuilder let content: Content
    var body: some View {
        content
            .padding(inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(scheme == .dark ? Color(white: 0.165) : .white, in: .rect(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(contrast == .increased ? 0.35 : 0.07)))
            .shadow(color: .black.opacity(scheme == .dark ? 0.09 : 0.035), radius: 5, y: 2)
    }
}

struct SectionTitle: View {
    let title: String
    var action: (() -> Void)?
    init(_ title: String, action: (() -> Void)? = nil) {
        self.title = title
        self.action = action
    }
    var body: some View {
        HStack {
            Text(title).font(.system(size: 16, weight: .semibold))
            Spacer()
            if let action {
                Button(action: action) { Image(systemName: "chevron.right").font(.body.bold()).foregroundStyle(.secondary).frame(width: 24, height: 22) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show \(title)")
                    .help("Show \(title)")
            }
        }
    }
}

struct Metric: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).foregroundStyle(.secondary).font(.callout)
            Text(value).font(.system(size: 17, weight: .medium)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .lineLimit(1).minimumScaleFactor(0.77)
        .accessibilityElement(children: .combine)
    }
}

extension Power {
    var batterySymbol: String {
        if state == .charging { return "battery.100percent.bolt" }
        guard let percent else { return "battery.0percent" }
        switch percent {
        case 88...: return "battery.100percent"
        case 63...: return "battery.75percent"
        case 38...: return "battery.50percent"
        case 8...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
}

struct ChargeDial: View {
    let p: Power
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body: some View {
        let fraction = Double(p.percent ?? 0) / 100
        let low = (p.percent ?? 100) <= 20 && p.suppliesLoad
        let colors: [Color] = low ? [.orange, .yellow] : [.teal, .charge, Color(red: 0.42, green: 0.86, blue: 0.34)]
        ZStack {
            Circle().stroke(.primary.opacity(0.075), lineWidth: 12)
            Circle().trim(from: 0, to: fraction)
                .stroke(AngularGradient(colors: colors, center: .center), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: fraction)
            if fraction > 0.02 {
                Circle().fill(.white).frame(width: 5, height: 5)
                    .frame(maxHeight: .infinity, alignment: .top).padding(.vertical, -2.5)
                    .rotationEffect(.degrees(fraction * 360))
            }
            VStack(spacing: 3) {
                Image(systemName: p.batterySymbol)
                    .font(.system(size: 17, weight: .medium)).foregroundStyle(low ? Color.orange : .charge)
                Text(Format.percent(p.percent)).font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit().minimumScaleFactor(0.8).lineLimit(1)
            }.padding(10)
        }
        .frame(width: 122, height: 122).padding(7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery level")
        .accessibilityValue(Format.percent(p.percent))
    }
}

struct Summary: View {
    let p: Power
    var action: (() -> Void)?
    var body: some View {
        Panel {
            HStack(spacing: 28) {
                ChargeDial(p: p)
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.state.rawValue).font(.system(size: 24, weight: .semibold))
                            Text(p.timeLabel).foregroundStyle(.secondary).font(.system(size: 14)).monospacedDigit()
                        }
                        Spacer()
                        if let action {
                            Button("Battery Details", systemImage: "chevron.right", action: action)
                                .labelStyle(.titleOnly).buttonStyle(.bordered).controlSize(.regular)
                                .accessibilityIdentifier("batteryDetails")
                        }
                    }
                    Divider()
                    HStack(spacing: 8) {
                        Metric(title: "Max capacity", value: (p.capacityEstimated ? "≈" : "") + Format.percent(p.capacity))
                        Metric(title: "Cycle count", value: p.cycles?.formatted() ?? Format.missing)
                        Metric(title: "Condition", value: p.condition ?? Format.missing)
                        Metric(title: p.external ? "Adapter limit" : "Adapter", value: p.external ? p.adapterRating.map { "\($0) W" } ?? "Connected" : "Unplugged")
                    }
                }
            }.padding(.horizontal, 5)
        }
    }
}

struct FlowNode: View {
    let icon: String
    let label: String
    let value: String
    let color: Color
    var compact: Bool
    var body: some View {
        HStack(spacing: compact ? 6 : 12) {
            Image(systemName: icon)
                .font(.system(size: compact ? 15 : 23, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: compact ? 30 : 48, height: compact ? 30 : 48)
                .background(color.opacity(0.13), in: .rect(cornerRadius: compact ? 9 : 14))
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(compact ? .caption : .callout).foregroundStyle(.secondary)
                Text(value).font(.system(size: compact ? 13 : 21, weight: .semibold, design: .rounded)).monospacedDigit()
            }.lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(width: compact ? 110 : 176, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct Route: Shape {
    var start: CGFloat
    var end: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .init(x: 0, y: rect.height * start))
        path.addCurve(to: .init(x: rect.width, y: rect.height * end),
                      control1: .init(x: rect.width * 0.54, y: rect.height * start),
                      control2: .init(x: rect.width * 0.46, y: rect.height * end))
        return path
    }
}

// Let the compositor move the dots without rebuilding the SwiftUI view every frame.
private struct CurrentDots: NSViewRepresentable {
    let route: Route

    final class TrackView: NSView {
        let dots = CAShapeLayer()
        var route = Route(start: 0, end: 0)
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            dots.fillColor = nil
            dots.lineWidth = 2.5
            dots.lineDashPattern = [3, 29]
            dots.lineCap = .round
            dots.strokeColor = NSColor.white.withAlphaComponent(0.94).cgColor
            layer?.addSublayer(dots)
            let motion = CABasicAnimation(keyPath: "lineDashPhase")
            motion.fromValue = 0
            motion.toValue = -32
            motion.duration = 2
            motion.repeatCount = .infinity
            dots.add(motion, forKey: "flow")
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dots.frame = bounds
            dots.path = route.path(in: bounds).cgPath
            CATransaction.commit()
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> TrackView { TrackView(frame: .zero) }
    func updateNSView(_ view: TrackView, context: Context) {
        if view.route.start != route.start || view.route.end != route.end {
            view.route = route
            view.needsLayout = true
        }
    }
}

struct PowerFlow: View {
    let p: Power
    var compact = false
    var paused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("animate") private var animate = true

    private var pack: FlowNode {
        FlowNode(icon: p.batterySymbol,
                 label: "Battery", value: value(p.battery.map(abs), "battery"), color: .charge, compact: compact)
    }
    private var mac: FlowNode {
        FlowNode(icon: "laptopcomputer", label: "This Mac", value: value(p.system, "system"), color: .load, compact: compact)
    }
    private var plug: FlowNode {
        FlowNode(icon: "powerplug.fill", label: "Adapter", value: p.external ? value(p.input, "input") : "Unplugged",
                 color: p.external ? .input : .secondary, compact: compact)
    }
    private func value(_ watts: Double?, _ key: String) -> String {
        (p.estimates.contains(key) ? "≈" : "") + Format.watts(watts)
    }
    private var height: CGFloat { compact ? 82 : 112 }
    var body: some View {
        let exporting = p.suppliesLoad
        HStack(spacing: compact ? 5 : 14) {
            if exporting {
                VStack(spacing: 0) { plug.frame(maxHeight: .infinity); pack.frame(maxHeight: .infinity) }
            } else { plug }
            ZStack {
                track(Route(start: exporting ? 0.25 : 0.5, end: exporting ? 0.5 : 0.25),
                      from: .input, to: exporting ? .load : .charge,
                      active: exporting ? p.external : p.state == .charging)
                track(Route(start: exporting ? 0.75 : 0.5, end: exporting ? 0.5 : 0.75),
                      from: exporting ? .charge : .input, to: .load,
                      active: exporting || p.external)
            }
            .accessibilityHidden(true)
            if exporting { mac }
            else { VStack(spacing: 0) { pack.frame(maxHeight: .infinity); mac.frame(maxHeight: .infinity) } }
        }
        .frame(height: height)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Power flow. \(p.explanation)")
    }

    @ViewBuilder private func track(_ route: Route, from: Color, to: Color, active: Bool) -> some View {
        let gradient = LinearGradient(colors: [from, to], startPoint: .leading, endPoint: .trailing)
        if active {
            route.stroke(gradient.opacity(0.12), style: StrokeStyle(lineWidth: compact ? 5 : 11, lineCap: .round))
            route.stroke(gradient, style: StrokeStyle(lineWidth: compact ? 2.5 : 4, lineCap: .round))
            if !compact && !reduceMotion && animate && !paused && !p.lowPower {
                CurrentDots(route: route).allowsHitTesting(false)
            }
            Image(systemName: "chevron.right").font(.system(size: compact ? 9 : 13, weight: .black))
                .foregroundStyle(to).padding(.trailing, -2)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .offset(y: height * (route.end - 0.5))
        } else {
            route.stroke(.secondary.opacity(0.28), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [4, 6]))
        }
    }
}

struct FlowPanel: View {
    let p: Power
    let paused: Bool
    var showTemperatures: (() -> Void)?
    @State private var info = false
    var body: some View {
        Panel {
            VStack(spacing: 4) {
                HStack(spacing: 7) {
                    Text("Power Flow").font(.system(size: 16, weight: .semibold))
                    Button("About power flow", systemImage: "info.circle") { info.toggle() }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        .popover(isPresented: $info) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(p.explanation)
                                Text("Arrows show direction. Dashed lines indicate an inactive route. The adapter limit is the wattage macOS reports for this connection. Actual input changes with demand.")
                                Text("≈ indicates a calculation from other sensors. Samples can differ in timing and include conversion losses. A dash means no reading.")
                            }.frame(width: 275).padding()
                        }
                    Spacer()
                    if let date = p.updated {
                        Text("Sensor at \(date.formatted(date: .omitted, time: .standard))  ·")
                            .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                            .help("The battery controller updates on its own schedule. Powerline shows the latest reading available.")
                    }
                    Text(p.external ? "External power" : p.source == "Battery Power" ? "Battery power" : p.source ?? "Unknown source")
                        .font(.callout).foregroundStyle(.secondary)
                }
                PowerFlow(p: p, paused: paused).padding(.horizontal, 5)
                if let showTemperatures {
                    Divider().padding(.vertical, 5)
                    CoolingRow(power: p, paused: paused, action: showTemperatures)
                }
            }
        }
    }
}

struct AppIcon: View {
    let app: AppIdentity
    var size: CGFloat = 26
    private static let cache = NSCache<NSString, NSImage>()
    private func icon(_ path: String) -> NSImage {
        if let icon = Self.cache.object(forKey: path as NSString) { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        Self.cache.countLimit = 256
        Self.cache.setObject(icon, forKey: path as NSString)
        return icon
    }
    var body: some View {
        Group {
            if let path = app.path { Image(nsImage: icon(path)).resizable() }
            else { Image(systemName: "gearshape.2.fill").resizable().scaledToFit().foregroundStyle(.secondary).padding(2) }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
