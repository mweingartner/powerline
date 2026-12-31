import Foundation
import IOKit

enum TemperatureSensor: String, CaseIterable, Identifiable, Sendable {
    case cpu = "CPU", gpu = "GPU", battery = "Battery"
    var id: Self { self }

    var key: KeyPath<Reading, Double?> {
        switch self {
        case .cpu: \.cpuCelsius
        case .gpu: \.gpuCelsius
        case .battery: \.batteryCelsius
        }
    }

    var description: String {
        switch self {
        case .cpu: "Hottest available CPU sensor"
        case .gpu: "Hottest available GPU sensor"
        case .battery: "Battery pack temperature"
        }
    }

    func current(_ p: Power) -> Double? {
        switch self {
        case .cpu: p.cpuCelsius
        case .gpu: p.gpuCelsius
        case .battery: p.celsius
        }
    }

    // SMC sensor names are model-specific. Never mix board or proximity
    // sensors into the CPU or GPU reading.
    static func identify(_ name: String) -> Self? {
        guard name.utf8.count == 4 else { return nil }
        if name == "TB0T" { return .battery }
        #if arch(arm64)
        if name.hasPrefix("Tp") || name.hasPrefix("Te") { return .cpu }
        if name.hasPrefix("Tg") { return .gpu }
        #else
        if name == "TC0D" { return .cpu }
        if name == "TG0D" { return .gpu }
        #endif
        return nil
    }

    func valid(_ celsius: Double) -> Bool {
        guard celsius.isFinite, celsius != 0 else { return false }
        return self == .battery ? (-20...100).contains(celsius) : (10...125).contains(celsius)
    }
}

struct TemperatureScale: Sendable {
    let fahrenheit: Bool
    var unit: String { fahrenheit ? "°F" : "°C" }
    func convert(_ celsius: Double) -> Double { fahrenheit ? celsius * 1.8 + 32 : celsius }
    func text(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return Format.missing }
        return Format.number(convert(celsius)) + " " + unit
    }
    func domain(low: Double, high: Double) -> ClosedRange<Double> {
        let minimum = convert(low), maximum = convert(high)
        let step = fahrenheit ? 10.0 : 5.0
        let pad = max(step / 2, (maximum - minimum) * 0.1)
        return (floor((minimum - pad) / step) * step)...(ceil((maximum + pad) / step) * step)
    }
}

// One connection belongs to the sampling actor. Only SMC name, metadata
// and value reads are issued. No write command or privileged helper.
final class ThermalSensors {
    private var smc: SMC?
    private var retryAfter = 0.0

    func systemWatts() -> Double? { smc?.systemWatts() }

    static func validSystemPower(_ value: Double) -> Bool {
        value.isFinite && value > 0 && value < 2000
    }

    func read(into sample: inout Power) {
        let now = ProcessInfo.processInfo.systemUptime
        if smc == nil, now >= retryAfter {
            smc = SMC()
            retryAfter = now + 60
        }
        guard let smc else { return }
        let values = smc.temperatures()
        sample.fans = smc.fans()
        if values.isEmpty && sample.fans?.contains(where: { $0.rpm != nil }) != true {
            self.smc = nil
            return
        }
        sample.cpuCelsius = values[.cpu]
        sample.gpuCelsius = values[.gpu]
        if sample.celsius == nil, sample.state != .absent {
            sample.celsius = values[.battery]
        }
    }
}

private final class SMC {
    private enum Read: UInt8 { case value = 5, name = 8, metadata = 9 }
    private struct Sensor {
        let key: UInt32
        let kind: TemperatureSensor
        let size: UInt32
    }
    private let port: io_connect_t
    private var sensors: [Sensor] = []
    private struct Tachometer {
        let id: Int
        let key: UInt32
        let type: String
        let size: UInt32
        let maximum: Int?
    }
    private var tachometers: [Tachometer]?

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        port = connection
        discover()
    }

    deinit { IOServiceClose(port) }

    // AppleSMC's native 80-byte request/response structure. Byte offsets
    // avoid depending on the layout of a Swift struct or tuple.
    private enum Field {
        static let key = 0, size = 28, type = 32, result = 40
        static let command = 42, index = 44, payload = 48, length = 80
    }

    private func read(_ command: Read, key: UInt32 = 0, argument: UInt32 = 0) -> [UInt8]? {
        var request = [UInt8](repeating: 0, count: Field.length)
        var reply = request
        request.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: key, as: UInt32.self)
            let offset = command == .name ? Field.index : Field.size
            bytes.storeBytes(of: argument, toByteOffset: offset, as: UInt32.self)
        }
        request[Field.command] = command.rawValue
        var size = Field.length
        let result = IOConnectCallStructMethod(port, 2, &request, Field.length, &reply, &size)
        guard result == KERN_SUCCESS, size == Field.length, reply[Field.result] == 0 else { return nil }
        return reply
    }

    private func word(_ reply: [UInt8], at offset: Int) -> UInt32 {
        reply.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }

    private func fourCC(_ code: UInt32) -> String {
        withUnsafeBytes(of: code.bigEndian) { String(decoding: $0, as: UTF8.self) }
    }

    private func code(_ name: String) -> UInt32 {
        name.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    // The battery controller can repeat one power sample across an entire
    // short generation. PSTR updates more frequently on supported machines.
    // Only accept a readable, four-byte, positive floating-point reading.
    private lazy var systemPowerKey: UInt32? = {
        let key = code("PSTR")
        guard let meta = read(.metadata, key: key), word(meta, at: Field.size) == 4,
              fourCC(word(meta, at: Field.type)) == "flt " else { return nil }
        return key
    }()

    func systemWatts() -> Double? {
        guard let key = systemPowerKey, let reply = read(.value, key: key, argument: 4) else { return nil }
        let watts = Double(Float(bitPattern: UInt32(littleEndian: word(reply, at: Field.payload))))
        return ThermalSensors.validSystemPower(watts) ? watts : nil
    }

    private func rpm(key: UInt32, type: String, size: UInt32) -> Int? {
        guard (size == 4 && type == "flt ") || (size == 2 && type == "fpe2"),
              let response = read(.value, key: key, argument: size) else { return nil }
        return Fan.decode(type: type, bytes: response[Field.payload..<(Field.payload + Int(size))])
    }

    private func discoverFans() {
        let countKey = code("FNum")
        guard let meta = read(.metadata, key: countKey), word(meta, at: Field.size) == 1,
              let count = read(.value, key: countKey, argument: 1), count[Field.payload] <= 10 else { return }
        tachometers = (0..<Int(count[Field.payload])).map { id in
            let key = code("F\(id)Ac")
            let info = read(.metadata, key: key)
            let limitKey = code("F\(id)Mx")
            let limit = read(.metadata, key: limitKey).flatMap {
                rpm(key: limitKey, type: fourCC(word($0, at: Field.type)), size: word($0, at: Field.size))
            }
            return Tachometer(id: id, key: key, type: info.map { fourCC(word($0, at: Field.type)) } ?? "",
                              size: info.map { word($0, at: Field.size) } ?? 0, maximum: limit)
        }
    }

    func fans() -> [Fan]? {
        tachometers?.map {
            Fan(id: $0.id, rpm: rpm(key: $0.key, type: $0.type, size: $0.size), maximumRPM: $0.maximum)
        }
    }

    private func discover() {
        discoverFans()
        let key = code("#KEY")
        guard let count = read(.value, key: key, argument: 4) else { return }
        let total = UInt32(bigEndian: word(count, at: Field.payload))
        guard (1...16_384).contains(total) else { return }
        for index in 0..<total {
            guard let entry = read(.name, argument: index) else { continue }
            let key = word(entry, at: Field.key)
            guard key >> 24 == 0x54, let kind = TemperatureSensor.identify(fourCC(key)),
                  let meta = read(.metadata, key: key) else { continue }
            let size = word(meta, at: Field.size)
            let type = fourCC(word(meta, at: Field.type))
            guard (type == "flt " && size == 4) || (type == "sp78" && size == 2) else { continue }
            sensors.append(Sensor(key: key, kind: kind, size: size))
        }
    }

    func temperatures() -> [TemperatureSensor: Double] {
        var result: [TemperatureSensor: Double] = [:]
        for sensor in sensors {
            guard let reply = read(.value, key: sensor.key, argument: sensor.size) else { continue }
            let celsius: Double
            if sensor.size == 4 {
                celsius = Double(Float(bitPattern: UInt32(littleEndian: word(reply, at: Field.payload))))
            } else {
                let high = UInt16(reply[Field.payload]) << 8
                let bits = high | UInt16(reply[Field.payload + 1])
                celsius = Double(Int16(bitPattern: bits)) / 256
            }
            guard sensor.kind.valid(celsius) else { continue }
            result[sensor.kind] = max(result[sensor.kind] ?? celsius, celsius)
        }
        return result
    }
}
