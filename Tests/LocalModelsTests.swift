import Foundation
import Testing
@testable import Powerline

struct LocalModelsTests {
    private func parse(_ input: String, _ server: ModelServer = .ollama) -> ModelStatus {
        ModelParser.parse(Data(input.utf8), server: server)
    }

    private let studio = """
    {"models":[
      {"key":"stored-only", "size_bytes":70000, "loaded_instances":[]},
      {"key":"org/vision", "size_bytes":5368709120,"params_string":"8B","quantization":{"name":"Q4"},
       "loaded_instances":[{"id":"camera","config":{"context_length":4096}},{"id":"desk","config":{"context_length":8192}}]},
      {"key":"org/embed","quantization":null,"loaded_instances":[{"id":"embed-a"}]}
    ]}
    """

    @Test func actualOffloadAndUnknownAndZeroAreDistinct() throws {
        let models = parse("""
        {"models":[
          {"name":"cpu","size_vram":0,"size":1500000000},
          {"name":"partial","size":12000000000,"size_vram":6442450944,"context_length":8192,
           "details":{"parameter_size":"14B","quantization_level":"Q4_K_M"}},
          {"model":"unknown","size":17179869184}
        ]}
        """).models
        #expect(models.map(\.name) == ["partial","cpu","unknown"])
        let row = try #require(models.first)
        #expect(row.gpuBytes == 6_442_450_944 && row.totalBytes == 12_000_000_000)
        #expect(row.context == 8192 && row.quantization == "Q4_K_M" && row.parameters == "14B")
        #expect(models[1].gpuBytes == 0)
        #expect(models[2].gpuBytes == nil)
        #expect(GPUMemory.share(row.gpuBytes, of: 96) == 0.0625)
    }

    @Test func missingVRAMNeverFallsBackToSize() {
        for raw in ["null", "-1", "true", "\"100\"", "0.5", "18446744073709551615"] {
            let result = parse("{\"models\":[{\"name\":\"bad\",\"size\":345,\"size_vram\":\(raw)}]}")
            #expect(result.online && result.models.first?.gpuBytes == nil)
        }
    }

    @Test func inventoryValidation() {
        for body in ["[]", "{}", "bad", #"{"models": [null]}"#, #"{"models":[{"name":"  "}]}"#,
                     #"{"error":"blocked","models":[]}"#, #"{"models":[{"name":"a"},{"name":"a"}]}"#] {
            #expect(parse(body) == .invalid)
        }
        #expect(parse(#"{"models":[]}"#) == .ready([]))
        #expect(parse(#"{"models":[]}"#, .studio) == .ready([]))
        #expect(parse(#"{"models":[{"key":"z"}]}"#, .studio) == .invalid)
    }

    @Test func studioDistinguishesLoadedInstancesAndDiskSize() throws {
        let models = parse(studio, .studio).models
        #expect(models.map(\.id.instance) == ["embed-a","camera","desk"])
        #expect(models.allSatisfy { $0.gpuBytes == nil && $0.totalBytes == nil })
        let row = try #require(models.first(where: { $0.id.instance == "camera" }))
        #expect(row.fileBytes == 5_368_709_120 && row.subtitle.contains("on disk"))
        #expect(row.context == 4096 && row.quantization == "Q4")
        #expect(models.last?.context == 8192)
    }

    @Test func sharedEngineIsNeverDivided() throws {
        let models = parse(#"{"app":"Chatter","speechModel":"Qwen3-TTS","warmProfiles":["fast","quality"],"engineFootprintBytes":12345}"#, .chatter).models
        let engine = GPUProcess(id: .init(pid: 17, start: 89), name: "chatter-engine", bytes: 4096)
        let model = try #require(models.first)
        #expect(model.name.contains("0.6B"))
        #expect(model.gpuBytes == nil)
        #expect(ModelFootprints().worker(for: model, models: models, workers: [engine]) == nil)
        #expect(ModelFootprints().worker(for: model, models: [model], workers: [engine])?.bytes == 4096)
    }

    @Test func conservativeWorkerMatchingAndPIDReuse() throws {
        let models = parse(studio, .studio).models
        let first = try #require(models.first)
        let second = try #require(models.last)
        let a = GPUProcess(id: .init(pid: 8, start: 10), name: "llmworker", bytes: 20)
        let b = GPUProcess(id: .init(pid: 9, start: 10), name: "llmworker", bytes: 30)
        let reused = GPUProcess(id: .init(pid: 8, start: 30), name: "llmworker", bytes: 50)
        var tracker = ModelFootprints()
        #expect(a.automatic)
        #expect(tracker.worker(for: first, models: [first], workers: [a])?.bytes == 20)
        #expect(tracker.worker(for: first, models: [first], workers: [a,b]) == nil)
        #expect(tracker.worker(for: first, models: models, workers: [a]) == nil)
        tracker.pair(first, with: a.id)
        #expect(tracker.worker(for: first, models: models, workers: [a,b])?.bytes == 20)
        tracker.pair(second, with: a.id)
        #expect(tracker.worker(for: first, models: models, workers: [a,b]) == nil)
        tracker.prune(models: models, workers: [reused,b])
        #expect(tracker.matches.isEmpty)
        tracker.pair(first, with: b.id)
        tracker.prune(models: [second], workers: [b])
        #expect(tracker.matches.isEmpty)
    }

    @Test func onlyLoopbackReadRequests() throws {
        for server in ModelServer.allCases {
            var c = ServerConnection(server)
            #expect(c.enabled == (server != .chatter))
            c.enabled = true
            c.token = "test-value"
            let request = try #require(c.request())
            #expect(request.url?.host == "127.0.0.1" && request.url?.port == Int(server.port))
            #expect(request.url?.path == server.path && request.httpMethod == "GET")
            #expect(request.httpBody == nil && request.url?.query == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == (server == .ollama ? nil : "Bearer test-value"))
            #expect((c.request(legacy: true) != nil) == (server == .studio))
            c.port = 0
            #expect(c.request() == nil)
            c.port = server.port
            c.token = "a\r\nb"
            #expect(c.request() == nil)
        }
    }

    @Test func sessionCredentialsExcludedFromPreferences() throws {
        let key = "com.mweingar.PowerlineTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        for server in [ModelServer.studio, .chatter] {
            var c = ServerConnection(server)
            c.token = UUID().uuidString
            c.enabled = true
            c.port = 49033
            c.savePreferences(defaults)
            let restored = ServerConnection(server, defaults: defaults)
            #expect(restored.port == c.port && restored.token.isEmpty)
            #expect(restored.enabled == (server == .studio))
            #expect(!String(describing: defaults.persistentDomain(forName: key)).contains(c.token))
        }
    }

    @Test func legacyStudioAndAuthorization() async {
        let result = await ModelClient.poll(ServerConnection(.studio)) { request in
            if request.url?.path == "/api/v1/models" { return (Data(), 404) }
            return (Data(#"{"data":[{"id":"a","state":"loaded"},{"id":"b","state":"not-loaded"}]}"#.utf8), 200)
        }
        #expect(result.models.map(\.name) == ["a"])
        let auth = await ModelClient.poll(ServerConnection(.studio)) { request in
            #expect(request.url?.path == "/api/v1/models")
            return (Data(), 401)
        }
        #expect(auth == .auth)
        let off = await ModelClient.poll(ServerConnection(.chatter)) { _ in
            Issue.record("Disabled source requested a URL")
            return (Data(), 200)
        }
        #expect(off == .off)
    }

    private actor Queue {
        var results = [#"{"models":[{"name":"model-a","size_vram":30}]}"#, #"{"models":[]}"#,
                       #"{"models":[{"name":"model-b","size_vram":40}]}"#]
        func get() throws -> (Data, Int) {
            guard !results.isEmpty else { throw URLError(.cannotConnectToHost) }
            return (Data(results.removeFirst().utf8), 200)
        }
    }

    @Test @MainActor func unloadAndDisconnectClearRows() async throws {
        let replies = Queue()
        let directory = ModelDirectory(defaults: nil, fetch: { _ in try await replies.get() })
        for names in [["model-a"], [], ["model-b"], []] {
            let previous = directory.updated[.ollama]
            directory.refresh(.ollama, force: true)
            for _ in 0..<100 where directory.updated[.ollama] == previous { try await Task.sleep(for: .milliseconds(2)) }
            #expect(directory.updated[.ollama] != previous)
            #expect(directory.models.map(\.name) == names)
        }
        #expect(directory.status(.ollama) == .offline)
    }

    @Test @MainActor func lateResponseCannotRepopulateDisabledSource() async throws {
        let directory = ModelDirectory(defaults: nil, fetch: { _ in
            try? await Task.sleep(for: .milliseconds(40))
            return (Data(#"{"models":[{"name":"expired"}]}"#.utf8), 200)
        })
        directory.refresh(.ollama, force: true)
        try await Task.sleep(for: .milliseconds(5))
        var c = ServerConnection(.ollama)
        c.enabled = false
        directory.configure(c)
        try await Task.sleep(for: .milliseconds(65))
        #expect(directory.status(.ollama) == .off && directory.models.isEmpty)
    }
}
