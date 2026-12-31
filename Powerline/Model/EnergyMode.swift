import Foundation
import IOKit.ps

enum EnergyMode: Int, CaseIterable, Sendable {
    case automatic = 0, low, high
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .low: "Low Power"
        case .high: "High Power"
        }
    }
    var symbol: String {
        switch self {
        case .automatic: "gearshape"
        case .low: "leaf"
        case .high: "bolt.fill"
        }
    }
}

struct EnergySetting: Sendable, Equatable {
    enum Source: String, Sendable {
        case battery = "Battery Power", adapter = "AC Power"
        var flag: String { self == .battery ? "-b" : "-c" }
        var title: String { self == .battery ? "Battery" : "Power Adapter" }

        static func current() -> Source? {
            guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
                  let name = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return nil }
            return Source(rawValue: name as String)
        }
    }

    let source: Source
    let mode: EnergyMode
    let supportsHigh: Bool
    var choices: [EnergyMode] { supportsHigh ? EnergyMode.allCases : [.automatic, .low] }
    private var key: String { supportsHigh ? "powermode" : "lowpowermode" }

    static func parse(_ text: String, source: Source) -> Self? {
        // pmset exposes a three-way control on supported Macs and a
        // separate binary Low Power setting on the others.
        for line in text.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, ["powermode", "lowpowermode"].contains(fields[0]),
                  let raw = Int(fields[1]), let mode = EnergyMode(rawValue: raw) else { continue }
            let high = fields[0] == "powermode"
            guard high || mode != .high else { return nil }
            return Self(source: source, mode: mode, supportsHigh: high)
        }
        return nil
    }

    static func read() -> Self? {
        guard let source = Source.current() else { return nil }
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = ["-g"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        do {
            try task.run()
            let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
            task.waitUntilExit()
            guard task.terminationStatus == 0, source == Source.current() else { return nil }
            return parse(String(decoding: data, as: UTF8.self), source: source)
        } catch { return nil }
    }

    enum Failure: LocalizedError {
        case changed, cancelled, denied, verification

        var errorDescription: String? {
            switch self {
            case .changed: "The power source or mode changed. Review the current mode and try again."
            case .cancelled: "Energy Mode change cancelled."
            case .denied: "macOS couldn’t set this mode. Check Battery Settings."
            case .verification: "Couldn’t confirm this mode for the current power source. Check Battery Settings."
            }
        }
    }

    // All arguments are fixed by enums. Recheck the current source and
    // mode after authorization before writing only the selected profile.
    func command(for target: EnergyMode) -> String? {
        guard choices.contains(target), target != mode else { return nil }
        return "/usr/bin/pmset -g ps | /usr/bin/head -n 1 | /usr/bin/grep -Fq '\(source.rawValue)' && " +
            "/usr/bin/pmset -g | /usr/bin/grep -Eq '^[[:space:]]*\(key)[[:space:]]+\(mode.rawValue)[[:space:]]*$' && " +
            "/usr/bin/pmset \(source.flag) \(key) \(target.rawValue)"
    }

    @MainActor func apply(_ target: EnergyMode, read: () -> Self?, authorize: (String) throws -> Void) throws -> Self {
        guard let command = command(for: target), read() == self else { throw Failure.changed }
        try authorize(command)
        guard let new = read(), new.source == source, new.mode == target else { throw Failure.verification }
        return new
    }

    @MainActor func change(to target: EnergyMode) throws -> Self {
        guard !BatteryMenu.testing else { throw Failure.denied }
        return try apply(target, read: Self.read) { command in
            let code = "do shell script \"\(command)\" with administrator privileges"
            guard let script = NSAppleScript(source: code) else { throw Failure.denied }
            var error: NSDictionary?
            script.executeAndReturnError(&error)
            if let error {
                if (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue == -128 { throw Failure.cancelled }
                throw Failure.denied
            }
        }
    }
}
