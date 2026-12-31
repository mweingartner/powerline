import Foundation
import Observation

struct ServerConnection: Equatable, Sendable {
    let server: ModelServer
    var enabled: Bool
    var port: UInt16
    var token = ""

    init(_ server: ModelServer, defaults: UserDefaults? = nil) {
        self.server = server
        let stored = defaults?.integer(forKey: "\(server.rawValue)Port") ?? 0
        port = stored > 0 ? UInt16(exactly: stored) ?? server.port : server.port
        enabled = server != .chatter && defaults?.bool(forKey: "\(server.rawValue)Disabled") != true
    }

    func savePreferences(_ defaults: UserDefaults) {
        defaults.set(Int(port), forKey: "\(server.rawValue)Port")
        if server != .chatter { defaults.set(!enabled, forKey: "\(server.rawValue)Disabled") }
    }

    func request(legacy: Bool = false) -> URLRequest? {
        guard enabled, port > 0, !legacy || server == .studio,
              server != .chatter || !token.isEmpty,
              token.utf8.count <= 4096, token.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        let path = legacy ? "/api/v0/models" : server.path
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if server != .ollama && !token.isEmpty {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        return request
    }
}

private final class LocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        (.rejectProtectionSpace, nil)
    }
}

enum ModelClient {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                                            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 3
        return URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
    }()

    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)

    private static func get(_ request: URLRequest) async throws -> (Data, Int) {
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        defer { stream.task.cancel() }
        guard http.statusCode == 200 else { return (Data(), http.statusCode) }
        let limit = 4 * 1024 * 1024
        guard response.expectedContentLength <= limit else { return (Data(), 413) }
        var data = Data()
        for try await byte in stream {
            guard data.count < limit else { return (Data(), 413) }
            data.append(byte)
        }
        return (data, http.statusCode)
    }

    static func poll(_ connection: ServerConnection, fetch: Fetch = get) async -> ModelStatus {
        guard connection.enabled else { return .off }
        do {
            for legacy in [false, true] {
                try Task.checkCancellation()
                guard let request = connection.request(legacy: legacy) else { return .invalid }
                let (data, code) = try await fetch(request)
                if code == 401 || code == 403 { return .auth }
                let status: ModelStatus = code == 200
                    ? ModelParser.parse(data, server: connection.server, legacy: legacy) : .http(code)
                // Old versions can return a JSON error with HTTP 200 for unknown endpoints.
                if !legacy && connection.server == .studio && (code == 404 || status == .invalid) { continue }
                return status
            }
            return .invalid
        } catch { return .offline }
    }
}

@MainActor @Observable final class ModelDirectory {
    private(set) var connections: [ModelServer: ServerConnection] = [:]
    private(set) var statuses: [ModelServer: ModelStatus] = [:]
    private(set) var updated: [ModelServer: Date] = [:]
    private(set) var footprints = ModelFootprints()
    // Delivered only for new replies and connection changes, never for a cached poll.
    @ObservationIgnored var observed: ((ModelServer, ModelStatus, Date) -> Void)?
    @ObservationIgnored private var tasks: [ModelServer: Task<Void, Never>] = [:]
    @ObservationIgnored private let testing: Bool
    @ObservationIgnored private let fetch: ModelClient.Fetch?
    @ObservationIgnored private let defaults: UserDefaults?

    init(testing: Bool = false, defaults: UserDefaults? = .standard, fetch: ModelClient.Fetch? = nil) {
        self.testing = testing
        self.defaults = testing ? nil : defaults
        self.fetch = fetch
        for server in ModelServer.allCases {
            let connection = ServerConnection(server, defaults: self.defaults)
            connections[server] = connection
            statuses[server] = connection.enabled ? .checking : .off
            #if DEBUG
            if testing {
                if let fixture = ProcessInfo.processInfo.environment["POWERLINE_\(server.rawValue.uppercased().replacingOccurrences(of: " ", with: "_"))"] {
                    statuses[server] = ModelParser.parse(Data(fixture.utf8), server: server)
                } else if connection.enabled { statuses[server] = .offline }
            }
            #endif
        }
    }

    func status(_ server: ModelServer) -> ModelStatus { statuses[server] ?? .off }
    var models: [LoadedModel] { ModelServer.allCases.flatMap { status($0).models } }

    func configure(_ connection: ServerConnection) {
        let server = connection.server
        tasks.removeValue(forKey: server)?.cancel()
        if let defaults { connection.savePreferences(defaults) }
        connections[server] = connection
        statuses[server] = connection.enabled ? .checking : .off
        updated[server] = nil
        observed?(server, status(server), Date())
        footprints.matches = footprints.matches.filter { $0.key.server != server }
        refresh(server, force: true)
    }

    func pair(_ model: LoadedModel, with worker: GPUProcessID?) {
        footprints.pair(model, with: worker)
    }

    func cancel() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }

    func refresh(_ server: ModelServer, force: Bool) {
        guard !testing, tasks[server] == nil, let connection = connections[server], connection.enabled else { return }
        if !force, let last = updated[server] {
            let status = status(server)
            if status == .auth || -last.timeIntervalSinceNow < (status.online ? 1.5 : 20) { return }
        }
        tasks[server] = Task { [weak self, fetch] in
            let result: ModelStatus
            if let fetch { result = await ModelClient.poll(connection, fetch: fetch) }
            else { result = await ModelClient.poll(connection) }
            guard let self, !Task.isCancelled else { return }
            tasks[server] = nil
            statuses[server] = result
            let now = Date()
            updated[server] = now
            let ids = Set(result.models.map(\.id))
            footprints.matches = footprints.matches.filter { $0.key.server != server || ids.contains($0.key) }
            observed?(server, result, now)
        }
    }

    #if DEBUG
    @ObservationIgnored private var fixtureIndex = 0
    #endif

    // Share in-flight requests with the live panels. Never let a slow or
    // unavailable local server stall the sensor loop for a network timeout.
    func recordingInput() async -> SessionModelInput {
        #if DEBUG
        if testing, let input = ProcessInfo.processInfo.environment["POWERLINE_SESSION_OLLAMA"],
           let samples = try? JSONDecoder().decode([String].self, from: Data(input.utf8)), !samples.isEmpty {
            statuses[.ollama] = ModelParser.parse(Data(samples[min(samples.count - 1, fixtureIndex)].utf8), server: .ollama)
            fixtureIndex += 1
        }
        #endif
        if !testing {
            for server in ModelServer.allCases where connections[server]?.enabled == true {
                let last = updated[server].map { -$0.timeIntervalSinceNow } ?? .infinity
                let status = status(server)
                guard status != .auth, last < 0 || last >= (status.online ? 0.3 : 3) else { continue }
                refresh(server, force: true)
            }
            let deadline = ContinuousClock.now + .milliseconds(150)
            while !tasks.isEmpty && ContinuousClock.now < deadline && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        var result = SessionModelInput(footprints: footprints, readProcesses: !testing)
        for server in ModelServer.allCases {
            guard connections[server]?.enabled == true, case .ready(let models) = status(server) else { continue }
            guard testing || updated[server].map({ (0...1.5).contains(-$0.timeIntervalSinceNow) }) == true else { continue }
            result.inventories[server] = models
            if !testing, server != .chatter, !models.isEmpty { result.ratePorts[server] = connections[server]?.port }
        }
        return result
    }

    // Local Models can stay open even with a 30-second sensor interval.
    // Reuse existing requests, including any in flight for recordings.
    func liveInput() -> (models: SessionModelInput, ports: [ModelServer: UInt16]) {
        var ports = [ModelServer: UInt16]()
        var result = SessionModelInput(readProcesses: false)
        for (server, connection) in connections where connection.enabled {
            let state = status(server)
            let age = updated[server].map { -$0.timeIntervalSinceNow } ?? .infinity
            if state != .auth && (age < 0 || age >= (state.online ? 0.9 : 5)) {
                refresh(server, force: true)
            }
            if case .ready(let models) = state, testing || (0...3).contains(age) {
                result.inventories[server] = models
                if connection.port == server.port { result.performanceLogs.insert(server) }
                if !testing, !models.isEmpty, server != .chatter { ports[server] = connection.port }
            }
        }
        return (result, ports)
    }

    func sample(workers: [GPUProcess], force: Bool = false) {
        if !footprints.matches.isEmpty { footprints.prune(models: models, workers: workers) }
        for server in ModelServer.allCases { refresh(server, force: force) }
    }
}
