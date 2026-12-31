import AppKit
import Darwin

struct AppIdentity: Sendable, Hashable {
    let pid: Int32
    let name: String
    let path: String?
    let visible: Bool

    @MainActor static func running() -> [AppIdentity] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.processIdentifier > 0, app.activationPolicy != .prohibited,
                  let name = app.localizedName else { return nil }
            return AppIdentity(pid: app.processIdentifier, name: name, path: app.bundleURL?.path, visible: true)
        }
    }

    static func fromExecutable(_ executable: String, pid: Int32, name: String) -> Self {
        if let range = executable.range(of: ".app/") {
            let path = String(executable[..<range.lowerBound]) + ".app"
            return AppIdentity(pid: pid, name: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                               path: path, visible: true)
        }
        return AppIdentity(pid: pid, name: name, path: nil, visible: false)
    }

    var group: String { path ?? "pid:\(pid)" }
}

struct ProcessCounter: Sendable {
    let app: AppIdentity
    let start: UInt64
    let nanojoules: UInt64
    let cpuSeconds: Double
    let footprint: UInt64
    let wakeups: UInt64
    let name: String
    var graphics: UInt64? = nil
}

struct Contribution: Identifiable, Sendable {
    let id: Int32
    let name: String
    let watts: Double?
    let cpu: Double?
    let bytes: UInt64?
    let wakes: Double?
    var graphics: UInt64? = nil
    var start: UInt64? = nil
}

struct Usage: Identifiable, Sendable {
    let id: String
    let app: AppIdentity
    var processes: [Contribution] = []
    var watts: Double?
    var cpu: Double?
    var bytes: UInt64?
    var graphics: UInt64?
    var wakes: Double?
    var wattHours: Double?
    var partial: Bool { processes.contains { $0.watts == nil } }
    // Powerline's explicit threshold for the menu, based on the same
    // interval and app grouping as the displayed per-process estimates.
    static let significantWatts = 1.0
    var significant: Bool { (watts ?? 0) >= Self.significantWatts }
    var powerText: String { Format.watts(watts) }
    var cpuText: String { cpu.map { Format.number($0) + "%" } ?? Format.missing }
    var memoryText: String { bytes.map { ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .memory) } ?? Format.missing }
    var energyText: String { wattHours.map { Format.number($0 * 1_000, 2) + " mWh" } ?? Format.missing }
    mutating func add(_ sample: Contribution) {
        processes.append(sample)
        if let w = sample.watts { watts = (watts ?? 0) + w }
        if let c = sample.cpu { cpu = (cpu ?? 0) + c }
        if let m = sample.bytes { bytes = (bytes ?? 0) + m }
        if let g = sample.graphics { graphics = (graphics ?? 0) + g }
        if let v = sample.wakes { wakes = (wakes ?? 0) + v }
    }
}

struct UsageReport: Sendable {
    var rows: [Usage] = []
    var gpuProcesses: [GPUProcess] = []
    var readable = 0
    var total = 0
    var interval: Double?
    var apps: [Usage] { rows.filter { $0.app.visible } }
}

struct UsageAccumulator {
    private var previous: [Int32: ProcessCounter] = [:]
    private var lastTime: Double?
    private var totals: [String: Double] = [:]
    mutating func resetBaseline() { previous.removeAll(); lastTime = nil }

    mutating func update(_ counters: [Int32: ProcessCounter], apps: [AppIdentity],
                         at now: Double, total: Int) -> UsageReport {
        let elapsed = lastTime.map { now - $0 }.flatMap { (0.25...90).contains($0) ? $0 : nil }
        let supported = counters.values.contains { $0.nanojoules > 0 }
        var groups = [String: Usage]()
        for app in apps {
            if groups[app.group] == nil { groups[app.group] = Usage(id: app.group, app: app) }
            if counters[app.pid] == nil {
                groups[app.group]?.add(Contribution(id: app.pid, name: app.name, watts: nil, cpu: nil, bytes: nil, wakes: nil))
            }
        }
        for (pid, value) in counters {
            let app = value.app
            let key = app.group
            if groups[key] == nil { groups[key] = Usage(id: key, app: app) }
            var watts: Double?, cpu: Double?, wakes: Double?
            if let old = previous[pid], old.start == value.start, old.app.group == key, let elapsed {
                if supported, value.nanojoules >= old.nanojoules {
                    let joules = Double(value.nanojoules - old.nanojoules) / 1_000_000_000
                    watts = joules / elapsed
                    totals[key, default: 0] += joules / 3600
                }
                if value.cpuSeconds >= old.cpuSeconds { cpu = 100 * (value.cpuSeconds - old.cpuSeconds) / elapsed }
                if value.wakeups >= old.wakeups { wakes = Double(value.wakeups - old.wakeups) / elapsed }
            } else if app.path == nil, previous[pid]?.start != value.start { totals[key] = nil }
            groups[key]?.add(Contribution(id: pid, name: value.name, watts: watts, cpu: cpu, bytes: value.footprint,
                                          wakes: wakes, graphics: value.graphics, start: value.start))
        }
        previous = counters
        lastTime = now
        totals = totals.filter { groups[$0.key] != nil }
        let rows = groups.values.map { row in
            var row = row
            row.wattHours = totals[row.id]
            return row
        }.sorted { a, b in
            if a.watts != b.watts { return (a.watts ?? -1) > (b.watts ?? -1) }
            if a.app.name != b.app.name { return a.app.name < b.app.name }
            return a.id < b.id
        }
        let gpuProcesses = counters.map { pid, c in
            GPUProcess(id: GPUProcessID(pid: pid, start: c.start), name: c.name, bytes: c.graphics)
        }
        return UsageReport(rows: rows, gpuProcesses: gpuProcesses, readable: counters.count, total: total, interval: elapsed)
    }
}

struct ProcessSampler {
    static func resources(_ pid: pid_t) -> rusage_info_v6? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        return result == 0 ? info : nil
    }

    private let ledger = GraphicsLedger()
    private var cache: [Int32: (UInt64, AppIdentity, String)] = [:]
    private var accumulator = UsageAccumulator()
    private let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()

    mutating func read(apps: [AppIdentity], reset: Bool) -> UsageReport {
        if reset { accumulator.resetBaseline() }
        var pids = [pid_t](repeating: 0, count: max(2048, Int(proc_listallpids(nil, 0)) + 256))
        let count = max(0, Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))))
        let byPID = Dictionary(apps.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        #if DEBUG
        // UI tests exercise real child tasks in a separate group without
        // involving the user's apps. Keep the real process IDs and start times.
        let workers = Set((ProcessInfo.processInfo.environment["POWERLINE_TEST_WORKERS"] ?? "")
            .split(separator: ",").compactMap { Int32($0) })
        #endif
        var counters = [Int32: ProcessCounter]()
        for pid in pids.prefix(count) where pid > 0 {
            guard let info = Self.resources(pid) else { continue }
            let start = info.ri_proc_start_abstime
            if cache[pid]?.0 != start {
                var buffer = [CChar](repeating: 0, count: 4096)
                let size = UInt32(buffer.count)
                let n = proc_pidpath(pid, &buffer, size)
                let executable = String(decoding: buffer.prefix(max(0, Int(n))).prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                let length = proc_name(pid, &buffer, size)
                let name = length > 0 ? String(decoding: buffer.prefix(Int(length)).prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) : (executable.isEmpty ? "PID \(pid)" : (executable as NSString).lastPathComponent)
                cache[pid] = (start, AppIdentity.fromExecutable(executable, pid: pid, name: name), name)
            }
            guard let (_, identity, name) = cache[pid] else { continue }
            var app = byPID[pid] ?? identity
            #if DEBUG
            if workers.contains(pid), name == "sleep", ProcessInfo.processInfo.arguments.contains("-UITest") {
                app = AppIdentity(pid: pid, name: "Powerline Test Workers", path: "Powerline Test Workers.app", visible: true)
            }
            #endif
            let cpu = (Double(info.ri_user_time) + Double(info.ri_system_time)) * secondsPerTick
            counters[pid] = ProcessCounter(app: app, start: start, nanojoules: info.ri_energy_nj, cpuSeconds: cpu,
                                           footprint: info.ri_phys_footprint, wakeups: info.ri_interrupt_wkups, name: name,
                                           graphics: ledger?.bytes(pid: pid))
        }
        cache = cache.filter { counters[$0.key] != nil }
        return accumulator.update(counters, apps: apps, at: ProcessInfo.processInfo.systemUptime, total: count)
    }
}
