import Foundation

enum ModelServer: String, Codable, CaseIterable, Identifiable, Sendable {
    case ollama = "Ollama", studio = "LM Studio", chatter = "Chatter"
    var id: Self { self }

    var port: UInt16 {
        switch self {
        case .ollama: 11434
        case .studio: 1234
        case .chatter: 18423
        }
    }

    var path: String {
        switch self {
        case .ollama: "/api/ps"
        case .studio: "/api/v1/models"
        case .chatter: "/v1/status"
        }
    }
}

/// A server instance, separate from the process counters in the power archive.
/// Only a server-reported GPU byte count belongs in gpuBytes.
struct LoadedModel: Identifiable, Equatable, Sendable {
    struct ID: Hashable, Codable, Sendable {
        let server: ModelServer
        let key: String
        let instance: String
    }
    let id: ID
    let name: String
    var quantization: String?
    var context: Int?
    var gpuBytes: UInt64?
    var totalBytes: UInt64?
    var fileBytes: UInt64?
    var parameters: String?
    var engine: String?

    var subtitle: String {
        var parts = [String]()
        if id.instance != name && !id.instance.isEmpty { parts.append(id.instance) }
        if let parameters { parts.append(parameters) }
        if let quantization { parts.append(quantization) }
        if let context { parts.append("\(context.formatted()) context") }
        if let totalBytes { parts.append("\(GPUMemory.text(totalBytes)) total") }
        if let fileBytes { parts.append("\(GPUMemory.text(fileBytes)) on disk") }
        return parts.joined(separator: "  ·  ")
    }
}

enum ModelStatus: Equatable, Sendable {
    case checking, off, ready([LoadedModel]), offline, auth, invalid, http(Int)
    var models: [LoadedModel] {
        if case .ready(let rows) = self { return rows }
        return []
    }
    var online: Bool {
        if case .ready = self { return true }
        return false
    }
    var label: String {
        switch self {
        case .checking: "Checking…"
        case .off: "Off"
        case .ready(let rows): rows.isEmpty ? "No models loaded" : "\(rows.count) loaded"
        case .offline: "Offline"
        case .auth: "Authorization required"
        case .invalid: "Unsupported response"
        case .http(let code): "HTTP \(code)"
        }
    }
}

enum ModelParser {
    // Ignore optional metadata of the wrong type, but never present a malformed
    // inventory as an empty server. An unloaded LM Studio file has zero instances.
    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String, value.utf8.count <= 2048 else { return nil }
        let normalized = value.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    private static func bytes(_ value: Any?) -> UInt64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              let result = UInt64(n.stringValue), result <= UInt64(Int64.max) else { return nil }
        return result
    }

    private static func context(_ value: Any?) -> Int? {
        guard let n = bytes(value), n > 0 else { return nil }
        return Int(exactly: n)
    }

    static func parse(_ data: Data, server: ModelServer, legacy: Bool = false) -> ModelStatus {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["error"] == nil else { return .invalid }
        var rows = [LoadedModel]()
        switch server {
        case .ollama:
            guard let models = json["models"] as? [[String: Any]] else { return .invalid }
            for m in models {
                guard let name = text(m["name"]) ?? text(m["model"]) else { return .invalid }
                let details = m["details"] as? [String: Any]
                let id = LoadedModel.ID(server: server, key: text(m["digest"]) ?? name, instance: name)
                rows.append(LoadedModel(id: id, name: name, quantization: text(details?["quantization_level"]),
                                        context: context(m["context_length"]), gpuBytes: bytes(m["size_vram"]),
                                        totalBytes: bytes(m["size"]), parameters: text(details?["parameter_size"])))
            }
        case .studio where legacy:
            guard let models = json["data"] as? [[String: Any]] else { return .invalid }
            for m in models {
                guard let state = text(m["state"]) else { return .invalid }
                guard state == "loaded" else { continue }
                guard let key = text(m["id"]) else { return .invalid }
                rows.append(LoadedModel(id: .init(server: server, key: key, instance: key), name: key,
                                        quantization: text(m["quantization"]), context: context(m["loaded_context_length"])))
            }
        case .studio:
            guard let models = json["models"] as? [[String: Any]] else { return .invalid }
            for m in models {
                guard let instances = m["loaded_instances"] as? [[String: Any]] else { return .invalid }
                for instance in instances {
                    guard let key = text(m["key"]), let id = text(instance["id"]) else { return .invalid }
                    let config = instance["config"] as? [String: Any]
                    let quantization = m["quantization"] as? [String: Any]
                    rows.append(LoadedModel(id: .init(server: server, key: key, instance: id), name: key,
                                            quantization: text(quantization?["name"]),
                                            context: context(config?["context_length"]),
                                            fileBytes: bytes(m["size_bytes"]), parameters: text(m["params_string"]),
                                            engine: text(instance["engine"])))
                }
            }
        case .chatter:
            guard text(json["app"]) == "Chatter", let family = text(json["speechModel"]),
                  let profiles = json["warmProfiles"] as? [String] else { return .invalid }
            for profile in profiles {
                guard let key = text(profile) else { return .invalid }
                let labels = ["fast": "0.6B Base 8-bit", "quality": "1.7B Base BF16",
                              "custom": "1.7B CustomVoice BF16", "design": "1.7B VoiceDesign BF16"]
                let name = family == "Qwen3-TTS" ? "\(family) \(labels[key] ?? key)" : family
                rows.append(LoadedModel(id: .init(server: server, key: family, instance: key), name: name))
            }
        }
        guard Set(rows.map(\.id)).count == rows.count else { return .invalid }
        return .ready(rows.sorted {
            if let left = $0.gpuBytes, let right = $1.gpuBytes, left != right { return left > right }
            if ($0.gpuBytes == nil) != ($1.gpuBytes == nil) { return $0.gpuBytes != nil }
            return ($0.name, $0.id.instance) < ($1.name, $1.id.instance)
        })
    }
}

extension GPUProcess {
    var modelServer: ModelServer? { Self.server(for: name) }

    static func server(for name: String) -> ModelServer? {
        switch name {
        case "llmworker", "llm-worker", "LM Studio Engine": .studio
        case "chatter-engine": .chatter
        case "ollama", "ollama_llama_server", "ollama_llama_ser": .ollama
        default: nil
        }
    }
}

/// A process footprint is displayed with its PID. It isn't an API measurement
/// and doesn't get added to the independent process-based GPU total.
struct ModelFootprints {
    var matches: [LoadedModel.ID: GPUProcessID] = [:]

    mutating func pair(_ row: LoadedModel, with pid: GPUProcessID?) {
        if let pid { matches = matches.filter { $0.value != pid } }
        matches[row.id] = pid
    }

    mutating func prune(models: [LoadedModel], workers: [GPUProcess]) {
        let active = Set(models.map(\.id)), live = Set(workers.map(\.id))
        matches = matches.filter { active.contains($0.key) && live.contains($0.value) }
    }

    func worker(for row: LoadedModel, models: [LoadedModel], workers: [GPUProcess]) -> GPUProcess? {
        guard row.gpuBytes == nil, row.id.server != .ollama else { return nil }
        if let selected = matches[row.id] { return workers.first { $0.id == selected } }
        let recognized = workers.filter { $0.modelServer == row.id.server }
        guard models.count == 1, models.first?.id == row.id, recognized.count == 1 else { return nil }
        return recognized.first
    }
}
