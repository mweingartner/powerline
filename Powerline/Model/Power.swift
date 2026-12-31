import Foundation

enum ChargeState: String, Sendable {
    case charging = "Charging"
    case full = "Fully charged"
    case idle = "Not charging"
    case supplement = "Battery assisting adapter"
    case discharging = "Discharging"
    case absent = "No internal battery"
    case unknown = "Status unavailable"
}

struct Profile: Sendable {
    var health: String?
    var maximum: Int?
    var cycles: Int?
    var firstUse: String?
    var manufactured: String?
    var firmware: String?
    var model: String?
    var chip: String?
}

struct Power: Sendable {
    var state: ChargeState = .unknown
    var percent: Int?
    var minutes: Int?
    var external = false
    var source: String?
    var capacity: Int?
    var capacityEstimated = false
    var condition: String?
    var cycles: Int?
    var remainingMAh: Int?
    var fullMAh: Int?
    var designMAh: Int?
    var voltage: Double?
    var current: Double?
    var celsius: Double?  // Battery pack
    var cpuCelsius: Double?
    var gpuCelsius: Double?
    var gpuUtilization: Double?
    var memory: MemorySample?
    var gpu: GPUMemory?
    var fans: [Fan]?  // nil when unavailable, empty on a confirmed fanless Mac
    var adapterRating: Int?
    var adapterName: String?
    var adapterVoltage: Double?
    var adapterCurrent: Double?
    var inputVoltage: Double?
    var inputCurrent: Double?
    var input: Double?
    var wall: Double?
    var loss: Double?
    var battery: Double?  // Signed watts. Positive flows into the pack.
    var system: Double?
    var estimates = Set<String>()
    var lowPower = false
    var thermal = "Unknown"
    var updated: Date?
    var profile = Profile()

    var efficiency: Double? {
        guard let input, let wall, wall > 0 else { return nil }
        return input / wall * 100
    }
    var suppliesLoad: Bool { state == .discharging || state == .supplement }
    var activeBattery: Bool { suppliesLoad || state == .charging }
    var menuPowerSource: String {
        if state == .supplement { return "Power Adapter + Battery" }
        if let source, let supply = EnergySetting.Source(rawValue: source) { return supply.title }
        if let source { return source }
        if external { return "Power Adapter" }
        return state == .discharging ? "Battery" : Format.missing
    }
    var timeLabel: String {
        if let minutes {
            return Format.duration(minutes) + (state == .charging ? " until full" : " remaining")
        }
        switch state {
        case .charging, .discharging: return "Time estimate unavailable"
        case .full: return external ? "Running on external power" : "Battery is full"
        case .idle: return "Connected to external power"
        case .supplement: return "Using both power sources"
        default: return source ?? "Power source unavailable"
        }
    }
    var explanation: String {
        switch state {
        case .discharging: "The battery is supplying this Mac. Remaining time is a macOS estimate that changes with your workload."
        case .charging: "The adapter powers this Mac and charges the battery. The charging rate can slow as the battery fills."
        case .idle: "External power is connected. Charging can pause because of charge limits, temperature, or available input power. macOS hasn’t specified a cause."
        case .supplement: "External power is connected, but the battery is also supplying power to this Mac."
        case .full: "macOS reports a full charge. The adapter can power this Mac without adding charge."
        case .absent: "macOS did not report an internal battery. App usage can still be monitored."
        case .unknown: "Waiting for macOS power source information."
        }
    }
}

enum Format {
    static let missing = "—"
    static func duration(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h" + (minutes % 60 == 0 ? "" : " \(minutes % 60)m")
    }
    static func number(_ value: Double, _ digits: Int = 1) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }
    static func watts(_ value: Double?) -> String {
        guard let value else { return missing }
        if value == 0 { return "0 W" }
        if abs(value) < 0.0001 { return "<0.1 mW" }
        if abs(value) < 1 { return number(value * 1_000, abs(value) < 0.01 ? 1 : 0) + " mW" }
        return number(value, abs(value) < 10 ? 2 : 1) + " W"
    }
    static func percent(_ value: Int?) -> String { value.map { "\($0)%" } ?? missing }
    static func amount(_ value: Int?) -> String { value.map { $0.formatted() + " mAh" } ?? missing }
}

typealias Properties = [String: Any]
extension Dictionary where Key == String, Value == Any {
    func int(_ key: String) -> Int? { (self[key] as? NSNumber)?.intValue }
    func flag(_ key: String) -> Bool? { (self[key] as? NSNumber)?.boolValue }
    func dict(_ key: String) -> Properties { self[key] as? Properties ?? [:] }
    func positive(_ key: String) -> Int? { int(key).flatMap { $0 > 0 ? $0 : nil } }
    func signed(_ key: String) -> Int? {
        // Some drivers store negative milliwatts and milliamps as unsigned integers.
        guard let v = int(key) else { return nil }
        if (2_147_483_648...4_294_967_295).contains(v) { return Int(Int32(truncatingIfNeeded: v)) }
        return v
    }
    func milli(_ key: String, range: ClosedRange<Int> = 0...500_000) -> Double? {
        guard let v = signed(key), range.contains(v) else { return nil }
        return Double(v) / 1_000
    }
}

enum PowerDecoder {
    static func decode(source: Properties, registry r: Properties, adapter: Properties,
                       provider: String?, profile: Profile, secondsLeft: Double? = nil) -> Power {
        let data = r.dict("BatteryData")
        let t = r.dict("PowerTelemetryData")
        let a = r.dict("AdapterDetails").merging(adapter) { _, new in new }
        var p = Power()
        p.profile = profile
        p.source = provider ?? source["Power Source State"] as? String
        let charging = r.flag("IsCharging") ?? source.flag("Is Charging") ?? false
        p.external = charging || (r.flag("ExternalConnected") ?? (p.source == "AC Power" || !adapter.isEmpty))
        if p.source == nil {
            if p.external { p.source = "AC Power" }
            else if r.flag("ExternalConnected") == false { p.source = "Battery Power" }
        }
        if p.external {
            p.adapterName = a["Name"] as? String ?? a["Description"] as? String
            p.adapterRating = a.positive("Watts")
            p.adapterVoltage = a.milli("AdapterVoltage", range: 1...60_000) ?? a.milli("Voltage", range: 1...60_000)
            p.adapterCurrent = a.milli("Current", range: 1...20_000)
            p.input = t.milli("SystemPowerIn", range: (charging ? 1 : 0)...500_000)
            p.inputVoltage = t.milli("SystemVoltageIn", range: 1...60_000)
            p.inputCurrent = t.milli("SystemCurrentIn", range: 0...20_000)
            if p.input == nil, let v = p.inputVoltage, let i = p.inputCurrent, i > 0, v * i <= 500 {
                p.input = v * i
                p.estimates.insert("input")
            }
        }
        p.system = t.milli("SystemLoad", range: 1...500_000)
        guard (source.flag("Is Present") ?? r.flag("BatteryInstalled") ?? (!source.isEmpty || !r.isEmpty)) else {
            p.state = source.isEmpty && r.isEmpty && provider == nil ? .unknown : .absent
            return p
        }

        let current = source.int("Current Capacity") ?? r.int("CurrentCapacity")
        let maxCharge = source.positive("Max Capacity") ?? r.positive("MaxCapacity") ?? 100
        if let current, (0...maxCharge).contains(current) {
            p.percent = Int((100.0 * Double(current) / Double(maxCharge)).rounded())
        }
        p.cycles = r.int("CycleCount") ?? data.int("CycleCount") ?? profile.cycles
        p.remainingMAh = r.int("AppleRawCurrentCapacity") ?? data.int("RemainingCapacity") ?? data.int("AppleRawCurrentCapacity")
        p.fullMAh = r.positive("AppleRawMaxCapacity") ?? data.positive("FullChargeCapacity") ?? data.positive("AppleRawMaxCapacity") ?? r.positive("NominalChargeCapacity")
        p.designMAh = r.positive("DesignCapacity") ?? data.positive("DesignCapacity") ?? source.positive("DesignCapacity")
        p.capacity = profile.maximum ?? data.positive("MaximumCapacityPercent") ?? r.positive("MaximumCapacityPercent")
        if p.capacity == nil, let full = p.fullMAh, let design = p.designMAh {
            p.capacity = Int(min(100, (100 * Double(full) / Double(design)).rounded()))
            p.capacityEstimated = true
        }
        let health = source["BatteryHealthCondition"] as? String ?? profile.health ?? source["BatteryHealth"] as? String
        p.condition = health == "Good" ? "Normal" : health
        p.voltage = r.milli("Voltage", range: 1...60_000) ?? source.milli("Voltage", range: 1...60_000)
        p.current = r.milli("InstantAmperage", range: -50_000...50_000) ?? r.milli("Amperage", range: -50_000...50_000)
        if p.current == nil, let value = source.milli("Current", range: -50_000...50_000), value != 0 { p.current = value }
        if let raw = r.signed("Temperature"), (1...9_999).contains(raw) { p.celsius = Double(raw) / 100 }
        else if let c = source.int("Temperature"), (-30...100).contains(c) { p.celsius = Double(c) }

        let full = r.flag("FullyCharged") ?? source.flag("Is Charged") ?? false
        let measured = t.milli("BatteryPower", range: -500_000...500_000) ?? data.milli("BatteryPower", range: -500_000...500_000)
        let product = p.voltage.flatMap { v in p.current.map { v * $0 } }
        p.battery = measured
        if measured == nil || (measured == 0 && abs(product ?? 0) > 0.1) {
            p.battery = product
            if product != nil { p.estimates.insert("battery") }
        }
        if p.battery == nil, let load = p.system {
            if !p.external && p.source == "Battery Power" {
                p.battery = -load
            } else if charging, let input = p.input, input > load {
                p.battery = input - load
            }
            if p.battery != nil { p.estimates.insert("battery") }
        }
        if charging {
            p.state = .charging
        } else if p.external {
            if (p.battery ?? 0) < -0.25 { p.state = .supplement }
            else { p.state = full ? .full : .idle }
        } else if p.source == "Battery Power" || r.flag("ExternalConnected") == false {
            p.state = .discharging
        } else if full { p.state = .full }

        if let b = p.battery, p.activeBattery {
            // Use state for direction when firmware reports an unsigned magnitude.
            p.battery = p.suppliesLoad ? -abs(b) : abs(b)
        }
        if p.system == nil, let b = p.battery, (p.input != nil || !p.external) {
            let load = (p.input ?? 0) - b
            if load > 0 { p.system = load; p.estimates.insert("system") }
        }
        if p.external, p.input == nil, let load = p.system, let b = p.battery, load + b > 0 {
            p.input = load + b
            p.estimates.insert("input")
        }
        // The controller's wall and system fields are energies for a common
        // interval. Their ratio is dimensionless, even if the interval changes.
        if let input = p.input, input > 0, let systemEnergy = t.positive("SystemEnergyConsumed"),
           let wallEnergy = t.positive("WallEnergyEstimate"), wallEnergy >= systemEnergy {
            let ratio = Double(wallEnergy) / Double(systemEnergy)
            let delta = wallEnergy - systemEnergy
            let coherent = t.int("AdapterEfficiencyLoss").map {
                abs(Double(delta) - Double($0)) <= max(2, Double(wallEnergy) * 0.005)
            } ?? true
            if coherent, ratio <= 1.6, input * ratio <= 500 {
                p.wall = input * ratio
                p.loss = input * (ratio - 1)
                p.estimates.formUnion(["wall", "loss"])
            }
        }
        func valid(_ minutes: Int?) -> Int? { minutes.flatMap { (1...10_080).contains($0) ? $0 : nil } }
        if p.state == .charging {
            p.minutes = valid(source.int("Time to Full Charge")) ?? valid(r.int("AvgTimeToFull"))
        } else if p.state == .discharging {
            if let secondsLeft, secondsLeft > 0, secondsLeft <= 604_800 {
                p.minutes = max(1, Int(secondsLeft / 60))
            } else { p.minutes = valid(source.int("Time to Empty")) ?? valid(r.int("AvgTimeToEmpty")) }
        }
        if let timestamp = r.positive("UpdateTime") { p.updated = Date(timeIntervalSince1970: Double(timestamp)) }
        return p
    }
}
