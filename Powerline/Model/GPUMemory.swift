import Foundation
import IOKit
import Metal

/// Process identity includes its start time. A recycled PID must never inherit
/// an earlier process's inclusion in the model-runner total.
struct GPUProcessID: Hashable, Sendable {
    let pid: Int32
    let start: UInt64
}

struct GPUProcess: Identifiable, Sendable {
    let id: GPUProcessID
    let name: String
    let bytes: UInt64?

    var automatic: Bool {
        // Match runner executables, not app titles, all Python processes,
        // electron renderers, or the capitalized Ollama GUI.
        switch name {
        case "chatter-engine", "ollama", "ollama_llama_server", "ollama_llama_ser",
             "llama-server", "llama-cli", "llama-run", "llama-bench", "llama-simple",
             "mlx_lm.server", "mlx_lm.generate", "mlx_lm.chat", "mlx_vlm.server",
             "mlx_vlm.generate", "llmster", "llmworker", "llm-worker", "LM Studio Engine":
            true
        default: false
        }
    }

    func included(_ overrides: [GPUProcessID: Bool]) -> Bool {
        overrides[id] ?? automatic
    }
}

struct GPUCounters: Sendable, Equatable {
    let inUse: UInt64?
    let allocated: UInt64?
    let utilization: Double?
    let renderer: Double?
    let tiler: Double?

    init(_ properties: [String: Any]?) {
        func bytes(_ key: String) -> UInt64? {
            guard let value = properties?[key] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID(),
                  let result = UInt64(value.stringValue), result <= UInt64(Int64.max) else { return nil }
            return result
        }
        inUse = bytes("In use system memory")
        allocated = bytes("Alloc system memory")
        // Driver-defined device activity. Renderer and tiler counters overlap
        // and cannot substitute for utilization of the entire GPU.
        func percent(_ key: String) -> Double? {
            guard let value = properties?[key] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID(), (0...100).contains(value.doubleValue) else { return nil }
            return value.doubleValue
        }
        utilization = percent("Device Utilization %")
        renderer = percent("Renderer Utilization %")
        tiler = percent("Tiler Utilization %")
    }

    static func read() -> GPUCounters {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else { return GPUCounters(nil) }
        // Use the accelerator belonging to this Metal device. Metal's
        // currentAllocatedSize only covers the querying app's own resources.
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(device.registryID))
        guard entry != IO_OBJECT_NULL else { return GPUCounters(nil) }
        defer { IOObjectRelease(entry) }
        let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString,
                                                   kCFAllocatorDefault, 0)?.takeRetainedValue()
        return GPUCounters(stats as? [String: Any])
    }
}

/// Only these aggregates are stored in power history. All three readings
/// have different scopes and may overlap. Never add them or subtract them.
struct GPUMemory: Sendable, Codable, Equatable {
    let inUse: UInt64?
    let allocated: UInt64?
    let models: UInt64?
    let runners: Int
    let unreadable: Int

    init(counters: GPUCounters, processes: [GPUProcess], overrides: [GPUProcessID: Bool]) {
        inUse = counters.inUse
        allocated = counters.allocated
        var count = 0, missing = 0
        var sum: UInt64 = 0
        var anyReadable = false
        for process in processes {
            if process.bytes != nil { anyReadable = true }
            guard process.included(overrides) else { continue }
            count += 1
            guard let bytes = process.bytes else { missing += 1; continue }
            let (total, overflow) = sum.addingReportingOverflow(bytes)
            if overflow { missing += 1 } else { sum = total }
        }
        runners = count
        unreadable = missing
        // Zero is meaningful if tracking works but no runners are present.
        // A missing selected counter must not turn into a misleading total.
        models = anyReadable && missing == 0 ? sum : nil
    }

    static func text(_ bytes: UInt64?) -> String {
        guard let bytes else { return Format.missing }
        if bytes == 0 { return "0 GiB" }
        if bytes < 53_687_092 {
            if bytes < 1_048_576 { return "<1 MiB" }
            return "\(Int((Double(bytes) / 1_048_576).rounded())) MiB"
        }
        return RAM.text(Double(bytes) / RAM.gib, digits: 2)
    }

    static func share(_ bytes: UInt64?, of budget: Double?) -> Double? {
        guard let bytes, let budget, budget.isFinite, budget > 0 else { return nil }
        return Double(bytes) / RAM.gib / budget
    }

    static func percent(_ share: Double?) -> String {
        guard let share else { return Format.missing }
        if share > 0 && share < 0.001 { return "<0.1%" }
        return share.formatted(.percent.precision(.fractionLength(0...1)))
    }
}

extension Reading {
    var gpuInUseGiB: Double? { gpu?.inUse.map { Double($0) / RAM.gib } }
    var gpuAllocatedGiB: Double? { gpu?.allocated.map { Double($0) / RAM.gib } }
    var modelGraphicsGiB: Double? { gpu?.models.map { Double($0) / RAM.gib } }

    func gpuStateChanged(from old: Reading) -> Bool {
        gpu?.runners != old.gpu?.runners || gpu?.unreadable != old.gpu?.unreadable ||
        (gpu?.models == nil) != (old.gpu?.models == nil) ||
        (gpu?.models == 0) != (old.gpu?.models == 0) ||
        (gpu?.inUse == nil) != (old.gpu?.inUse == nil) ||
        (gpu?.allocated == nil) != (old.gpu?.allocated == nil)
    }
}

/// XNU ledger_template_info and ledger_entry_info, version 1. These are
/// optional, non-SDK counters. Resolve names at runtime, validate the entry
/// and units, and fail closed on unavailable or changed layouts. Read only.
final class GraphicsLedger {
    private typealias Read = @convention(c) (Int32, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                                             UnsafeMutableRawPointer?) -> Int32
    private let read: Read
    private let index: Int
    private let count: Int32
    private var words: [Int64]

    static func graphicsIndex(_ template: [UInt8], count: Int) -> Int? {
        // Each template record contains three 32-byte C strings.
        guard (1...512).contains(count), template.count >= count * 96 else { return nil }
        func field(_ offset: Int) -> String {
            String(decoding: template[offset..<(offset + 32)].prefix { $0 != 0 }, as: UTF8.self)
        }
        return (0..<count).first { item in
            let offset = item * 96
            return field(offset) == "graphics_footprint" && field(offset + 32) == "physmem" && field(offset + 64) == "bytes"
        }
    }

    init?() {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "ledger") else { return nil }
        let query = unsafeBitCast(symbol, to: Read.self)
        var entries: Int32 = 512
        var template = [UInt8](repeating: 0, count: Int(entries) * 96)
        guard query(2, &template, &entries, nil) == 0,
              let index = Self.graphicsIndex(template, count: Int(entries)) else { return nil }
        self.read = query
        self.index = index
        self.count = entries
        // V1 has six 64-bit words. Reserve additional space for compatibility.
        words = [Int64](repeating: 0, count: Int(entries) * 12)
    }

    func bytes(pid: Int32) -> UInt64? {
        var entries = count
        guard pid > 0, read(1, UnsafeMutableRawPointer(bitPattern: Int(pid)), &words, &entries) == 0,
              entries == count else { return nil }
        let balance = words[index * 6]
        guard balance >= 0, UInt64(balance) <= ProcessInfo.processInfo.physicalMemory else { return nil }
        return UInt64(balance)
    }
}
