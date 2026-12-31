import SwiftUI

extension Usage {
    var name: String { app.name }
    var powerSort: Double { watts ?? -1 }
    var cpuSort: Double { cpu ?? -1 }
    var memorySort: Int64 { bytes.map { Int64(clamping: $0) } ?? -1 }
    var graphicsSort: Int64 { graphics.map { Int64(clamping: $0) } ?? -1 }
    var graphicsText: String { GPUMemory.text(graphics) + (graphics != nil && processes.contains { $0.graphics == nil } ? "*" : "") }
    var energySort: Double { wattHours ?? -1 }
    var wakeSort: Double { wakes ?? -1 }
    var wakesText: String { wakes.map { Format.number($0) } ?? Format.missing }
}

struct UsageView: View {
    @Bindable var monitor: Monitor
    @State private var sort = [KeyPathComparator(\Usage.powerSort, order: .reverse)]
    @State private var about = false
    @State private var pending: KillRequest?
    @State private var result: KillRequest.Report?
    @State private var feedbackID = 0
    @State private var stopping = false

    private var rows: [Usage] {
        monitor.filtered.sorted(using: sort)
    }
    var body: some View {
        let current = rows
        let report = monitor.report
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("Scope", selection: $monitor.scopeAll) {
                    Text("Apps").tag(false)
                    Text("All Processes").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search names or PID", text: $monitor.query).textFieldStyle(.plain)
                        .accessibilityIdentifier("processSearch")
                    if !monitor.query.isEmpty {
                        Button("Clear search", systemImage: "xmark.circle.fill") { monitor.query = "" }
                            .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal, 10).padding(.vertical, 7).background(.quaternary.opacity(0.65), in: Capsule()).frame(width: 220)
            }
            HStack(spacing: 6) {
                Text("Estimated process power").fontWeight(.medium)
                Button("About app usage", systemImage: "info.circle") { about.toggle() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    .popover(isPresented: $about) { UsageNotes() }
                Spacer()
                Text("\(report.readable) of \(report.total) processes readable").monospacedDigit().foregroundStyle(.secondary)
            }
            Table(current, selection: $monitor.selection, sortOrder: $sort) {
                TableColumn("Name", value: \.name) { row in
                    HStack(spacing: 7) {
                        AppIcon(app: row.app, size: 23)
                        Text(row.name).lineLimit(1)
                    }.help(row.name)
                }.width(min: 145, ideal: 210)
                TableColumn("Power", value: \.powerSort) { row in
                    Text(row.powerText + (row.partial && row.watts != nil ? "*" : "")).fontWeight(.medium).monospacedDigit()
                }.width(min: 88, ideal: 100)
                TableColumn("CPU", value: \.cpuSort) { row in Text(row.cpuText).monospacedDigit() }.width(min: 64, ideal: 76)
                TableColumn("Memory", value: \.memorySort) { row in Text(row.memoryText).monospacedDigit() }.width(min: 77, ideal: 97)
                TableColumn("GPU Mem", value: \.graphicsSort) { row in
                    Text(row.graphicsText).monospacedDigit().help("Resident graphics memory charged to this app")
                }.width(min: 80, ideal: 98)
                TableColumn("Wakes/s", value: \.wakeSort) { row in Text(row.wakesText).monospacedDigit() }.width(min: 64, ideal: 81)
                TableColumn("Energy", value: \.energySort) { row in Text(row.energyText).monospacedDigit() }.width(min: 96, ideal: 115)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: true))
            .contextMenu(forSelectionType: Usage.ID.self) { ids in
                if ids.count == 1, let row = current.first(where: { ids.contains($0.id) }) {
                    KillMenu(request: KillRequest(row: row), pending: $pending).disabled(stopping)
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .overlay {
                if current.isEmpty && monitor.lastSample != nil { ContentUnavailableView.search(text: monitor.query) }
            }
            .frame(minHeight: 170)
            if let id = monitor.selection, let row = current.first(where: { $0.id == id }) {
                ProcessList(row: row, pending: $pending, stopping: stopping) { monitor.selection = nil }
            }
            HStack {
                Text("\(current.count) \(current.count == 1 ? "result" : "results")")
                if stopping {
                    ProgressView().controlSize(.small)
                    Text("Stopping…")
                } else if let result, result.errors.isEmpty {
                    Label(result.detail.replacingOccurrences(of: "\n", with: " "), systemImage: "checkmark.circle").lineLimit(1)
                        .accessibilityIdentifier("killResult")
                        .task(id: feedbackID) {
                            do { try await Task.sleep(for: .seconds(6)) } catch { return }
                            self.result = nil
                        }
                }
                Spacer()
                Text("* Partial group   ·   — Unavailable")
            }.foregroundStyle(.secondary).font(.callout)
        }
        .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 18)
        .alert("Kill “\(pending?.name ?? "")”?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { request in
            Button("Cancel", role: .cancel) {}
            Button(request.action, role: .destructive) { stop(request) }
        } message: { Text($0.warning) }
        .alert(result?.sent == 0 ? "Couldn’t stop the selection" : "Some processes couldn’t be stopped", isPresented: Binding(
            get: { result?.errors.isEmpty == false }, set: { if !$0 { result = nil } }
        )) {
            Button("OK") {}
        } message: { Text(result?.detail ?? "") }
    }

    private func stop(_ request: KillRequest) {
        guard !stopping else { return }
        stopping = true
        result = nil
        Task {
            let report = await Task.detached(priority: .userInitiated) { request.perform() }.value
            feedbackID += 1
            result = report
            stopping = false
            // Let exiting tasks disappear from the process list before sampling.
            try? await Task.sleep(for: .milliseconds(550))
            monitor.refresh()
        }
    }
}

private struct KillMenu: View {
    let request: KillRequest
    @Binding var pending: KillRequest?

    var body: some View {
        Button(role: .destructive) { pending = request } label: {
            Label(request.action + "…", systemImage: "xmark.octagon")
        }
        .disabled(!request.canKill)
    }
}

struct ProcessList: View {
    let row: Usage
    @Binding var pending: KillRequest?
    let stopping: Bool
    let close: () -> Void
    var body: some View {
        Panel(inset: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    AppIcon(app: row.app, size: 24)
                    Text(row.name).font(.headline).lineLimit(1)
                    Text("· \(row.processes.count) \(row.processes.count == 1 ? "process" : "processes")").foregroundStyle(.secondary)
                    Spacer()
                    Text(row.powerText).font(.headline).monospacedDigit()
                    Button("Close details", systemImage: "xmark.circle.fill", action: close)
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Divider()
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(row.processes.sorted { $0.id < $1.id }) { item in
                            HStack {
                                Text(item.name).lineLimit(1)
                                Spacer()
                                Text("PID \(String(item.id))").foregroundStyle(.secondary)
                                Text(GPUMemory.text(item.graphics) + " GPU").frame(width: 116, alignment: .trailing)
                                Text(item.cpu.map { Format.number($0) + "% CPU" } ?? Format.missing).frame(width: 100, alignment: .trailing)
                                Text(Format.watts(item.watts)).frame(width: 90, alignment: .trailing)
                            }.monospacedDigit()
                            .contentShape(Rectangle())
                            .contextMenu {
                                KillMenu(request: KillRequest(process: item), pending: $pending).disabled(stopping)
                            }
                        }
                    }
                }.frame(height: CGFloat(min(row.processes.count, 4)) * 23)
            }
        }
    }
}

struct UsageNotes: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How app usage works").font(.headline)
            Text("Power is the change in each readable process’s macOS energy counter divided by elapsed time. Counters primarily reflect CPU activity. They do not allocate all display, GPU, networking or other hardware power.")
            Text("Apps groups processes by app bundle, including embedded helpers when identifiable. Shared services can appear separately. All Processes adds readable background processes. Select a row to inspect its members.")
            Text("Right-click an app to kill the group, or right-click one process in the details to stop it alone. Unsaved work can be lost. macOS or the app may restart a helper.")
            Text("Energy accumulates while a group is observed during this run. CPU is per core and can exceed 100%. Memory shows physical footprint. Wakes/s counts interrupt wakeups per second.")
            Text("GPU Mem shows the resident graphics footprint charged by macOS. It can overlap Memory and includes runtime allocations. Shared and file-backed resources may be accounted for separately.")
            Text("New and restricted processes can lack counters. A dash means unavailable. An asterisk marks a group with missing data.").foregroundStyle(.secondary)
        }.frame(width: 350).fixedSize(horizontal: false, vertical: true).padding(18)
    }
}
