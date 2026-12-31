import Foundation

enum LimitRisk: Equatable {
    case standard, caution, high

    init(total: Double, proposed: Double) {
        let left = total - proposed
        if left <= max(8, total / 16) { self = .high }
        else if left <= max(16, total / 8) { self = .caution }
        else { self = .standard }
    }

    var message: String {
        switch self {
        case .standard: "If fully used, this limit leaves room for macOS and other apps. Actual demand varies."
        case .caution: "Limited headroom. Heavy use can increase memory pressure and swap."
        case .high: "Very little headroom. Heavy use can make this Mac unresponsive or force apps to quit."
        }
    }
}

enum LimitError: LocalizedError, Equatable {
    case invalid, stale, denied, cancelled, verification, testing

    var errorDescription: String? {
        switch self {
        case .invalid: "The selected limit is unavailable on this Mac."
        case .stale: "The system setting changed. Review the latest value before trying again."
        case .denied: "macOS did not authorize or accept the change. Check the active limit."
        case .cancelled: "Authorization was cancelled."
        case .verification: "The requested value couldn’t be verified. Check the active setting before continuing."
        case .testing: "System changes are disabled during tests."
        }
    }
}

// Only a validated integer or an explicit restore can reach the privileged command.
// No user-entered command, parameters, path, or password is accepted.
struct LimitChange: Identifiable, Equatable {
    let id = UUID()
    let original: MemorySample
    let targetMiB: Int
    var restoring: Bool { targetMiB == 0 }
    var targetGiB: Double { Double(targetMiB) / 1024 }

    init?(original: MemorySample, customGiB: Int?) {
        guard let range = original.customRange, let current = original.overrideMiB else { return nil }
        if let customGiB {
            guard range.contains(customGiB), customGiB * 1024 != current else { return nil }
            targetMiB = customGiB * 1024
        } else {
            guard current > 0 else { return nil }
            targetMiB = 0
        }
        self.original = original
    }

    var script: String {
        // Check again after authentication so a stale confirmation cannot silently
        // replace a setting changed from another app while the prompt was open.
        let key = MemorySensor.limitKey
        let command = "test $(/usr/sbin/sysctl -n \(key)) = \(original.overrideMiB ?? -1) && /usr/sbin/sysctl -w \(key)=\(targetMiB)"
        return "do shell script \"\(command)\" with administrator privileges"
    }

    @MainActor
    func apply(read: () -> MemorySample, authorize: (LimitChange) throws -> Void) throws -> MemorySample {
        let fresh = read()
        guard fresh.total == original.total, fresh.overrideMiB == original.overrideMiB,
              LimitChange(original: fresh, customGiB: restoring ? nil : targetMiB / 1024) != nil else {
            throw LimitError.stale
        }
        try authorize(self)
        let result = read()
        guard result.overrideMiB == targetMiB else { throw LimitError.verification }
        return result
    }

    @MainActor
    static func authorize(_ change: LimitChange) throws {
        let process = ProcessInfo.processInfo
        guard process.environment["XCTestConfigurationFilePath"] == nil,
              !process.arguments.contains("-UITest") else { throw LimitError.testing }
        guard let script = NSAppleScript(source: change.script) else { throw LimitError.denied }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        if let error {
            if (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue == -128 { throw LimitError.cancelled }
            throw LimitError.denied
        }
    }
}
