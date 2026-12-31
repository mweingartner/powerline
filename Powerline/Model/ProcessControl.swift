import Foundation
import Darwin

/// Freeze the exact group the user saw. Refreshes, sorting and helper
/// relaunches must never add processes to a pending confirmation.
struct KillRequest: Sendable {
    let name: String
    let isApp: Bool
    let members: [Contribution]

    init(row: Usage) {
        name = row.app.name
        isApp = row.app.visible
        members = row.processes.sorted { $0.id < $1.id }
    }

    init(process: Contribution) {
        name = process.name
        isApp = false
        members = [process]
    }

    var action: String { isApp ? "Kill App" : "Kill Process" }
    var canKill: Bool {
        !members.isEmpty && members.allSatisfy { $0.id > 1 && $0.id != getpid() }
    }

    var warning: String {
        let ids = members.prefix(6).map { String($0.id) }.joined(separator: ", ") + (members.count > 6 ? ", …" : "")
        let scope = members.count == 1 ? "PID \(ids)" : "\(members.count) processes in this app group, including helpers (PIDs \(ids))"
        return "This will immediately stop \(scope). Unsaved changes may be lost."
    }

    struct Report: Sendable {
        var sent = 0
        var exited = 0
        var errors: [String] = []

        var detail: String {
            var lines = [String]()
            if sent > 0 { lines.append("Kill signal sent to \(sent) \(sent == 1 ? "process" : "processes").") }
            if exited > 0 { lines.append("\(exited) already exited.") }
            lines += errors.prefix(3)
            if errors.count > 3 { lines.append("Plus \(errors.count - 3) other failures.") }
            return lines.joined(separator: "\n")
        }
    }

    func perform() -> Report {
        var result = Report()
        guard canKill else {
            result.errors.append("Powerline cannot kill itself or the system launch process.")
            return result
        }
        for member in members {
            switch Self.stop(member) {
            case 0: result.sent += 1
            case ESRCH: result.exited += 1
            case let error:
                let reason = switch error {
                case EPERM, EACCES: "macOS denied permission."
                case ESTALE: "Couldn’t verify the original process. Refresh and try again."
                default: String(cString: strerror(error))
                }
                result.errors.append("\(member.name) (PID \(member.id)) — \(reason)")
            }
        }
        return result
    }

    private static func stop(_ member: Contribution) -> Int32 {
        guard let start = member.start, start > 0 else { return ESTALE }
        let pid = member.id
        // Bind the signal to this task's audit token. Even if the PID is reused
        // between our final time check and delivery, a replacement is safe.
        var task = mach_port_name_t()
        guard task_name_for_pid(mach_task_self_, pid, &task) == KERN_SUCCESS else {
            return Darwin.kill(pid, 0) == -1 && errno == ESRCH ? ESRCH : EPERM
        }
        defer { mach_port_deallocate(mach_task_self_, task) }
        var token = audit_token_t()
        let capacity = MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(task, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        guard status == KERN_SUCCESS, count == capacity,
              ProcessSampler.resources(pid)?.ri_proc_start_abstime == start else { return ESTALE }
        return proc_signal_with_audittoken(&token, SIGKILL)
    }
}
