import Foundation

struct Reading: Codable, Identifiable, Equatable, Sendable {
    let date: Date
    let percent: Int?
    let state: String
    let system: Double?
    let input: Double?
    let battery: Double?
    let voltage: Double?
    let current: Double?
    let adapterLimit: Int?
    let inputVoltage: Double?
    let inputCurrent: Double?
    let wall: Double?
    let loss: Double?
    let sensorDate: Date?
    let cpuCelsius: Double?
    let gpuCelsius: Double?
    let gpuUtilization: Double?
    let batteryCelsius: Double?
    let memory: MemorySample?
    let gpu: GPUMemory?
    let fanRPM: [Int?]?
    let cycles: Int?
    let capacity: Int?
    let estimates: [String]
    let newSegment: Bool
    var id: Date { date }

    init(_ p: Power, at date: Date, newSegment: Bool = false) {
        self.date = date
        self.newSegment = newSegment
        percent = p.percent
        state = p.state.rawValue
        system = p.system
        input = p.input
        battery = p.battery
        voltage = p.voltage
        current = p.current
        adapterLimit = p.adapterRating
        inputVoltage = p.inputVoltage
        inputCurrent = p.inputCurrent
        wall = p.wall
        loss = p.loss
        sensorDate = p.updated
        cpuCelsius = p.cpuCelsius
        gpuCelsius = p.gpuCelsius
        gpuUtilization = p.gpuUtilization
        batteryCelsius = p.celsius
        memory = p.memory
        gpu = p.gpu
        fanRPM = p.fans?.map(\.rpm)
        cycles = p.cycles
        capacity = p.capacity
        estimates = p.estimates.sorted() + (p.capacityEstimated ? ["capacity"] : [])
    }
}

enum TimeRange: Int, CaseIterable {
    case quarter = 900, hour = 3600, day = 86400, week = 604800
    var title: String {
        switch self {
        case .quarter: "15 min"
        case .hour: "1 hour"
        case .day: "24 hours"
        case .week: "7 days"
        }
    }
}

struct Series: Sendable {
    struct Point: Identifiable, Sendable {
        let date: Date
        let value: Double
        let segment: Int
        var id: Date { date }
    }
    let points: [Point]
    let minValue: Double?
    let maxValue: Double?
    let wattHours: Double?
    let mean: Double?

    init(_ samples: [Reading], key: KeyPath<Reading, Double?>, limit: Int = 500) {
        self.init(samples, limit: limit) { $0[keyPath: key] }
    }

    init(_ samples: [Reading], limit: Int, value: (Reading) -> Double?) {
        var values = [Point]()
        var segment = 0
        var integral = 0.0, duration = 0.0
        var last: Point?
        for sample in samples {
            guard let v = value(sample) else { last = nil; continue }
            if let prev = last, !sample.newSegment, (0...75).contains(sample.date.timeIntervalSince(prev.date)) {
                let dt = sample.date.timeIntervalSince(prev.date)
                integral += dt * (prev.value + v) * 0.5
                duration += dt
            } else { segment += 1 }
            let point = Point(date: sample.date, value: v, segment: segment)
            values.append(point)
            last = point
        }
        minValue = values.map(\.value).min()
        maxValue = values.map(\.value).max()
        mean = duration > 0 ? integral / duration : values.last?.value
        wattHours = duration > 0 ? integral / 3600 : nil
        if values.count > limit {
            // Preserve peaks and troughs in time order at screen resolution.
            var reduced: [Point] = []
            let width = max(2, Int(ceil(Double(values.count) * 2 / Double(max(limit, 2)))))
            for start in stride(from: 0, to: values.count, by: width) {
                let window = values[start..<min(start + width, values.count)]
                if let lo = window.min(by: { $0.value < $1.value }), let hi = window.max(by: { $0.value < $1.value }) {
                    reduced.append(lo.date <= hi.date ? lo : hi)
                    if hi.date != lo.date { reduced.append(lo.date <= hi.date ? hi : lo) }
                }
            }
            if reduced.first?.id != values.first?.id, let first = values.first { reduced.insert(first, at: 0) }
            if reduced.last?.id != values.last?.id, let end = values.last { reduced.append(end) }
            points = reduced
        } else { points = values }
    }
}

extension Reading {
    var charge: Double? { percent.map(Double.init) }
}

struct History {
    var archived: [Reading] = []
    var recent: [Reading] = []
    var samples: [Reading] {
        guard let first = recent.first else { return archived }
        return archived.prefix { $0.date < first.date } + recent
    }

    mutating func add(_ sample: Reading) -> [Reading] {
        if let last = recent.last, sample.date <= last.date {
            recent.removeAll()
            archived.removeAll { $0.date >= sample.date }
        }
        let previous = recent.last
        let stateChange = previous.map {
            sample.fanStateChanged(from: $0) || sample.memoryStateChanged(from: $0) || sample.gpuStateChanged(from: $0)
                || (sample.gpuUtilization == nil) != ($0.gpuUtilization == nil)
        } ?? false
        recent.append(sample)
        let cutoff = sample.date.addingTimeInterval(-900)
        recent.removeAll { $0.date < cutoff }
        guard sample.newSegment || stateChange || archived.last.map({ sample.date.timeIntervalSince($0.date) >= 29.5 }) ?? true else { return [] }
        let oldest = sample.date.addingTimeInterval(-604800)
        archived.removeAll { $0.date < oldest || $0.date >= sample.date }

        // Preserve a brief spike with its real timestamp and corresponding
        // power reading, even after the full-resolution window rolls off.
        var batch = [sample]
        if let last = archived.last {
            let between = recent.dropLast().reversed().prefix { $0.date > last.date }
            // Keep both sides of a stop/start, including brief runs between
            // normal writes. Store the associated temperature in the same record.
            if stateChange, let previous, previous.date > last.date { batch.append(previous) }
            for index in 0..<(last.fanRPM?.count ?? 0) {
                let baseline = max(last.speed(index) ?? -1, sample.newSegment ? -1 : sample.speed(index) ?? -1)
                if let peak = between.max(by: { ($0.speed(index) ?? -1) < ($1.speed(index) ?? -1) }),
                   let rpm = peak.speed(index), rpm > baseline,
                   !batch.contains(where: { $0.date == peak.date }) {
                    batch.append(peak)
                }
            }
            // A short idle interval between bursts matters as much as a peak.
            if let low = between.min(by: { ($0.gpuUtilization ?? .infinity) < ($1.gpuUtilization ?? .infinity) }),
               let load = low.gpuUtilization, load < (last.gpuUtilization ?? .infinity),
               sample.newSegment || load < (sample.gpuUtilization ?? .infinity),
               !batch.contains(where: { $0.date == low.date }) {
                batch.append(low)
            }
            let tracked = TemperatureSensor.allCases.map(\.key) + [\Reading.system, \Reading.gpuUtilization, \Reading.usedGiB, \Reading.swapGiB, \Reading.wiredGiB,
                \Reading.gpuInUseGiB, \Reading.gpuAllocatedGiB, \Reading.modelGraphicsGiB]
            for key in tracked {
                let baseline = max(last[keyPath: key] ?? -.infinity,
                                   sample.newSegment ? -.infinity : sample[keyPath: key] ?? -.infinity)
                if let peak = between.max(by: { ($0[keyPath: key] ?? -.infinity) < ($1[keyPath: key] ?? -.infinity) }),
                   let value = peak[keyPath: key], value > baseline,
                   !batch.contains(where: { $0.date == peak.date }) {
                    batch.append(peak)
                }
            }
        }
        batch.sort { $0.date < $1.date }
        archived.append(contentsOf: batch)
        return batch
    }
}

protocol HistoryEntry: Identifiable, Codable, Sendable {
    static var folder: String { get }
    var date: Date { get }
}

extension Reading: HistoryEntry {
    static let folder = "History"
}

typealias LogStore = DailyArchive<Reading>

actor DailyArchive<Entry: HistoryEntry> {
    private let directory: URL
    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Powerline").appending(path: Entry.folder)) {
        self.directory = directory
    }
    private func file(_ day: Int) -> URL { directory.appending(path: "\(day).jsonl") }
    private func day(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 86400) }
    private var lastPruned: Int?

    func load(now: Date) throws -> [Entry] {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        var entries: [Entry.ID: Entry] = [:]
        for n in day(now)-7...day(now) where fm.fileExists(atPath: file(n).path) {
            let bytes = try Data(contentsOf: file(n))
            for line in bytes.split(separator: 10) {
                if let r = try? decoder.decode(Entry.self, from: Data(line)), (0...604800).contains(now.timeIntervalSince(r.date)) {
                    entries[r.id] = r
                }
            }
        }
        return entries.values.sorted { $0.date < $1.date }
    }

    func prune(at date: Date) throws {
        let fm = FileManager.default
        let today = day(date)
        if today != lastPruned {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for url in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where url.pathExtension == "jsonl" {
                if let number = Int(url.deletingPathExtension().lastPathComponent), number < today - 7 {
                    try fm.removeItem(at: url)
                }
            }
            lastPruned = today
        }
    }

    func append(_ r: Entry) throws {
        try prune(at: r.date)
        let fm = FileManager.default
        let url = file(day(r.date))
        let data = try JSONEncoder().encode(r) + Data([10])
        if !fm.fileExists(atPath: url.path) { try data.write(to: url, options: .atomic); return }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([10]) { try handle.write(contentsOf: Data([10])) }
        }
        try handle.write(contentsOf: data)
    }
}

enum CSV {
    static func filename(apps: Bool, at date: Date, timeZone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = timeZone
        format.dateFormat = "yyyy-MM-dd"
        return "Powerline-\(apps ? "apps" : "history")-\(format.string(from: date)).csv"
    }

    private static func number<T>(_ value: T?) -> String { value.map { String(describing: $0) } ?? "" }
    static func field(_ value: String) -> String {
        let guarded = value.first.map { "=+-@\t\r\n".contains($0) } == true ? "'" + value : value
        return "\"" + guarded.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    static func power(_ samples: [Reading]) -> String {
        let fans = 0..<(samples.lazy.compactMap { $0.fanRPM?.count }.max() ?? 0)
        let hasGPU = samples.contains { $0.gpu != nil }
        let hasUtilization = samples.contains { $0.gpuUtilization != nil }
        let gpuColumns = hasGPU ? ",gpu_in_use_GiB,gpu_allocated_GiB,model_graphics_GiB,model_runner_count,unreadable_runners,gpu_budget_GiB" : ""
        let hasMemory = samples.contains { $0.memory != nil }
        let memoryColumns = hasMemory ? ",memory_GiB,app_GiB,wired_GiB,compressed_GiB,other_GiB,available_GiB,swap_GiB,pressure,metal_recommended_GiB,gpu_override_MiB" : ""
        let fanColumns = fans.map { ",fan_\($0 + 1)_RPM" }.joined()
        var csv = "timestamp,charge_percent,state,system_W,input_W,battery_W_positive_charging,volts,amps,cycles,health_percent,adapter_limit_W,input_V,input_A,estimated_wall_W,estimated_loss_W,sensor_timestamp,derived_fields,new_segment,cpu_peak_C,gpu_peak_C,battery_C\(fanColumns)\(memoryColumns)\(gpuColumns)"
        if hasUtilization { csv += ",gpu_utilization_percent" }
        csv += "\r\n"
        for s in samples {
            var fields = [s.date.ISO8601Format(), number(s.percent), field(s.state), number(s.system), number(s.input),
                          number(s.battery), number(s.voltage), number(s.current), number(s.cycles), number(s.capacity),
                          number(s.adapterLimit), number(s.inputVoltage), number(s.inputCurrent),
                          number(s.wall), number(s.loss), s.sensorDate?.ISO8601Format() ?? "",
                          field(s.estimates.joined(separator: " ")), String(s.newSegment),
                          number(s.cpuCelsius), number(s.gpuCelsius), number(s.batteryCelsius)] + fans.map { number(s.speed($0)) }
            if hasMemory {
                let m = s.memory
                fields += [number(m?.total), number(m?.layout?.apps), number(m?.layout?.wired),
                           number(m?.layout?.compressed), number(m?.layout?.other), number(m?.layout?.available),
                           number(m?.swap), m?.pressure?.title ?? "", number(m?.metal), number(m?.overrideMiB)]
            }
            if hasGPU {
                fields += [number(s.gpuInUseGiB), number(s.gpuAllocatedGiB), number(s.modelGraphicsGiB),
                           number(s.gpu?.runners), number(s.gpu?.unreadable), number(s.memory?.activeLimit)]
            }
            if hasUtilization { fields.append(number(s.gpuUtilization)) }
            csv += fields.joined(separator: ",") + "\r\n"
        }
        return csv
    }
    static func apps(_ rows: [Usage], date: Date) -> String {
        var csv = "timestamp,name,pids,estimated_W,cpu_percent,footprint_bytes,wakeups_per_s,observed_Wh,partial,graphics_bytes\r\n"
        for row in rows {
            let fields = [date.ISO8601Format(), field(row.app.name), field(row.processes.map { String($0.id) }.joined(separator: " ")),
                          number(row.watts), number(row.cpu), number(row.bytes), number(row.wakes), number(row.wattHours), String(row.partial), number(row.graphics)]
            csv += fields.joined(separator: ",") + "\r\n"
        }
        return csv
    }
}

extension Array where Element == Reading {
    // Every History panel uses the same time range even when a sensor
    // was introduced partway through the archive.
    var chartTimes: ClosedRange<Date> {
        let end = last?.date ?? Date.now
        return Swift.min(first?.date ?? end, end.addingTimeInterval(-60))...end
    }

    // Select the same raw reading for both charts. Independent chart
    // downsampling must never pair values from different times.
    func nearest(to date: Date) -> Reading? {
        let samples = self
        guard let first = samples.first, let last = samples.last,
              date >= first.date, date <= last.date else { return nil }
        var low = 0, high = samples.count - 1
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].date < date { low = mid + 1 } else { high = mid }
        }
        let right = samples[low]
        guard low > 0, right.date != date else { return right }
        let left = samples[low - 1]
        guard !right.newSegment, right.date.timeIntervalSince(left.date) <= 75 else { return nil }
        return date.timeIntervalSince(left.date) <= right.date.timeIntervalSince(date) ? left : right
    }
}
