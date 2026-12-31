import SwiftUI

extension Color {
    static func fan(_ id: Int) -> Color {
        let colors: [Color] = [.teal, .purple, .blue, .pink, .green, .indigo, .brown, .mint]
        return colors[id % colors.count]
    }
}

// Rotate one small vector layer on the compositor. Only change its animation
// when RPM changes appreciably, keeping its position through speed changes.
private struct Rotor: NSViewRepresentable {
    let duration: Double?
    let tint: Color

    final class RotorView: NSView {
        private let blades = CAShapeLayer()
        private var duration: Double?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            let shape = CGMutablePath()
            let blade = CGMutablePath()
            blade.move(to: CGPoint(x: -1, y: 3))
            blade.addCurve(to: CGPoint(x: 3, y: 11), control1: CGPoint(x: -2, y: 6), control2: CGPoint(x: 0, y: 11))
            blade.addQuadCurve(to: CGPoint(x: 7.6, y: 7.6), control: CGPoint(x: 6.1, y: 10.6))
            blade.addCurve(to: CGPoint(x: 1.5, y: 2.6), control1: CGPoint(x: 8.4, y: 6.3), control2: CGPoint(x: 2.9, y: 6.7))
            blade.closeSubpath()
            for i in 0..<7 {
                shape.addPath(blade, transform: CGAffineTransform(translationX: 12, y: 12)
                    .rotated(by: CGFloat(i) * 2 * .pi / 7))
            }
            shape.addEllipse(in: CGRect(x: 9.7, y: 9.7, width: 4.6, height: 4.6))
            blades.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
            blades.position = CGPoint(x: 12, y: 12)
            blades.path = shape
            layer?.addSublayer(blades)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(tint: CGColor, turn: Double?) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            blades.fillColor = tint
            guard duration != turn else { return }
            if let duration, let turn, abs(duration - turn) < 0.02 * duration { return }
            duration = turn
            let rotation = "transform.rotation.z"
            let angle = blades.presentation()?.value(forKeyPath: rotation) as? Double ?? 0
            blades.removeAnimation(forKey: "spin")
            blades.setValue(angle, forKeyPath: rotation)
            guard let turn else { return }
            let spin = CABasicAnimation(keyPath: rotation)
            spin.fromValue = angle
            spin.toValue = angle - 2 * Double.pi
            spin.duration = turn
            spin.repeatCount = .infinity
            spin.timingFunction = CAMediaTimingFunction(name: .linear)
            blades.add(spin, forKey: "spin")
        }
    }

    func makeNSView(context: Context) -> RotorView { RotorView(frame: .zero) }
    func updateNSView(_ view: RotorView, context: Context) {
        view.update(tint: tint.resolve(in: context.environment).cgColor, turn: duration)
    }
}

struct CoolingRow: View {
    let power: Power
    let paused: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("fahrenheit") private var fahrenheit = false
    @AppStorage("animateFans") private var animateFans = true

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).monospacedDigit().font(.system(size: 15, weight: .semibold, design: .rounded))
        }
    }

    private func gauge(_ fan: Fan) -> some View {
        let color = Color.fan(fan.id)
        let motion = animateFans && !reduceMotion && !paused && !power.lowPower
        return HStack(spacing: 9) {
            ZStack {
                Circle().fill(color.opacity(0.09))
                Circle().stroke(color.opacity(0.18), lineWidth: 2.5)
                if let fraction = fan.fraction {
                    Circle().trim(from: 0, to: fraction)
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Rotor(duration: motion ? fan.secondsPerTurn : nil, tint: (fan.rpm ?? 0) > 0 ? color : .secondary)
                    .frame(width: 24, height: 24).allowsHitTesting(false)
            }.frame(width: 34, height: 34).accessibilityHidden(true)
            metric(fan.title, Fan.text(fan.rpm))
        }
    }

    var body: some View {
        let scale = TemperatureScale(fahrenheit: fahrenheit)
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "thermometer.medium").font(.title2).foregroundStyle(.orange)
                    .frame(width: 36, height: 36).background(.orange.opacity(0.12), in: .circle)
                    .accessibilityHidden(true)
                ForEach(TemperatureSensor.allCases) { sensor in
                    metric(sensor.rawValue, scale.text(sensor.current(power)))
                    Spacer(minLength: 3)
                }
                Divider().frame(height: 32)
                Spacer(minLength: 3)
                if let fans = power.fans, !fans.isEmpty {
                    ForEach(fans.prefix(2)) { fan in
                        gauge(fan)
                        Spacer(minLength: 3)
                    }
                    if fans.count > 2 { Text("+\(fans.count - 2)").foregroundStyle(.secondary) }
                } else {
                    Label(power.fans == nil ? "Fan speed unavailable" : "Fanless Mac", systemImage: "fanblades")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 3)
                }
                Image(systemName: "chevron.right").font(.body.bold()).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("temperatureHistory")
        .accessibilityHint("Compare temperature and fan speed in History")
        .help(help)
    }

    private var help: String {
        let limits = (power.fans ?? []).compactMap { fan in
            fan.maximumRPM.map { "\(fan.title) maximum \(Fan.text($0))" }
        }
        let details = limits.isEmpty ? "" : "\nRings show speed relative to maximum. " + limits.joined(separator: " · ")
        return "Hottest CPU and GPU sensors and battery pack. Thermal state is \(power.thermal.lowercased()).\(details)\nClick for temperature and fan history."
    }
}
