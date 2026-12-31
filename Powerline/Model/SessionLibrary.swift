import AppKit
import Observation
import UniformTypeIdentifiers

@MainActor @Observable final class SessionLibrary {
    private(set) var items: [SessionInfo] = []
    private(set) var selected: Recording?
    private(set) var live: SessionInfo?
    private(set) var stopping = false
    private(set) var loading = false
    private(set) var exporting: UUID?
    private var choosingExportLocation = false
    private(set) var restartingForUpdate = false
    private(set) var progress: Double = 0
    private(set) var exported: URL?
    private(set) var unreadable = 0
    var issue: String?
    var renaming: SessionInfo?
    var deleting: SessionInfo?
    @ObservationIgnored var sampleModels: (@MainActor () async -> SessionModelInput)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var encoder: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private let recorder: SessionRecorder
    @ObservationIgnored private let files: SessionFiles
    var busy: Bool { loading || stopping || restartingForUpdate }
    var recording: Bool { live != nil }
    var hasSessionWork: Bool { recording || stopping || choosingExportLocation || exporting != nil }
    var canExport: Bool { selected != nil && !hasSessionWork && !restartingForUpdate }

    // Recheck on every transition. A recording can end while a movie is still encoding.
    func whenIdle(_ action: @escaping @MainActor () -> Void) {
        guard hasSessionWork else { action(); return }
        _ = withObservationTracking {
            hasSessionWork
        } onChange: { [weak self] in
            Task { @MainActor in self?.whenIdle(action) }
        }
    }

    // Reserve the gap between Sparkle requesting a relaunch and AppKit actually quitting.
    func beginUpdateRestart() -> Bool {
        guard !hasSessionWork else { return false }
        restartingForUpdate = true
        return true
    }

    func cancelUpdateRestart() { restartingForUpdate = false }

    func automaticRates() async -> AutomaticRates? {
        guard recording else { return nil }
        return await recorder.automaticRates
    }

    init(files: SessionFiles) {
        self.files = files
        recorder = SessionRecorder(files: files)
    }

    func start() {
        guard !started else { return }
        started = true
        reload()
    }

    private func reload() {
        loading = true
        Task {
            defer { loading = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) { [files] in try files.list() }.value
                items = result.items
                unreadable = result.unreadable
            } catch { issue = error.localizedDescription }
        }
    }

    func begin(profile: Profile) {
        guard !recording, !busy else { return }
        exported = nil
        let info = SessionInfo(chip: profile.chip ?? profile.model ?? "This Mac")
        live = info
        selected = Recording(info: info)
        task = Task {
            defer { task = nil }
            do {
                let first = try await recorder.begin(info, profile: profile, models: await sampleModels?())
                selected?.preview(first)
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(30)) }
                    catch { break }
                    if Task.isCancelled { break }
                    let sample = try await recorder.capture(models: await sampleModels?())
                    selected?.preview(sample)
                }
                // Stop cancels the sleep. Allow the last model poll to complete
                // within its normal short deadline before writing a final frame.
                let lastModels = await Task { await sampleModels?() }.value
                let (saved, final) = try await recorder.finish(info, models: lastModels)
                if let final { selected?.preview(final) }
                if selected?.frames.count == saved.count {
                    selected?.info = saved
                } else {
                    selected = try await Task.detached(priority: .userInitiated) { [files] in
                        try files.load(saved)
                    }.value
                }
                items.insert(saved, at: 0)
                live = nil
                stopping = false
            } catch {
                await recorder.release()
                issue = error.localizedDescription
                live = nil
                stopping = false
                selected = nil
                reload()
            }
        }
    }

    func stop() {
        guard recording, !stopping else { return }
        stopping = true
        task?.cancel()
    }

    func finishForQuit() async {
        stop()
        cancelExport()
        await task?.value
        await encoder?.value
    }

    func close() {
        guard !recording, !busy else { return }
        selected = nil
    }

    func open(_ item: SessionInfo) {
        guard !recording, !busy else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                selected = try await Task.detached(priority: .userInitiated) { [files] in try files.load(item) }.value
            } catch { issue = error.localizedDescription }
        }
    }

    func rename(_ info: SessionInfo, to title: String) {
        guard let index = items.firstIndex(where: { $0.id == info.id }) else { return }
        do {
            let updated = try files.rename(info, to: title)
            items[index] = updated
            if selected?.info.id == info.id { selected?.info = updated }
            renaming = nil
        } catch { issue = error.localizedDescription }
    }

    func delete(_ info: SessionInfo) {
        guard items.contains(where: { $0.id == info.id }), exporting != info.id else { return }
        do {
            try files.delete(info.id)
            if selected?.info.id == info.id { selected = nil }
            items.removeAll { $0.id == info.id }
        } catch { issue = error.localizedDescription }
        deleting = nil
    }

    func export() {
        guard canExport, let selected else { return }
        choosingExportLocation = true
        defer { choosingExportLocation = false }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.canCreateDirectories = true
        let name = String(selected.info.title.prefix(55)).replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = name + ".mov"
        panel.title = "Export QuickTime Movie"
        let models = NSButton(checkboxWithTitle: "Include model names and GPU memory", target: nil, action: nil)
        if selected.frames.contains(where: { $0.inventory?.entries.isEmpty == false }) {
            models.state = .on
            models.sizeToFit()
            panel.accessoryView = models
            panel.message = "The movie can show model names, GPU memory and inference timing. Uncheck the option below to hide all three."
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        export(selected, to: url, fahrenheit: UserDefaults.standard.bool(forKey: "fahrenheit"), includeModels: models.state == .on)
    }

    func export(_ session: Recording, to url: URL, fahrenheit: Bool, includeModels: Bool = true) {
        guard exporting == nil, !restartingForUpdate else { return }
        progress = 0
        exported = nil
        exporting = session.info.id
        encoder = Task {
            defer { encoder = nil; exporting = nil }
            do {
                try await SessionMovie.write(session, to: url, fahrenheit: fahrenheit, includeModels: includeModels) { value in
                    self.progress = value
                }
                exported = url
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    func cancelExport() { encoder?.cancel() }
    func dismissExport() { exported = nil }
}
