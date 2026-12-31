import SwiftUI

private extension ModelServer {
    var tint: Color {
        switch self {
        case .ollama: .load
        case .studio: .input
        case .chatter: .charge
        }
    }

    var symbol: String {
        switch self {
        case .ollama: "cube"
        case .studio: "square.stack.3d.up"
        case .chatter: "waveform"
        }
    }
}

struct ModelPreview: View {
    let monitor: Monitor

    var body: some View {
        let rows = monitor.directory.models
        Button {
            monitor.page = .models
        } label: {
            VStack(spacing: 8) {
                Divider()
                ForEach(rows.prefix(2)) { row in
                    let worker = monitor.worker(row)
                    HStack(spacing: 9) {
                        Image(systemName: row.id.server.symbol).foregroundStyle(row.id.server.tint).frame(width: 15)
                        Text(row.id.server.rawValue).foregroundStyle(.secondary).frame(width: 66, alignment: .leading)
                        Text(row.id.instance == row.name ? row.name : "\(row.name) · \(row.id.instance)")
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(row.gpuBytes != nil ? "GPU" : worker?.bytes != nil ? "Worker GPU" : "GPU unreported")
                            .foregroundStyle(.secondary)
                        if let bytes = row.gpuBytes ?? worker?.bytes {
                            Text(GPUMemory.text(bytes)).fontWeight(.semibold).monospacedDigit()
                        }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }.font(.callout)
                }
                if rows.count > 2 { Text("Show all \(rows.count) models").foregroundStyle(.tint).font(.callout) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("modelPreview")
    }
}

struct LocalModelsView: View {
    let monitor: Monitor
    @State private var edit: ModelServer?
    @State private var runners = false
    @Environment(\.colorScheme) private var scheme
    @AppStorage("disableLiveInference") private var disableLive = false
    @State private var showRates = false
    @State private var readings = [LoadedModel.ID: LiveReading]()
    private var monitoring: Bool { !monitor.paused && !disableLive }

    private func observeRates() async {
        readings = [:]
        guard monitoring else { return }
        let sensor = monitor.liveInference()
        while !Task.isCancelled {
            let (input, ports) = monitor.directory.liveInput()
            let shared = ports.isEmpty ? nil : await monitor.sessions.automaticRates()
            let result = await sensor.poll(inventory: input.snapshot(workers: []), logs: input.performanceLogs,
                                           models: input.inventories.values.flatMap { $0 }, ports: ports, recording: shared)
            guard !Task.isCancelled else { return }
            if readings != result { readings = result }
            do { try await Task.sleep(for: .milliseconds(250), tolerance: .milliseconds(25)) }
            catch { return }
        }
    }

    var body: some View {
        let directory = monitor.directory
        let online = ModelServer.allCases.filter { directory.status($0).online }.count
        let rows = directory.models
        let budget = monitor.power.memory?.activeLimit
        let active = rows.count { (readings[$0.id]?.phase ?? .loaded) != .loaded }
        VStack(spacing: 16) {
            Panel {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 13).fill(Color.input.opacity(0.13))
                        Image(systemName: "cube.transparent").font(.system(size: 26)).foregroundStyle(Color.input)
                    }.frame(width: 51, height: 51)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(online == 0 ? "Local model servers" : rows.count == 1 ? "1 loaded model" : "\(rows.count) loaded models")
                            .font(.system(size: 21, weight: .semibold))
                        HStack(spacing: 6) {
                            Text(online == 1 ? "1 server reporting" : "\(online) servers reporting")
                            if monitoring && active > 0 {
                                Text("·")
                                Text("\(active) active").fontWeight(.medium).foregroundStyle(Color.liveOutput(scheme))
                            }
                        }.foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("GPU budget").foregroundStyle(.secondary).font(.callout)
                        Text(RAM.text(budget, digits: 2)).font(.system(size: 18, weight: .semibold, design: .rounded))
                    }
                    Button("Memory", systemImage: "chevron.right") { monitor.page = .memory }
                        .labelStyle(.iconOnly).buttonStyle(.plain).help("Review the GPU memory budget")
                    Divider().frame(height: 34)
                    Button(disableLive ? "Live rates off" : "Live rates", systemImage: "waveform") { showRates = true }
                        .accessibilityIdentifier("liveRatesInfo")
                        .popover(isPresented: $showRates) { LiveRatesHelp(disabled: $disableLive) }
                    Button("History", systemImage: "chart.xyaxis.line") { monitor.showModelHistory() }
                        .accessibilityIdentifier("allModelHistory").help("Show recorded loads, unloads and GPU memory")
                }
            }
            ForEach(ModelServer.allCases) { server in
                if server != .chatter || directory.status(server) != .off || !monitor.workers(server).isEmpty {
                    ServerPanel(server: server, monitor: monitor, readings: monitoring ? readings : nil) { edit = server }
                }
            }
            Panel {
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        SectionTitle("Runner footprints")
                        Button("Choose Runners", systemImage: "slider.horizontal.3") { runners = true }
                            .popover(isPresented: $runners) { RunnerPicker(monitor: monitor) }
                    }
                    let active = monitor.report.gpuProcesses.filter {
                        $0.included(monitor.runnerOverrides) && $0.bytes != 0
                    }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
                    ForEach(active) { process in
                        HStack {
                            Text(process.name).lineLimit(1).truncationMode(.middle)
                            Text("PID \(String(process.id.pid))").font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Text(GPUMemory.text(process.bytes)).monospacedDigit().fontWeight(.medium)
                        }
                    }
                    if active.isEmpty { Text("No selected runners with GPU memory.").foregroundStyle(.secondary) }
                    Text("These are the process readings used in Overview and History. They include buffers and caches and may overlap the model figures above.").font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Label(monitor.recordModels ? "Model names stay in local History for seven days and are excluded from CSV." : "Model history is off. Enable it in Settings to record model names and GPU memory.", systemImage: "lock")
                Spacer()
                if directory.status(.chatter) == .off && monitor.workers(.chatter).isEmpty {
                    Button("Connect Chatter…") { edit = .chatter }.buttonStyle(.link).disabled(monitor.paused)
                }
            }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 5)
        }
        .task(id: monitoring) { await observeRates() }
        .sheet(item: $edit) { server in
            if let connection = directory.connections[server] {
                ConnectionEditor(connection: connection, monitor: monitor)
            }
        }
    }
}

private struct ServerPanel: View {
    let server: ModelServer
    let monitor: Monitor
    let readings: [LoadedModel.ID: LiveReading]?
    let configure: () -> Void

    private func message(_ status: ModelStatus) -> String? {
        switch status {
        case .off: return server == .chatter ? "Connect with a session token to see warm speech profiles." : "Enable this server to check for loaded models."
        case .offline:
            return server == .studio ? "Start LM Studio’s local server in Developer or check the port." : "Start \(server.rawValue) or check the local server port."
        case .auth: return server == .ollama ? "Ollama denied access. Check that the port points to the local API." : "Check the API token in Connection. Powerline keeps it only for this session."
        case .http, .invalid: return "Check the server version and port. This endpoint didn’t return a supported model list."
        case .checking, .ready: return nil
        }
    }

    var body: some View {
        let directory = monitor.directory
        let status = directory.status(server)
        let models = status.models
        let port = directory.connections[server]?.port ?? server.port
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 9) {
                    Image(systemName: server.symbol).foregroundStyle(server.tint).font(.title3)
                    Text(server.rawValue).font(.system(size: 16, weight: .semibold))
                    Text("127.0.0.1:\(String(port))").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Circle().fill(status.online ? Color.charge : status == .auth ? Color.orange : Color.secondary.opacity(0.5))
                        .frame(width: 7, height: 7)
                    Text(status.label).font(.callout).foregroundStyle(.secondary)
                        .accessibilityIdentifier("status-\(server.rawValue)")
                    Button("Connection", systemImage: "gearshape", action: configure)
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Configure \(server.rawValue)").disabled(monitor.paused)
                        .accessibilityIdentifier("connection-\(server.rawValue)")
                }
                if let detail = message(status) {
                    Text(detail).foregroundStyle(.secondary).font(.callout)
                }
                ForEach(models) { row in
                    Divider()
                    ModelRow(model: row, monitor: monitor, reading: readings.map { $0[row.id] ?? LiveReading() })
                }
                if !models.isEmpty {
                    Text(footnote).foregroundStyle(.secondary).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .help(directory.updated[server].map { "Last checked \($0.formatted(date: .omitted, time: .standard))" } ?? server.rawValue)
    }

    private var footnote: String {
        switch server {
        case .ollama: "Ollama reports GPU bytes for each loaded model. A dash means the server omitted this reading."
        case .studio: "LM Studio reports loaded instances and file sizes. A worker’s GPU footprint appears when one instance matches one worker. For other cases, use Choose Runners to include a process and pair it by PID."
        case .chatter: "Chatter profiles share one engine. With several profiles loaded, the combined GPU reading appears under Runner footprints."
        }
    }
}

private struct ModelRow: View {
    let model: LoadedModel
    let monitor: Monitor
    let reading: LiveReading?
    var body: some View {
        let worker = monitor.worker(model)
        let server = model.id.server
        let workers = monitor.workers(server)
        let bytes = model.gpuBytes ?? worker?.bytes
        let share = GPUMemory.share(bytes, of: monitor.power.memory?.activeLimit)
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.name).font(.headline).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                    .help(model.name)
                if !model.subtitle.isEmpty {
                    Text(model.subtitle).font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if let reading {
                    LiveActivityRow(reading: reading, instance: model.id.instance)
                        .padding(.top, 3)
                }
                if server == .studio && !workers.isEmpty && (workers.count > 1 || worker == nil || monitor.directory.footprints.matches[model.id] != nil) {
                    Menu {
                        Button("Clear selection") { monitor.directory.pair(model, with: nil) }
                        ForEach(workers) { candidate in
                            let taken = monitor.directory.footprints.matches.contains { $0.key != model.id && $0.value == candidate.id }
                            Button("\(candidate.name) • PID \(String(candidate.id.pid)) • \(GPUMemory.text(candidate.bytes))\(taken ? " • paired" : "")") {
                                monitor.directory.pair(model, with: candidate.id)
                            }.disabled(taken)
                        }
                    } label: {
                        Text(worker == nil ? "Choose worker" : "Change worker")
                    }.fixedSize().controlSize(.small).disabled(monitor.paused)
                }
            }
            Spacer(minLength: 0)
            if let share {
                VStack(alignment: .trailing, spacing: 6) {
                    Text("\(GPUMemory.percent(share)) of budget").monospacedDigit().font(.callout).foregroundStyle(.secondary)
                    ProgressView(value: min(1, share)).tint(share > 1 ? Color.orange : server.tint)
                }.frame(width: 137)
            }
            VStack(alignment: .trailing, spacing: 4) {
                Text(GPUMemory.text(bytes)).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(worker.map { "Worker PID \(String($0.id.pid))" } ?? (bytes == nil ? "GPU unreported" : "GPU memory"))
                    .font(.callout).foregroundStyle(.secondary)
            }.frame(minWidth: 113, alignment: .trailing)
            Button("Show model history", systemImage: "chart.xyaxis.line") {
                monitor.showModelHistory(model.id)
            }.buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.tint)
                .accessibilityIdentifier("modelHistory-\(model.id.instance)")
                .help("Show GPU memory history for \(model.id.instance)")
        }.padding(.vertical, 3)
    }
}

private struct ConnectionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var connection: ServerConnection
    @State private var port = ""
    let monitor: Monitor

    var body: some View {
        let server = connection.server
        VStack(alignment: .leading, spacing: 16) {
            Text("\(server.rawValue) Connection").font(.title2.bold())
            Toggle("Check loaded models", isOn: $connection.enabled).toggleStyle(.switch)
                .accessibilityIdentifier("enableServer")
            LabeledContent("Local port") {
                Text("127.0.0.1").foregroundStyle(.secondary)
                TextField("Port", text: $port).frame(width: 75).accessibilityIdentifier("serverPort")
                Button("Default") { port = String(server.port) }.disabled(port == String(server.port))
            }.disabled(!connection.enabled)
            if server != .ollama {
                SecureField(server == .chatter ? "Chatter token" : "API token (optional)", text: $connection.token)
                    .textFieldStyle(.roundedBorder).disabled(!connection.enabled).accessibilityIdentifier("serverToken")
                Text("Use a read-only token if available. Powerline only sends it to this local port and forgets it when disabled or on quit.").font(.callout).foregroundStyle(.secondary)
            }
            Text("Powerline reads \(server.path) on this Mac. It never loads or unloads a model.").foregroundStyle(.secondary).font(.callout)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    var draft = connection
                    if draft.enabled, let number = UInt16(port) { draft.port = number }
                    if !draft.enabled { draft.token = "" }
                    monitor.directory.configure(draft)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(monitor.paused || !valid)
            }
        }.onAppear { port = String(connection.port) }
            .onChange(of: port) { old, _ in
                if !old.isEmpty { connection.token = "" }
            }
            .frame(width: 392).fixedSize(horizontal: false, vertical: true).padding(22)
    }

    private var valid: Bool {
        if !connection.enabled { return true }
        guard let number = UInt16(port), number > 0, port.allSatisfy(\.isNumber) else { return false }
        var draft = connection
        draft.port = number
        return draft.request() != nil
    }
}
