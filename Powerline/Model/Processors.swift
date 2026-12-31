import Foundation
import IOKit
import Metal

struct CPUGroup: Codable, Identifiable, Equatable, Sendable {
    let name: String
    let cores: [Int]
    var id: String { name }
}

struct ProcessorHardware: Sendable {
    let groups: [CPUGroup]
    let gpuCount: Int?
    let isLogical: Bool

    // Never assign a type by assuming the faster cores are first or last.
    // Apple silicon with Super cores uses M/P where older chips use E/P.
    static func groups(count: Int, types: [Int: String], levels: [String: Int]) -> [CPUGroup] {
        let fallback = [CPUGroup(name: "All", cores: Array(0..<count))]
        guard types.count == count, levels.count > 1 else { return fallback }
        let names = levels["Super"] != nil
            ? ["M": "Performance", "P": "Super", "E": "Efficiency"]
            : ["E": "Efficiency", "P": "Performance"]
        var byType: [String: [Int]] = [:]
        for i in 0..<count {
            guard let type = types[i], let name = names[type] else { return fallback }
            byType[name, default: []].append(i)
        }
        guard byType.mapValues(\.count) == levels else { return fallback }
        return byType.map { CPUGroup(name: $0.key, cores: $0.value) }
            .sorted { $0.cores[0] < $1.cores[0] }
    }

    private static func number(_ key: String) -> Int? {
        var result: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(key, &result, &size, nil, 0) == 0, size == 4, result > 0 else { return nil }
        return Int(result)
    }

    private static func levels() -> [String: Int] {
        var result: [String: Int] = [:]
        guard let levels = number("hw.nperflevels"), (2...8).contains(levels) else { return result }
        for index in 0..<levels {
            let prefix = "hw.perflevel\(index)"
            var size = 64
            var name = [UInt8](repeating: 0, count: size)
            guard sysctlbyname(prefix + ".name", &name, &size, nil, 0) == 0,
                  let count = number(prefix + ".logicalcpu") else { return [:] }
            result[String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)] = count
        }
        return result
    }

    private static func clusterTypes() -> [Int: String] {
        let root = IORegistryEntryCopyFromPath(kIOMainPortDefault, "IODeviceTree:/cpus" as CFString)
        guard root != IO_OBJECT_NULL else { return [:] }
        defer { IOObjectRelease(root) }
        var iterator = io_iterator_t()
        guard IORegistryEntryGetChildIterator(root, "IODeviceTree", &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var types: [Int: String] = [:]
        while case let node = IOIteratorNext(iterator), node != IO_OBJECT_NULL {
            defer { IOObjectRelease(node) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(node, key as CFString, nil, 0)?.takeRetainedValue()
            }
            guard let id = property("logical-cpu-id") as? NSNumber,
                  let type = property("cluster-type") as? Data, types[id.intValue] == nil else { return [:] }
            types[id.intValue] = String(decoding: type.prefix { $0 != 0 }, as: UTF8.self)
        }
        return types
    }

    private static func gpuCores() -> Int? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(device.registryID))
        guard entry != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        let value = IORegistryEntryCreateCFProperty(entry, "gpu-core-count" as CFString, nil, 0)?.takeRetainedValue()
        guard let count = value as? NSNumber, count.intValue > 0 else { return nil }
        return count.intValue
    }

    static let current: ProcessorHardware = {
        let count = ProcessInfo.processInfo.processorCount
        return ProcessorHardware(groups: groups(count: count, types: clusterTypes(), levels: levels()),
                                 gpuCount: gpuCores(), isLogical: (number("hw.physicalcpu_max") ?? count) < count)
    }()
}

struct CPULoad: Equatable, Sendable {
    let user: Double
    let system: Double
    var busy: Double { min(100, user + system) }
    var idle: Double { max(0, 100 - busy) }

    static func mean(_ loads: [CPULoad?]) -> CPULoad? {
        let valid = loads.compactMap { $0 }
        guard !valid.isEmpty else { return nil }
        let n = Double(valid.count)
        return CPULoad(user: valid.reduce(0) { $0 + $1.user } / n,
                       system: valid.reduce(0) { $0 + $1.system } / n)
    }
}

struct CPUTicks: Sendable {
    let user, system, idle, nice: UInt32

    // Darwin returns cumulative 32-bit counters. Subtract before converting
    // to percentages so long uptimes and the first sample behave correctly.
    func change(since old: Self) -> CPULoad? {
        let u = Double(user &- old.user) + Double(nice &- old.nice)
        let s = Double(system &- old.system)
        let total = u + s + Double(idle &- old.idle)
        // A counter reset looks like billions of ticks in a short interval.
        guard total > 0, total < 1_000_000 else { return nil }
        return CPULoad(user: u * 100 / total, system: s * 100 / total)
    }

    static func read() -> [Self]? {
        var count: natural_t = 0
        var size: mach_msg_type_number_t = 0
        var info: processor_info_array_t?
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &size) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(size) * MemoryLayout<integer_t>.stride))
        }
        guard count > 0, Int(size) == Int(count) * Int(CPU_STATE_MAX) else { return nil }
        return (0..<Int(count)).map { index in
            func ticks(_ state: Int32) -> UInt32 {
                UInt32(bitPattern: info[index * Int(CPU_STATE_MAX) + Int(state)])
            }
            return Self(user: ticks(CPU_STATE_USER), system: ticks(CPU_STATE_SYSTEM),
                        idle: ticks(CPU_STATE_IDLE), nice: ticks(CPU_STATE_NICE))
        }
    }
}

struct ProcessorSample: Sendable {
    let date: Date
    let ticks: [CPUTicks]?
    let gpu: GPUCounters
    var neural: NeuralCounters? = nil

    static func read(neural: NeuralSensor? = nil) -> Self {
        let gpu = GPUCounters.read()
        return Self(date: Date(), ticks: CPUTicks.read(), gpu: gpu, neural: neural?.read())
    }
}

struct ProcessorFrame: Sendable {
    let date: Date
    let cores: [CPULoad?]
    let gpu: GPUCounters
    let newSegment: Bool
    let neural: NeuralActivity
    let cpu: CPULoad?
}

enum ProcessorRange: Int, CaseIterable, Identifiable {
    case minute = 60, five = 300, fifteen = 900
    var id: Int { rawValue }
    var label: String { "\(rawValue / 60) min" }
}

struct ProcessorHistory {
    private var baseline: [CPUTicks]?
    private var lastNeural: NeuralCounters?
    private var interrupted = true
    private(set) var frames: [ProcessorFrame] = []
    private(set) var coreCount = ProcessInfo.processInfo.processorCount
    mutating func interrupt() {
        baseline = nil
        lastNeural = nil
        interrupted = true
    }

    mutating func add(_ sample: ProcessorSample) {
        let elapsed = frames.last.map { sample.date.timeIntervalSince($0.date) }
        if let elapsed, elapsed >= 0 && elapsed < 0.45 { return }
        if let elapsed, elapsed < 0 {
            frames.removeAll()
            interrupt()
        }
        if let ticks = sample.ticks, ticks.count != coreCount {
            frames.removeAll()
            interrupt()
            coreCount = ticks.count
        }
        if let elapsed, elapsed > 40 { interrupt() }
        var loads = [CPULoad?](repeating: nil, count: coreCount)
        if let old = baseline, let ticks = sample.ticks {
            loads = zip(ticks, old).map { $0.change(since: $1) }
        }
        baseline = sample.ticks
        let neural = NeuralActivity(current: sample.neural, previous: lastNeural)
        lastNeural = sample.neural
        frames.append(ProcessorFrame(date: sample.date, cores: loads, gpu: sample.gpu, newSegment: interrupted,
                                     neural: neural, cpu: CPULoad.mean(loads)))
        interrupted = false
        let cutoff = sample.date.addingTimeInterval(-900)
        if let i = frames.firstIndex(where: { $0.date >= cutoff }), i > 0 { frames.removeFirst(i) }
    }

    func samples(in range: ProcessorRange) -> [ProcessorFrame] {
        guard let end = frames.last?.date else { return [] }
        let start = end.addingTimeInterval(-Double(range.rawValue))
        return Array(frames.drop { $0.date < start })
    }
}

struct ProcessorWindow {
    let frames: [ProcessorFrame]
    let start: Date
    let end: Date
    var duration: Double { end.timeIntervalSince(start) }

    init(_ frames: [ProcessorFrame]) {
        self.frames = frames
        let end = frames.last?.date ?? .now
        self.end = end
        start = min(frames.first?.date ?? end, end.addingTimeInterval(-10))
    }

    func fraction(_ date: Date) -> Double { date.timeIntervalSince(start) / duration }

    func nearest(_ date: Date) -> ProcessorFrame? {
        guard let first = frames.first, first.date <= date, date <= end else { return nil }
        var left = 0, right = frames.count - 1
        while left < right {
            let i = (left + right) / 2
            if frames[i].date < date { left = i + 1 } else { right = i }
        }
        let after = frames[right]
        if after.date == date || right == 0 { return after }
        guard !after.newSegment else { return nil }
        let before = frames[right - 1]
        return date.timeIntervalSince(before.date) < after.date.timeIntervalSince(date) ? before : after
    }
}

extension CSV {
    static func processors(_ frames: [ProcessorFrame]) -> String {
        let indices = 0..<(frames.map { $0.cores.count }.max() ?? 0)
        let header = ["timestamp","new_segment","cpu_percent","cpu_user_percent","cpu_system_percent",
                      "gpu_percent","renderer_percent","tiler_percent",
                      "ane_combined_above_2GBs_band_pct","ane_read_above_2GBs_band_pct","ane_write_above_2GBs_band_pct"]
            + indices.map { "core_\($0 + 1)_percent" }
        func text(_ n: Double?) -> String { n.map { String(($0 * 100).rounded() / 100) } ?? "" }
        var result = header.joined(separator: ",") + "\r\n"
        for frame in frames {
            let cpu = frame.cpu
            let date = frame.date.formatted(.iso8601.time(includingFractionalSeconds: true)
                .year().month().day().timeZone(separator: .omitted))
            var row = [date, String(frame.newSegment), text(cpu?.busy), text(cpu?.user), text(cpu?.system),
                       text(frame.gpu.utilization), text(frame.gpu.renderer), text(frame.gpu.tiler),
                       text(frame.neural.combined), text(frame.neural.read), text(frame.neural.write)]
            row += indices.map { $0 < frame.cores.count ? text(frame.cores[$0]?.busy) : "" }
            result += row.joined(separator: ",") + "\r\n"
        }
        return result
    }
}
