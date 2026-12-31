import Testing
import Foundation
@testable import Powerline

struct PowerTests {
    private func decode(_ r: Properties = [:], source: Properties = [:], adapter: Properties = [:], provider: String? = nil, profile: Profile = Profile(), seconds: Double? = nil) -> Power {
        PowerDecoder.decode(source: source, registry: r, adapter: adapter, provider: provider, profile: profile, secondsLeft: seconds)
    }

    @Test func chargingReference() {
        let p = decode(["ExternalConnected": true, "IsCharging": true, "CycleCount": 12,
                        "PowerTelemetryData": ["SystemPowerIn": 126600, "SystemLoad": 9800, "BatteryPower": 116800]],
                       source: ["Current Capacity": 34, "Max Capacity": 100, "Time to Full Charge": 84],
                       adapter: ["Watts": 140, "Voltage": 28000, "Current": 5000],
                       profile: Profile(health: "Good", maximum: 100))
        #expect(p.state == .charging)
        #expect(p.percent == 34)
        #expect(p.timeLabel == "1h 24m until full")
        #expect(p.condition == "Normal")
        #expect(p.cycles == 12)
        #expect(p.capacity == 100)
        #expect(p.adapterRating == 140)
        #expect(p.input == 126.6)
        #expect(p.battery == 116.8)
        #expect(p.system == 9.8)
        #expect(p.adapterCurrent == 5)
        #expect(p.adapterVoltage == 28)
        #expect(p.estimates.isEmpty)
    }

    @Test func signedCounters() {
        let p = decode(["ExternalConnected": false, "InstantAmperage": UInt64.max - 417, "Voltage": 12474,
                        "PowerTelemetryData": ["BatteryPower": UInt64.max - 5213, "SystemLoad": 5214]],
                       source: ["Time to Empty": 346], seconds: 34020)
        #expect(p.state == .discharging)
        #expect(p.battery == -5.214)
        #expect(p.system == 5.214)
        #expect(p.current == -0.418)
        #expect(p.voltage == 12.474)
        #expect(p.timeLabel == "9h 27m remaining")
        #expect(p.input == nil)
        #expect(p.adapterRating == nil)
    }

    @Test func signed32AndFallback() {
        let p = decode(["ExternalConnected": false, "Voltage": 12000, "Amperage": UInt32.max - 499])
        #expect(p.battery == -6)
        #expect(p.system == 6)
        #expect(p.estimates == ["battery", "system"])
    }

    @Test(arguments: [0, -1, 65535, 65534, 9999999])
    func noBogusTime(minutes: Int) {
        let p = decode(["ExternalConnected": true, "IsCharging": true, "AvgTimeToFull": minutes], source: ["Time to Full Charge": minutes])
        #expect(p.minutes == nil)
        #expect(decode(["ExternalConnected": false, "AvgTimeToEmpty": minutes], seconds: -1).minutes == nil)
    }

    @Test func connectedButIdle() {
        let p = decode(["ExternalConnected": true, "IsCharging": false], adapter: ["Watts": 96])
        #expect(p.state == .idle)
        #expect(p.input == nil)
        #expect(p.adapterRating == 96)
        #expect(p.battery == nil)
        #expect(p.minutes == nil)
        #expect(!p.activeBattery)
    }

    @Test func simultaneousSources() {
        let p = decode(["ExternalConnected": true, "PowerTelemetryData": ["BatteryPower": -6000, "SystemPowerIn": 30000]])
        #expect(p.state == .supplement)
        #expect(p.suppliesLoad)
        #expect(p.system == 36)
        #expect(p.estimates == ["system"])
    }

    @Test func fullAdapter() {
        let p = decode(["FullyCharged": true, "ExternalConnected": true, "PowerTelemetryData": ["BatteryPower": 0, "SystemLoad": 12500]])
        #expect(p.state == .full)
        #expect(p.battery == 0)
        #expect(p.input == 12.5)
        #expect(p.estimates == ["input"])
    }

    @Test func batteryAbsent() {
        let p = decode(source: ["Is Present": false], provider: "AC Power")
        #expect(p.state == .absent)
        #expect(p.percent == nil)
        #expect(p.external)
        #expect(p.system == nil)
    }

    @Test func profileAndFallback() {
        let data: Properties = ["SPHardwareDataType": [["machine_name": "MacBook Pro", "chip_type": "Test chip"]],
                                "SPPowerDataType": [["_name": "spbattery_information",
                                                     "sppower_battery_health_info": ["sppower_battery_health_maximum_capacity": "96%", "sppower_battery_cycle_count": 130, "sppower_battery_health": "Good"],
                                                     "sppower_battery_model_info": ["sppower_battery_health_first_use": "Oct 2025"]]]]
        let profile = Sensors.parseProfile(data)
        #expect(profile.maximum == 96)
        #expect(profile.firstUse == "Oct 2025")
        #expect(profile.cycles == 130)
        #expect(profile.model == "MacBook Pro")
        let r: Properties = ["BatteryData": ["FullChargeCapacity": 8800, "DesignCapacity": 8500]]
        #expect(decode(r).capacity == 100)
        #expect(decode(r).capacityEstimated)
        #expect(decode(r, profile: profile).capacity == 96)
        #expect(!decode(r, profile: profile).capacityEstimated)
    }

    @Test func publicFieldsOnly() {
        let p = decode(source: ["Current Capacity": 2050, "Max Capacity": 4100, "Is Charging": false,
                                "BatteryHealth": "Fair", "Temperature": 28, "Time to Empty": 33], provider: "Battery Power")
        #expect(p.percent == 50)
        #expect(p.condition == "Fair")
        #expect(p.celsius == 28)
        #expect(p.minutes == 33)
        #expect(p.state == .discharging)
        #expect(p.system == nil)
    }

    @Test func partialAndImpossibleReadings() {
        let p = decode(["ExternalConnected": false, "Temperature": 3134, "Voltage": -1, "CurrentCapacity": -1,
                        "PowerTelemetryData": ["SystemLoad": 99999999, "BatteryPower": -99999999]])
        #expect(p.celsius == 31.34)
        #expect(p.percent == nil)
        #expect(p.voltage == nil)
        #expect(p.system == nil)
        #expect(p.battery == nil)
    }

    @Test func missingExternalFlagAndNoBatteryMeter() {
        let p = decode(["PowerTelemetryData": ["SystemPowerIn": 0, "SystemVoltageIn": 20000,
                                                "SystemCurrentIn": 3000, "SystemLoad": 20000]],
                       source: ["Is Charging": true], adapter: ["Watts": 96])
        #expect(p.state == .charging)
        #expect(p.external)
        #expect(p.adapterRating == 96)
        #expect(p.input == 60)
        #expect(p.battery == 40)
        #expect(p.estimates == ["input", "battery"])
    }

    @Test func noSourceAndPartialDischarge() {
        #expect(decode().state == .unknown)
        let p = decode(["PowerTelemetryData": ["SystemLoad": 9500]], provider: "Battery Power")
        #expect(p.battery == -9.5)
        #expect(p.estimates == ["battery"])
    }

    @Test func connectedHardwareTelemetry() throws {
        let p = decode(["ExternalConnected": true, "IsCharging": true, "AvgTimeToFull": 75,
                        "AdapterDetails": ["AdapterVoltage": 20000, "Current": 4700, "Watts": 94, "Name": "140W USB-C Power Adapter"],
                        "PowerTelemetryData": ["SystemPowerIn": 82617, "BatteryPower": 66904, "SystemLoad": 15713,
                                               "SystemVoltageIn": 19708, "SystemCurrentIn": 4192,
                                               "WallEnergyEstimate": 25435, "SystemEnergyConsumed": 22949,
                                               "AdapterEfficiencyLoss": 2486]])
        #expect(p.adapterRating == 94)
        #expect(p.adapterVoltage == 20)
        #expect(p.adapterCurrent == 4.7)
        #expect(p.inputVoltage == 19.708)
        #expect(p.inputCurrent == 4.192)
        #expect(p.input == 82.617)
        #expect(p.battery == 66.904)
        #expect(p.system == 15.713)
        #expect(p.minutes == 75)
        let wall = try #require(p.wall)
        let loss = try #require(p.loss)
        #expect(abs(wall - 91.566) < 0.01)
        #expect(abs(loss - 8.949) < 0.01)
        #expect(abs((p.efficiency ?? 0) - 90.23) < 0.02)
    }

    @Test func rejectInconsistentEnergyCounters() {
        let p = decode(["ExternalConnected": true, "PowerTelemetryData":
                        ["SystemPowerIn": 73000, "WallEnergyEstimate": 22554,
                         "SystemEnergyConsumed": 20377, "AdapterEfficiencyLoss": 500]])
        #expect(p.wall == nil)
        #expect(p.loss == nil)
        #expect(p.efficiency == nil)
    }

    @Test func formats() {
        #expect(Format.duration(60) == "1h")
        #expect(Format.duration(42) == "42m")
        #expect(Format.watts(nil) == "—")
        #expect(Format.watts(0) == "0 W")
        #expect(Format.watts(0.062) == "62 mW")
    }
}
