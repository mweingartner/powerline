import SwiftUI

struct RecordingsView: View {
    let monitor: Monitor
    @Bindable var library: SessionLibrary
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            if library.exporting != nil {
                HStack {
                    Text("Exporting QuickTime movie")
                    ProgressView(value: library.progress).progressViewStyle(.linear)
                    Button("Cancel") { library.cancelExport() }
                }.padding(.horizontal, 24).padding(.vertical, 8)
            } else if let url = library.exported {
                HStack {
                    Label(url.lastPathComponent, systemImage: "checkmark.circle.fill").lineLimit(1)
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    Button("Dismiss", systemImage: "xmark") { library.dismissExport() }.labelStyle(.iconOnly)
                }.padding(.horizontal, 24).padding(.vertical, 8)
            }
            if library.loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let session = library.selected {
                SessionPlayer(session: session, library: library).id(session.info.id)
            } else {
                if library.unreadable > 0 {
                    Label("\(library.unreadable) unreadable recordings remain on disk.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).padding(8)
                }
                if library.items.isEmpty {
                    ContentUnavailableView {
                        Label("Record a session", systemImage: "waveform.path.ecg.rectangle")
                    } description: {
                        Text("Capture power, memory, CPU cores, GPU, local models, Neural Engine traffic and cooling every second. Play it back here or save a QuickTime movie.")
                            .frame(maxWidth: 410)
                    } actions: {
                        if monitor.paused {
                            Button("Resume Monitoring") { monitor.togglePause() }
                        } else {
                            Button("Start Recording", systemImage: "record.circle") { monitor.toggleRecording() }
                                .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("firstRecording")
                        }
                    }
                } else {
                    libraryList
                }
            }
        }
        .sheet(item: $library.renaming) { item in
            VStack(alignment: .leading, spacing: 16) {
                Text("Rename Recording").font(.title2.bold())
                TextField("Session name", text: $draft).accessibilityIdentifier("sessionName")
                HStack {
                    Spacer()
                    Button("Cancel") { library.renaming = nil }.keyboardShortcut(.cancelAction)
                    Button("Save") { library.rename(item, to: draft) }
                        .keyboardShortcut(.defaultAction).disabled(SessionInfo.clean(draft).isEmpty || draft.count > 120)
                }
            }.padding(24).frame(width: 420).onAppear { draft = item.title }
        }
        .alert("Move recording to Trash?", isPresented: Binding(get: { library.deleting != nil },
                                                               set: { if !$0 { library.deleting = nil } }),
               presenting: library.deleting) { item in
            Button("Move to Trash", role: .destructive) { library.delete(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("“\(item.title)” will be removed from Powerline. Exported movies will stay on disk.")
        }
        .alert("Recording error", isPresented: Binding(get: { library.issue != nil },
                                                      set: { if !$0 { library.issue = nil } })) {
            Button("OK") { library.issue = nil }
        } message: { Text(library.issue ?? "") }
    }

    private var libraryList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Saved sessions").font(.title2.bold())
                    Text("\(library.items.count)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Start Recording", systemImage: "record.circle") { monitor.toggleRecording() }
                        .disabled(monitor.paused).buttonStyle(.borderedProminent)
                }
                Panel(inset: 10) {
                    LazyVStack(spacing: 0) {
                        ForEach(library.items) { item in
                            HStack(spacing: 12) {
                                Button { library.open(item) } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: "play.circle.fill").font(.system(size: 31)).foregroundStyle(Color.accentColor)
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(item.title).font(.headline).lineLimit(1)
                                            Text(item.started.formatted(date: .abbreviated, time: .standard) + "  ·  " + item.chip)
                                                .foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                        if item.recovered { Text("Recovered").foregroundStyle(.orange) }
                                        Text(SessionInfo.clock(item.length ?? 0)).monospacedDigit()
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityIdentifier("openSession")
                                SessionActions(library: library, item: item)
                            }.padding(12).contextMenu { SessionOptions(library: library, item: item) }
                            if item.id != library.items.last?.id { Divider().padding(.leading, 56) }
                        }
                    }
                }
                Text("Recordings stay on this Mac until you delete them. Model details follow the Record model history setting.")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(24)
        }
    }
}

private struct SessionActions: View {
    let library: SessionLibrary
    let item: SessionInfo
    var body: some View {
        Menu("Recording options", systemImage: "ellipsis.circle") {
            SessionOptions(library: library, item: item)
        }.labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize().font(.title2).accessibilityIdentifier("sessionOptions")
    }
}

private struct SessionOptions: View {
    let library: SessionLibrary
    let item: SessionInfo
    var body: some View {
        Button("Rename…", systemImage: "pencil") { library.renaming = item }
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive) { library.deleting = item }
            .disabled(library.exporting == item.id)
    }
}

private struct SessionPlayer: View {
    let session: Recording
    let library: SessionLibrary
    @AppStorage("fahrenheit") private var fahrenheit = false
    @State private var position = 0.0
    @State private var playing = false
    @State private var speed = 1.0
    @State private var details = false
    @State private var editing = false
    @State private var board: SessionBoard?
    private var live: Bool { library.recording }
    private var time: Double { live ? session.length : position }
    private var stats: SessionStats { session.stats }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                summary
                if let board, !session.frames.isEmpty {
                    SessionModelsView(plots: board.plots, inventory: session.frames[session.index(at: time)].inventory,
                                      time: time, live: live, seek: seek)
                    if !board.inferenceTraces.isEmpty {
                        InferenceView(board: board, time: time, frame: session.frames[session.index(at: time)],
                                      live: live, fahrenheit: fahrenheit, seek: seek)
                    }
                    Canvas { context, size in
                        context.withCGContext { c in
                            c.scaleBy(x: size.width / 1600, y: size.height / 900)
                            board.draw(c, at: time)
                        }
                    }.aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 16))
                        .accessibilityLabel("Recorded measurements")
                        .accessibilityValue(measurements)
                        .accessibilityIdentifier("sessionBoard")
                        .overlay {
                            if !live {
                                GeometryReader { geometry in
                                    Color.clear.contentShape(Rectangle())
                                        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                                            let x = drag.location.x / geometry.size.width * 1600
                                            guard (370...1040).contains(x) else { return }
                                            seek((x - 390) / 630 * session.length)
                                        })
                                }
                            }
                        }
                } else { ProgressView().frame(maxWidth: .infinity, minHeight: 220) }
                HStack {
                    Text(live ? "Showing the latest minute" : "Drag across the graphs or use the timeline to seek.")
                    Spacer()
                    Text("ANE measures Neural Engine memory traffic.").help("Share of bandwidth observations above the lowest 2 GB/s band. Individual GPU and Neural Engine core loads are unavailable.")
                }.font(.callout).foregroundStyle(.secondary)
            }.padding(.horizontal, 22).padding(.vertical, 12)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !live { controls.background(.bar) }
        }
        .onChange(of: BoardKey(length: session.length, name: session.info.title, live: live, fahrenheit: fahrenheit,
                               count: session.frames.count), initial: true) {
            board = SessionBoard(session, fahrenheit: fahrenheit, live: live)
        }
        .onChange(of: live) { position = 0; playing = false }
        .onChange(of: library.renaming) { playing = false }
        .onChange(of: library.deleting) { playing = false }
        .onDisappear { playing = false }
        .task(id: playing && !editing) {
            guard playing, !editing else { return }
            var last = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(66)) } catch { return }
                let now = ProcessInfo.processInfo.systemUptime
                position = min(session.length, position + speed * (now - last))
                last = now
                if position >= session.length { playing = false; return }
            }
        }
        .sheet(isPresented: $details) {
            SessionExtremes(session: session, fahrenheit: fahrenheit, live: live) { time in
                seek(time)
                details = false
            }
        }
    }

    private struct BoardKey: Equatable {
        let length: Double
        let name: String
        let live: Bool
        let fahrenheit: Bool
        let count: Int
    }

    private var measurements: String {
        guard !session.frames.isEmpty else { return "" }
        let f = session.frames[session.index(at: time)]
        return (SessionMetric.tracks + f.cores.indices.map { .core($0) }).map {
            $0.title + " " + $0.text($0.value(f), fahrenheit: fahrenheit)
        }.joined(separator: ", ")
    }

    private var header: some View {
        HStack(spacing: 10) {
            if !live {
                Button("All recordings", systemImage: "chevron.left") { library.close() }
                    .labelStyle(.iconOnly).accessibilityIdentifier("recordingLibrary").help("All recordings")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(session.info.title).font(.title2.weight(.semibold)).lineLimit(1)
                Text(session.info.started.formatted(date: .abbreviated, time: .standard) + "  ·  \(session.info.count) samples" +
                     (stats.gaps > 0 ? "  ·  \(stats.gaps) gaps skipped" : ""))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if live {
                Text(SessionInfo.clock(time)).font(.title3.monospacedDigit()).foregroundStyle(.red)
                Button("Stop Recording", systemImage: "stop.fill") { library.stop() }
                    .disabled(library.stopping).buttonStyle(.borderedProminent).tint(.red)
                    .accessibilityIdentifier("stopSession")
            } else {
                Button("Export Movie…", systemImage: "film") { playing = false; library.export() }
                    .disabled(library.exporting != nil).accessibilityIdentifier("saveMovie")
                SessionActions(library: library, item: session.info)
            }
        }
    }

    private var summary: some View {
        Panel(inset: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Session summary").font(.headline)
                    Spacer()
                    Button("Highs & Lows", systemImage: "arrow.up.arrow.down") { playing = false; details = true }
                        .buttonStyle(.link).accessibilityIdentifier("sessionHighs")
                }
                HStack(spacing: 10) {
                    item("Mac energy", SessionStats.energy(stats.macWh), "Estimated from power")
                    item("Battery used", SessionStats.energy(stats.usedWh),
                         Format.percent(stats.startCharge) + " → " + Format.percent(stats.endCharge))
                    item("Peak Mac power", high(.watts), low(.watts))
                    item("Peak fan speed", high(.fans), low(.fans))
                    item("Peak CPU temp", high(.cpuTemp), low(.cpuTemp))
                }
                Divider()
                HStack(spacing: 10) {
                    ForEach(Array(SessionMetric.tracks.prefix(5))) { metric in
                        item("Peak " + metric.title, high(metric), low(metric))
                    }
                }
            }
        }
    }

    private func high(_ metric: SessionMetric) -> String {
        metric.text(stats.ranges[metric]?.high.value, fahrenheit: fahrenheit)
    }

    private func low(_ metric: SessionMetric) -> String {
        "Low  " + metric.text(stats.ranges[metric]?.low.value, fahrenheit: fahrenheit)
    }

    private func item(_ title: String, _ number: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text(number).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(note).font(.callout).foregroundStyle(.secondary)
        }.lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func seek(_ value: Double) {
        playing = false
        position = min(session.length, max(0, value))
    }

    private func step(_ delta: Int) {
        guard let board else { return }
        seek(board.adjacentSample(at: position, by: delta))
    }

    private var controls: some View {
        VStack(spacing: 6) {
            HStack(spacing: 14) {
                Text(SessionInfo.clock(position)).monospacedDigit().accessibilityIdentifier("sessionTime")
                Slider(value: $position, in: 0...max(0.1, session.length), onEditingChanged: { editing = $0 })
                    .accessibilityLabel("Recording timeline").accessibilityIdentifier("sessionTimeline")
                Text(SessionInfo.clock(session.length)).monospacedDigit().foregroundStyle(.secondary)
            }
            HStack(spacing: 22) {
                Button("Beginning", systemImage: "backward.end.fill") { seek(0) }
                Button("Previous sample", systemImage: "backward.frame.fill") { step(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: []).accessibilityIdentifier("previousFrame")
                Button(playing ? "Pause" : "Play", systemImage: playing ? "pause.circle.fill" : "play.circle.fill") {
                    if position >= session.length { position = 0 }
                    playing.toggle()
                }.font(.system(size: 34)).keyboardShortcut(.space, modifiers: []).accessibilityIdentifier("playSession")
                Button("Next sample", systemImage: "forward.frame.fill") { step(1) }
                    .keyboardShortcut(.rightArrow, modifiers: []).accessibilityIdentifier("nextFrame")
                Button("End", systemImage: "forward.end.fill") { seek(session.length) }
            }
            .buttonStyle(.plain).labelStyle(.iconOnly).font(.title3)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                Picker("Playback speed", selection: $speed) {
                    ForEach([0.5, 1, 2, 5, 10, 30], id: \.self) { value in
                        Text(value.formatted() + "×").tag(value)
                    }
                }.labelsHidden().frame(width: 80)
            }
        }.padding(.horizontal, 24).padding(.vertical, 12)
    }
}

private struct SessionExtremes: View {
    let session: Recording
    let fahrenheit: Bool
    let live: Bool
    let jump: (Double) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Highs & Lows").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text(live ? "Values update as the session records." : "Select a reading to jump to its first occurrence.")
                .foregroundStyle(.secondary)
            HStack {
                Text("Measurement")
                Spacer()
                Text("Low").frame(width: 190)
                Text("High").frame(width: 190)
            }.font(.headline).padding(.horizontal, 12)
            ScrollView {
                VStack(spacing: 0) {
                    rows(SessionMetric.tracks + SessionMetric.details)
                    rows(session.stats.ranges.keys.compactMap { metric -> Int? in
                        if case .fan(let i) = metric { return i }
                        return nil
                    }.sorted().map { .fan($0) })
                    ForEach(session.info.cpuGroups) { group in
                        Text(group.name + " cores").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 12)
                        rows(group.cores.map { .core($0) })
                    }
                }.padding(.horizontal, 12)
            }
            Text("GPU readings cover the entire device. ANE values describe memory traffic above the 2 GB/s band. Battery power is positive while charging.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(22).frame(width: 660, height: 560)
    }

    private func rows(_ metrics: [SessionMetric]) -> some View {
        ForEach(metrics) { metric in
            HStack {
                Text(metric.title)
                Spacer()
                point(metric, session.stats.ranges[metric]?.low)
                point(metric, session.stats.ranges[metric]?.high)
            }.padding(.vertical, 7)
            Divider()
        }
    }

    private func point(_ metric: SessionMetric, _ p: SessionStats.Point?) -> some View {
        Group {
            if let p {
                Button { jump(p.time) } label: {
                    HStack {
                        Text(metric.text(p.value, fahrenheit: fahrenheit))
                        Text(SessionInfo.clock(p.time)).font(.callout).foregroundStyle(.secondary)
                    }.monospacedDigit()
                }.buttonStyle(.link).disabled(live)
            } else { Text(Format.missing).foregroundStyle(.secondary) }
        }.frame(width: 190)
    }
}
