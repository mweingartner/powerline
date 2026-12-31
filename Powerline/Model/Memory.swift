import Foundation
import Metal

enum RAM {
    static let gib = 1_073_741_824.0
    static func text(_ value: Double?, digits: Int = 1) -> String {
        guard let value, value.isFinite, value >= 0 else { return Format.missing }
        if value > 0 && value < 0.05 { return "<0.05 GiB" }
        return value.formatted(.number.precision(.fractionLength(0...digits))) + " GiB"
    }
}

// The pressure sysctl returns dispatch masks, not the kernel's internal enum.
enum MemoryPressure: Int, Codable, Sendable, CaseIterable {
    case normal = 1, warning = 2, critical = 4
    var title: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }
    var rank: Double { self == .critical ? 2 : self == .warning ? 1 : 0 }
}

struct MemoryLayoutSample: Codable, Equatable, Sendable {
    let apps: Double
    let wired: Double
    let compressed: Double
    let other: Double
    let available: Double
    var used: Double { apps + wired + compressed + other }

    // vm_statistics64 includes speculative pages in free_count and external_count.
    // Purgeable pages are reclaimable. Leave unclassified pages in Other.
    init?(stats: vm_statistics64_data_t, pageSize: Int, total: Double) {
        guard pageSize > 0, total > 0, total.isFinite else { return nil }
        let unit = Double(pageSize) / RAM.gib
        let internalPages = Double(stats.internal_page_count)
        let purge = min(internalPages, Double(stats.purgeable_count))
        apps = (internalPages - purge) * unit
        wired = Double(stats.wire_count) * unit
        compressed = Double(stats.compressor_page_count) * unit
        let remaining = total - apps - wired - compressed
        guard remaining >= 0 else { return nil }
        let free = max(0, Double(stats.free_count) - Double(stats.speculative_count))
        available = min(remaining, (free + Double(stats.external_page_count) + purge) * unit)
        other = remaining - available
    }
}

struct MemorySample: Codable, Equatable, Sendable {
    let total: Double
    let layout: MemoryLayoutSample?
    let pressure: MemoryPressure?
    let swap: Double?
    let unified: Bool
    let metal: Double?
    let overrideMiB: Int?

    var activeLimit: Double? {
        if let overrideMiB, overrideMiB > 0 { return Double(overrideMiB) / 1024 }
        return metal
    }

    var customRange: ClosedRange<Int>? {
        guard unified, overrideMiB != nil, metal != nil, total.isFinite,
              total >= 8, total <= 1_048_576 else { return nil }
        // Leave at least 4 GiB or 1/32 of physical RAM outside the override.
        let upper = Int((total - max(4, total / 32)).rounded(.down))
        return 1...upper
    }
}

enum MemorySensor {
    static let limitKey = "iogpu.wired_limit_mb"

    private static func integer(_ key: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(key, &value, &size, nil, 0) == 0, size == MemoryLayout<Int32>.size, value >= 0 else { return nil }
        return Int(value)
    }

    static func read() -> MemorySample {
        let total = Double(ProcessInfo.processInfo.physicalMemory) / RAM.gib
        var stats = vm_statistics64_data_t()
        let count = MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        var length = mach_msg_type_number_t(count)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: count) {
                host_statistics64(host, HOST_VM_INFO64, $0, &length)
            }
        }
        let layout = result == KERN_SUCCESS ? MemoryLayoutSample(stats: stats, pageSize: Int(getpagesize()), total: total) : nil
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let swapOK = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 && size == MemoryLayout<xsw_usage>.size
        let device = MTLCreateSystemDefaultDevice()
        let recommendation = device?.recommendedMaxWorkingSetSize ?? 0
        return MemorySample(total: total, layout: layout,
                            pressure: integer("kern.memorystatus_vm_pressure_level").flatMap(MemoryPressure.init),
                            swap: swapOK ? Double(swap.xsu_used) / RAM.gib : nil,
                            unified: device?.hasUnifiedMemory == true,
                            metal: recommendation > 0 ? Double(recommendation) / RAM.gib : nil,
                            overrideMiB: integer(limitKey))
    }
}

extension Reading {
    var usedGiB: Double? { memory?.layout?.used }
    var availableGiB: Double? { memory?.layout?.available }
    var pressureRank: Double? { memory?.pressure?.rank }
    var swapGiB: Double? { memory?.swap }
    var wiredGiB: Double? { memory?.layout?.wired }

    func memoryStateChanged(from previous: Reading) -> Bool {
        memory?.pressure != previous.memory?.pressure ||
        memory?.overrideMiB != previous.memory?.overrideMiB ||
        (memory?.layout == nil) != (previous.memory?.layout == nil)
    }
}

// Condense runs, retaining every observed pressure transition, including
// single-sample spikes. Never join across missing sensors, sleep, or a pause.
struct PressureRun: Identifiable, Equatable {
    let start: Date
    var end: Date
    let level: MemoryPressure
    var id: Date { start }

    static func runs(_ samples: [Reading]) -> [PressureRun] {
        var runs: [PressureRun] = []
        var last: Reading?
        for sample in samples {
            guard let level = sample.memory?.pressure else { last = nil; continue }
            if let previous = last, !sample.newSegment, (0...75).contains(sample.date.timeIntervalSince(previous.date)) {
                runs[runs.count - 1].end = sample.date
                if previous.memory?.pressure == level {
                    last = sample
                    continue
                }
            }
            runs.append(PressureRun(start: sample.date, end: sample.date, level: level))
            last = sample
        }
        return runs
    }
}
