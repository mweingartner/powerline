import CoreML
import Foundation

/// The Neural Engine memory controller reports bandwidth histograms per
/// link. These measure memory traffic, not execution-unit occupancy.
enum NeuralTraffic: String, CaseIterable, Sendable {
    case combined = "RD+WR", read = "RD", write = "WR"
}

struct NeuralCounters: Sendable {
    struct Histogram: Sendable {
        let traffic: NeuralTraffic
        let bins: [Int64]

        init?(traffic: NeuralTraffic, bins: [Int64]) {
            guard bins.count >= 2, bins.allSatisfy({ $0 >= 0 }) else { return nil }
            self.traffic = traffic
            self.bins = bins
        }
    }

    let links: [String: Histogram]

    func percent(_ traffic: NeuralTraffic, since previous: Self) -> Double? {
        var all = 0.0, above = 0.0
        guard links.keys == previous.links.keys else { return nil }
        for (name, row) in links where row.traffic == traffic {
            guard let old = previous.links[name], old.traffic == traffic,
                  row.bins.count == old.bins.count else { return nil }
            for i in row.bins.indices {
                let delta = row.bins[i] - old.bins[i]
                guard delta >= 0 else { return nil }
                all += Double(delta)
                if i > 0 { above += Double(delta) }
            }
        }
        return all > 0 ? 100 * above / all : nil
    }
}

struct NeuralActivity: Codable, Sendable {
    let combined, read, write: Double?

    init(current: NeuralCounters?, previous: NeuralCounters?) {
        func value(_ traffic: NeuralTraffic) -> Double? {
            guard let current, let previous else { return nil }
            return current.percent(traffic, since: previous)
        }
        combined = value(.combined)
        read = value(.read)
        write = value(.write)
    }
}

/// Optional, read-only IOReport channels. Bind at runtime and recognize
/// only the verified histogram layout. Core ML supplies the count separately.
final class NeuralSensor {
    static let coreCount: Int = MLComputeDevice.allComputeDevices.reduce(0) { count, device in
        if case .neuralEngine(let engine) = device { return count + engine.totalCoreCount }
        return count
    }

    private typealias Channels = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias Label = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias Subscribe = @convention(c) (CFTypeRef?, CFDictionary, UnsafeMutablePointer<Unmanaged<CFDictionary>?>?, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    private typealias Samples = @convention(c) (CFTypeRef, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Count = @convention(c) (CFDictionary) -> Int32
    private typealias State = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    private typealias Residency = @convention(c) (CFDictionary, Int32) -> Int64
    private struct Source {
        let group: String
        let subscription: CFTypeRef
        let channels: CFDictionary
    }

    private let sources: [Source]
    private let sample: Samples
    private let label: Label
    private let count: Count
    private let state: State
    private let residency: Residency
    private let format: Count

    private static func channels(_ dict: CFDictionary) -> [CFDictionary] {
        (dict as NSDictionary)["IOReportChannels"] as? [CFDictionary] ?? []
    }

    static func identify(_ name: String) -> NeuralTraffic? {
        let parts = name.split(separator: " ")
        guard parts.count == 3, parts[0] == "ANE", parts[1].first == "L",
              Int(parts[1].dropFirst()) != nil else { return nil }
        return NeuralTraffic(rawValue: String(parts[2]))
    }

    init?() {
        guard Self.coreCount > 0,
              let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY | RTLD_LOCAL) else { return nil }
        // Keep the image loaded for the lifetime of the sampler.
        func function<T>(_ symbol: String, _: T.Type) -> T? {
            guard let pointer = dlsym(library, symbol) else { return nil }
            return unsafeBitCast(pointer, to: T.self)
        }
        guard let copy = function("IOReportCopyChannelsInGroup", Channels.self),
              let label = function("IOReportChannelGetChannelName", Label.self),
              let format = function("IOReportChannelGetFormat", Count.self),
              let subscribe = function("IOReportCreateSubscription", Subscribe.self),
              let samples = function("IOReportCreateSamples", Samples.self),
              let count = function("IOReportStateGetCount", Count.self),
              let state = function("IOReportStateGetNameForIndex", State.self),
              let residency = function("IOReportStateGetResidency", Residency.self) else { return nil }
        var sources: [Source] = []
        for group in ["PMP0", "PMP1", "PMP"] {
            if group == "PMP", !sources.isEmpty { break }
            guard let available = copy(group as CFString, "DCS BW" as CFString, 0, 0, 0)?.takeRetainedValue(),
                  let selected = (available as NSDictionary).mutableCopy() as? NSMutableDictionary else { continue }
            let rows = Self.channels(available).filter { row in
                guard let name = label(row)?.takeUnretainedValue() as String? else { return false }
                return format(row) == 2 && Self.identify(name) != nil
            }
            guard !rows.isEmpty else { continue }
            selected["IOReportChannels"] = rows
            var output: Unmanaged<CFDictionary>?
            guard let token = subscribe(nil, selected as CFDictionary, &output, 0, nil)?.takeRetainedValue(),
                  let active = output?.takeRetainedValue() else { continue }
            sources.append(Source(group: group, subscription: token, channels: active))
        }
        guard !sources.isEmpty else { return nil }
        self.sources = sources
        self.sample = samples
        self.label = label
        self.format = format
        self.count = count
        self.state = state
        self.residency = residency
    }

    func read() -> NeuralCounters? {
        var links: [String: NeuralCounters.Histogram] = [:]
        for source in sources {
            guard let data = sample(source.subscription, source.channels, nil)?.takeRetainedValue() else { return nil }
            for row in Self.channels(data) {
                guard let name = label(row)?.takeUnretainedValue() as String?,
                      let traffic = Self.identify(name), format(row) == 2 else { return nil }
                let n = count(row)
                guard (2...128).contains(n),
                      let floor = state(row, 0)?.takeUnretainedValue() as String?,
                      floor.trimmingCharacters(in: .whitespaces) == "2GB/s",
                      let next = state(row, 1)?.takeUnretainedValue() as String?,
                      next.trimmingCharacters(in: .whitespaces) == "4GB/s" else { return nil }
                let key = source.group + "/" + name
                guard links[key] == nil, let histogram = NeuralCounters.Histogram(
                    traffic: traffic, bins: (0..<n).map { residency(row, $0) }
                ) else { return nil }
                links[key] = histogram
            }
        }
        return links.isEmpty ? nil : NeuralCounters(links: links)
    }
}
