import Foundation
import Testing
@testable import Powerline

struct ProcessControlTests {
    private func makeChild() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["25"]
        try process.run()
        return process
    }

    private func sample(_ process: Process) throws -> Contribution {
        var sampler = ProcessSampler()
        let report = sampler.read(apps: [], reset: true)
        return try #require(report.rows.flatMap(\.processes).first { $0.id == process.processIdentifier })
    }

    @Test func cannotSignalSelfOrAProcessGroup() {
        for pid: Int32 in [-1, 0, 1, getpid()] {
            let member = Contribution(id: pid, name: "Protected", watts: nil, cpu: nil, bytes: nil, wakes: nil, start: 1)
            let request = KillRequest(process: member)
            #expect(!request.canKill)
            #expect(request.perform().sent == 0)
            #expect(request.perform().errors.count == 1)
        }
    }

    @Test func noSignalForUnverifiedOrRecycledPID() throws {
        let child = try makeChild()
        defer { if child.isRunning { child.terminate() } }
        var row = try sample(child)
        let start = try #require(row.start)
        #expect(start > 0)
        for invalid: UInt64? in [nil, 0, start + 1] {
            row.start = invalid
            let result = KillRequest(process: row).perform()
            #expect(result.errors.count == 1 && result.sent == 0 && result.exited == 0)
            #expect(child.isRunning)
        }
    }

    @Test func exitedWhileConfirming() throws {
        let child = try makeChild()
        defer { if child.isRunning { child.terminate() } }
        let request = KillRequest(process: try sample(child))
        child.terminate()
        child.waitUntilExit()
        let result = request.perform()
        #expect(result.sent == 0 && result.exited == 1 && result.errors.isEmpty)
    }

    @Test func killsOnlyConfirmedMembers() throws {
        let first = try makeChild()
        defer { if first.isRunning { first.terminate() } }
        let second = try makeChild()
        defer { if second.isRunning { second.terminate() } }
        let newer = try makeChild()
        defer { if newer.isRunning { newer.terminate() } }
        let app = AppIdentity(pid: first.processIdentifier, name: "Group", path: "/tmp/Group.app", visible: true)
        var group = Usage(id: app.group, app: app)
        group.add(try sample(first))
        group.add(try sample(second))
        let request = KillRequest(row: group)
        group.add(try sample(newer))
        #expect(request.action == "Kill App")
        #expect(request.warning.contains("2 processes"))
        let result = request.perform()
        try #require(result.sent == 2 && result.errors.isEmpty, "\(result.detail)")
        first.waitUntilExit()
        second.waitUntilExit()
        #expect(first.terminationStatus == SIGKILL && second.terminationStatus == SIGKILL)
        #expect(newer.isRunning)
    }

    @Test func partialGroupFailureIsReported() throws {
        let child = try makeChild()
        defer { if child.isRunning { child.terminate() } }
        let exit = try makeChild()
        defer { if exit.isRunning { exit.terminate() } }
        let app = AppIdentity(pid: child.processIdentifier, name: "Group", path: "/tmp/Group.app", visible: true)
        var group = Usage(id: app.group, app: app)
        group.add(try sample(child))
        var unverified = try sample(exit)
        unverified.start = nil
        group.add(unverified)
        let result = KillRequest(row: group).perform()
        try #require(result.sent == 1 && result.errors.count == 1)
        #expect(result.detail.contains(String(exit.processIdentifier)))
        child.waitUntilExit()
        #expect(child.terminationStatus == SIGKILL && exit.isRunning)
    }
}
