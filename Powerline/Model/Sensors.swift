import Foundation
import IOKit.ps

enum Sensors {
    static func read(profile: Profile) -> Power {
        var battery: Properties = [:]
        var provider: String?
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            provider = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
            if let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
                for source in sources {
                    guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? Properties,
                          d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                    battery = d
                    break
                }
            }
        }
        let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? Properties ?? [:]
        var sample = PowerDecoder.decode(source: battery, registry: batteryRegistry(), adapter: adapter,
                                          provider: provider, profile: profile, secondsLeft: IOPSGetTimeRemainingEstimate())
        let info = ProcessInfo.processInfo
        sample.lowPower = info.isLowPowerModeEnabled
        sample.thermal = switch info.thermalState {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
        return sample
    }

    private static func batteryRegistry() -> Properties {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return [:] }
        defer { IOObjectRelease(service) }
        var result: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &result, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return [:] }
        return result?.takeRetainedValue() as? Properties ?? [:]
    }

    // System Information reports Apple's health percentage, which need not equal
    // the ratio of the pack's raw full charge capacity to its original design.
    static func profile() -> Profile {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["-json", "-timeout", "10", "SPPowerDataType", "SPHardwareDataType"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let root = try JSONSerialization.jsonObject(with: data) as? Properties ?? [:]
            return parseProfile(root)
        } catch { return Profile() }
    }

    static func parseProfile(_ root: Properties) -> Profile {
        let mac = (root["SPHardwareDataType"] as? [Properties])?.first ?? [:]
        let power = (root["SPPowerDataType"] as? [Properties])?.first { $0["_name"] as? String == "spbattery_information" } ?? [:]
        let health = power.dict("sppower_battery_health_info")
        let model = power.dict("sppower_battery_model_info")
        let raw = health["sppower_battery_health_maximum_capacity"] as? String
        let maximum = raw.flatMap { Int($0.filter(\.isNumber)) } ?? health.int("sppower_battery_health_maximum_capacity")
        return Profile(health: health["sppower_battery_health"] as? String,
                       maximum: maximum.flatMap { (0...100).contains($0) ? $0 : nil },
                       cycles: health.int("sppower_battery_cycle_count"),
                       firstUse: model["sppower_battery_health_first_use"] as? String,
                       manufactured: model["sppower_battery_health_manufacture_date"] as? String,
                       firmware: model["sppower_battery_firmware_version"] as? String,
                       model: mac["machine_name"] as? String, chip: mac["chip_type"] as? String)
    }
}
