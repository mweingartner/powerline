import Foundation

struct SessionInfo: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    var title: String
    let started: Date
    var chip: String
    let cpuGroups: [CPUGroup]
    let gpuCount: Int?
    let neuralCount: Int
    var length: Double?
    var count = 0
    var recovered = false
    var finalGenerations: [InferenceRun]?

    init(chip: String, started: Date = .now) {
        id = UUID()
        self.started = started
        title = "Session " + started.formatted(date: .abbreviated, time: .standard)
        self.chip = chip
        cpuGroups = ProcessorHardware.current.groups
        gpuCount = ProcessorHardware.current.gpuCount
        neuralCount = NeuralSensor.coreCount
    }

    static func clean(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
    }

    static func clock(_ time: Double) -> String {
        let sec = Int(max(0, time))
        return String(format: "%02d:%02d:%02d", sec / 3600, sec / 60 % 60, sec % 60)
    }
}

struct SessionFrame: Codable, Sendable {
    let elapsed: Double
    let reading: Reading
    let cores: [Double?]
    let cpu: Double?
    let neural: NeuralActivity
    let renderer: Double?
    let tiler: Double?
    let inventory: SessionInventory?
    var generations: [InferenceRun]?
    var rates: [RecordedRate]?
    var usesSMCPower: Bool?

    var peakFan: Double? { reading.fanRPM?.compactMap { $0 }.max().map(Double.init) }

    init(elapsed: Double, power: Power, frame: ProcessorFrame, inventory: SessionInventory? = nil) {
        self.inventory = inventory
        self.elapsed = elapsed
        reading = Reading(power, at: frame.date, newSegment: frame.newSegment)
        cores = frame.cores.map { $0?.busy }
        cpu = frame.cpu?.busy
        neural = frame.neural
        renderer = frame.gpu.renderer
        tiler = frame.gpu.tiler
    }
}

enum SessionMetric: Hashable, Identifiable, Sendable {
    case cpu, gpu, neural, memory, gpuMemory, watts, fans, charge
    case renderer, tiler, read, write, input, battery, cpuTemp, gpuTemp, batteryTemp, swap
    case core(Int), fan(Int)
    var id: Self { self }
    static let tracks: [Self] = [.cpu, .gpu, .neural, .memory, .gpuMemory, .watts, .fans, .charge]
    static let details: [Self] = [.renderer, .tiler, .read, .write, .input, .battery, .cpuTemp, .gpuTemp, .batteryTemp, .swap]

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .neural: "ANE traffic"
        case .memory: "Memory"
        case .gpuMemory: "GPU memory"
        case .watts: "Mac power"
        case .fans: "Fastest fan"
        case .charge: "Battery"
        case .renderer: "GPU renderer"
        case .tiler: "GPU tiler"
        case .read: "ANE reads"
        case .write: "ANE writes"
        case .input: "Input power"
        case .battery: "Battery power"
        case .cpuTemp: "CPU temperature"
        case .gpuTemp: "GPU temperature"
        case .batteryTemp: "Battery temperature"
        case .swap: "Swap"
        case .core(let i): "Core \(i + 1)"
        case .fan(let i): "Fan \(i + 1)"
        }
    }

    func value(_ f: SessionFrame) -> Double? {
        let r = f.reading
        switch self {
        case .cpu: return f.cpu
        case .gpu: return r.gpuUtilization
        case .neural: return f.neural.combined
        case .memory: return r.memory?.layout?.used
        case .gpuMemory: return r.gpu?.inUse.map { Double($0) / RAM.gib }
        case .watts: return r.system
        case .fans: return f.peakFan
        case .charge: return r.percent.map(Double.init)
        case .renderer: return f.renderer
        case .tiler: return f.tiler
        case .read: return f.neural.read
        case .write: return f.neural.write
        case .input: return r.input
        case .battery: return r.battery
        case .cpuTemp: return r.cpuCelsius
        case .gpuTemp: return r.gpuCelsius
        case .batteryTemp: return r.batteryCelsius
        case .swap: return r.memory?.swap
        case .core(let i): return f.cores.indices.contains(i) ? f.cores[i] : nil
        case .fan(let i):
            guard let fans = r.fanRPM, fans.indices.contains(i) else { return nil }
            return fans[i].map(Double.init)
        }
    }

    func text(_ number: Double?, fahrenheit: Bool) -> String {
        guard let n = number else { return Format.missing }
        switch self {
        case .watts, .battery, .input: return Format.watts(n)
        case .cpuTemp, .gpuTemp, .batteryTemp: return TemperatureScale(fahrenheit: fahrenheit).text(n)
        case .fans, .fan: return "\(Int(n)) rpm"
        case .memory, .gpuMemory, .swap: return RAM.text(n, digits: 2)
        case .charge, .core: return "\(Int(n.rounded()))%"
        default: return Format.number(n) + "%"
        }
    }
}

struct SessionStats: Sendable {
    struct Point: Sendable, Equatable {
        let value: Double
        let time: Double
    }
    struct Bounds: Sendable {
        var low: Point
        var high: Point
    }
    var ranges: [SessionMetric: Bounds] = [:]
    var usedWh: Double?
    var macWh: Double?
    var startCharge: Int?
    var endCharge: Int?
    var gaps = 0

    mutating func add(_ frame: SessionFrame, after last: SessionFrame?) {
        func observe(_ metric: SessionMetric) {
            guard let value = metric.value(frame) else { return }
            let point = Point(value: value, time: frame.elapsed)
            if let existing = ranges[metric] {
                if value < existing.low.value { ranges[metric]?.low = point }
                if value > existing.high.value { ranges[metric]?.high = point }
            } else { ranges[metric] = Bounds(low: point, high: point) }
        }
        for metric in SessionMetric.tracks { observe(metric) }
        for metric in SessionMetric.details { observe(metric) }
        for i in frame.cores.indices { observe(.core(i)) }
        if let fans = frame.reading.fanRPM { for i in fans.indices { observe(.fan(i)) } }
        if let charge = frame.reading.percent {
            if startCharge == nil { startCharge = charge }
            endCharge = charge
        }
        guard let last else { return }
        let dt = frame.elapsed - last.elapsed
        guard !frame.reading.newSegment, dt > 0, dt <= 4 else { gaps += 1; return }
        if let a = last.reading.system, let b = frame.reading.system {
            macWh = (macWh ?? 0) + (a + b) * dt / 7200
        }
        // Integrate just the discharging part, splitting at a sign change.
        if let a = last.reading.battery, let b = frame.reading.battery {
            let loss = max(0, -a) + max(0, -b)
            let fraction = a * b < 0 ? loss / (abs(a) + abs(b)) : 1
            usedWh = (usedWh ?? 0) + loss * dt * fraction / 7200
        }
    }

    static func energy(_ amount: Double?) -> String {
        guard let amount else { return Format.missing }
        if amount > 0, amount < 0.01 { return Format.number(amount * 1000, 1) + " mWh" }
        return Format.number(amount, 2) + " Wh"
    }
}

struct Recording: Sendable {
    var info: SessionInfo
    private(set) var frames: [SessionFrame] = []
    private(set) var stats = SessionStats()
    var length: Double { max(info.length ?? 0, frames.last?.elapsed ?? 0) }

    init(info: SessionInfo) { self.info = info }

    mutating func append(_ frame: SessionFrame) {
        stats.add(frame, after: frames.last)
        frames.append(frame)
    }

    // Retain only the visible minute while recording. Stats still span the
    // entire take, and the file holds every sample for subsequent playback.
    mutating func preview(_ frame: SessionFrame) {
        append(frame)
        info.count += 1
        if let first = frames.first, frame.elapsed - first.elapsed > 62 {
            frames = Array(frames.suffix(from: index(at: frame.elapsed - 60)))
        }
    }

    // Hold each measurement until the next observation, as in the movie.
    func index(at time: Double) -> Int {
        var low = 0, high = frames.count
        while low < high {
            let mid = (low + high) / 2
            if frames[mid].elapsed <= time { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }
}
