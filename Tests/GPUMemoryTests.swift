import Foundation
import Metal
import Testing
@testable import Powerline

struct GPUMemoryTests {
    private let gb: UInt64 = 1_073_741_824
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func process(_ name: String, _ bytes: UInt64?, pid: Int32 = 42, start: UInt64 = 1) -> GPUProcess {
        GPUProcess(id: GPUProcessID(pid: pid, start: start), name: name, bytes: bytes)
    }

    private func snapshot(_ processes: [GPUProcess], _ selection: [GPUProcessID: Bool] = [:]) -> GPUMemory {
        GPUMemory(counters: GPUCounters(["In use system memory": gb, "Alloc system memory": gb * 12]),
                  processes: processes, overrides: selection)
    }

    private func sample(_ offset: Double, _ gpu: GPUMemory?, reset: Bool = false) -> Reading {
        var p = Power()
        p.gpu = gpu
        p.memory = MemorySample(total: 128, layout: nil, pressure: .normal, swap: nil, unified: true,
                                metal: 107.52, overrideMiB: 0)
        return Reading(p, at: base.addingTimeInterval(offset), newSegment: reset)
    }

    @Test func validatesDriverFieldsAndZeros() {
        let actual = GPUCounters(["In use system memory": 0, "In use system memory (driver)": 300, "Alloc system memory": gb * 7])
        #expect(actual.inUse == 0 && actual.allocated == gb * 7)
        #expect(GPUCounters(nil).inUse == nil)
        for value: Any in ["123", -10, Double.nan, 1.25, UInt64.max, false] {
            #expect(GPUCounters(["In use system memory": value]).inUse == nil)
        }
        #expect(GPUMemory.text(nil) == Format.missing)
        #expect(GPUMemory.text(0) == "0 GiB")
        #expect(GPUMemory.text(1_048_576) == "1 MiB")
        #expect(GPUMemory.share(10 * gb, of: 100) == 0.1)
        #expect(GPUMemory.share(20 * gb, of: 10) == 2)
        #expect(GPUMemory.share(gb, of: nil) == nil && GPUMemory.share(gb, of: 0) == nil)
    }

    @Test func ledgerRequiresAnExactNameAndUnit() {
        func field(_ s: String) -> [UInt8] { Array(s.utf8) + Array(repeating: 0, count: 32 - s.utf8.count) }
        let wrong = field("graphics_footprint_compressed") + field("physmem") + field("bytes")
        let right = field("graphics_footprint") + field("physmem") + field("bytes")
        #expect(GraphicsLedger.graphicsIndex(wrong + right, count: 2) == 1)
        #expect(GraphicsLedger.graphicsIndex(wrong, count: 1) == nil)
        #expect(GraphicsLedger.graphicsIndex(right, count: 2) == nil)
        #expect(GraphicsLedger.graphicsIndex(right, count: 513) == nil)
        #expect(GraphicsLedger.graphicsIndex(field("graphics_footprint") + field("physmem") + field("pages"), count: 1) == nil)
    }

    @Test func realMetalBufferProducesGraphicsCharge() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, let ledger = GraphicsLedger(),
              let before = ledger.bytes(pid: getpid()) else { return }
        let length = 64 * 1_048_576
        let buffer = try #require(device.makeBuffer(length: length, options: .storageModePrivate))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let blit = try #require(command.makeBlitCommandEncoder())
        blit.fill(buffer: buffer, range: 0..<length, value: 22)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        #expect(command.status == .completed)
        try withExtendedLifetime(buffer) {
            let after = try #require(ledger.bytes(pid: getpid()))
            #expect(after >= before + UInt64(length / 2))
        }
        #expect(ledger.bytes(pid: -1) == nil)
    }

    @Test func runnerMatchingAndManualOverrides() {
        let engine = process("chatter-engine", gb * 8)
        let llama = process("llama-server", gb * 24, pid: 43)
        let python = process("Python", gb * 15, pid: 44)
        let gui = process("Ollama", gb, pid: 45)
        let processes = [engine, llama, python, gui]
        let totals = snapshot(processes)
        #expect(totals.models == gb * 32 && totals.runners == 2)
        #expect(totals.inUse == gb && totals.allocated == gb * 12)
        let custom = snapshot(processes, [llama.id: false, python.id: true])
        #expect(custom.models == gb * 23 && custom.runners == 2)
        let replaced = process("Python", gb * 15, pid: 44, start: 5)
        #expect(snapshot([replaced], [python.id: true]).models == 0)
        #expect(process("ollama", 0).automatic)
        #expect(!process("ollama-notes", 0).automatic)
    }

    @Test func missingGraphicsIsNotAnIdleModel() {
        let missing = process("llama-cli", nil)
        let idle = process("chatter-engine", 0, pid: 54)
        #expect(snapshot([missing]).models == nil)
        #expect(snapshot([idle]).models == 0)
        #expect(snapshot([]).models == nil)
        let partial = snapshot([idle, missing])
        #expect(partial.models == nil && partial.unreadable == 1 && partial.runners == 2)
        #expect(snapshot([process("Xcode", gb)]).runners == 0)
    }

    @Test func graphicsTotalsGroupSeparatelyFromPhysicalMemory() throws {
        var metrics = UsageAccumulator()
        let app = AppIdentity(pid: 12, name: "Test", path: "/Applications/Test.app", visible: true)
        let counter = ProcessCounter(app: app, start: 1, nanojoules: 0, cpuSeconds: 0, footprint: gb,
                                     wakeups: 0, name: "Test", graphics: gb / 2)
        let report = metrics.update([12: counter, 13: counter], apps: [app], at: 1, total: 2)
        let row = try #require(report.apps.first)
        #expect(row.graphics == gb && row.bytes == gb * 2)
        #expect(Set(report.gpuProcesses.map(\.id.pid)) == [12,13])
        #expect(CSV.apps([row], date: base).contains(",graphics_bytes\r\n"))
    }

    @Test func preservesLoadUnloadAndPeaks() {
        let idle = snapshot([process("ollama", 0)])
        let running = snapshot([process("ollama", gb * 8)])
        let spike = snapshot([process("ollama", gb * 22)])
        let data = [sample(0, idle), sample(5, idle), sample(10, running),
                    sample(15, spike), sample(20, running), sample(25, idle)]
        var history = History()
        for row in data { _ = history.add(row) }
        #expect(history.archived == data)
        #expect(Series(history.archived, key: \.modelGraphicsGiB).maxValue == 22)
        #expect(Series(history.archived, key: \.gpuInUseGiB).maxValue == 1)
        #expect(Series(history.archived, key: \.gpuAllocatedGiB).maxValue == 12)
        let gap = [sample(0, running), sample(5, nil), sample(10, running), sample(15, idle, reset: true)]
        #expect(Series(gap, key: \.modelGraphicsGiB).points.map(\.segment) == [1, 2, 3])
    }

    @Test func oldRowsAndPrivateArchive() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LogStore(directory: directory)
        let old = sample(0, nil)
        let live = sample(5, snapshot([process("chatter-engine", gb * 8)]))
        for item in [old, live] { try await store.append(item) }
        let records = try await store.load(now: live.date)
        #expect(records == [old, live])
        let json = String(decoding: try JSONEncoder().encode(live), as: UTF8.self)
        #expect(!json.contains("chatter-engine") && !json.contains("pid"))
        let rows = CSV.power(records).components(separatedBy: "\r\n")
        #expect(rows[0].contains("gpu_in_use_GiB,gpu_allocated_GiB,model_graphics_GiB"))
        #expect(rows[1].hasSuffix(",,,,,,107.52"))
        #expect(rows[2].hasSuffix(",1.0,12.0,8.0,1,0,107.52"))
        #expect(rows[0].components(separatedBy: ",").count == rows[1].components(separatedBy: ",").count)
    }
}
