import Foundation

/// Stored separately from power readings so model identities never enter a
/// power export. Two instances from the same poll share a date, not an ID.
struct ModelRecord: HistoryEntry, Equatable {
    static let folder = "ModelHistory"
    enum Event: String, Codable { case firstSeen, loaded, sample, unloaded }
    enum Source: String, Codable { case reported, worker, unknown }
    struct ID: Hashable {
        let model: LoadedModel.ID
        let date: Date
    }
    let model: LoadedModel.ID
    let name: String
    var date: Date
    var event: Event
    let bytes: UInt64?
    let source: Source
    var id: ID { ID(model: model, date: date) }

    var title: String {
        name == model.instance ? name : "\(name) · \(model.instance)"
    }
}

/// Only compare consecutive successful inventories from the same server.
/// A failed check or a restart ends coverage without asserting an unload.
struct ModelHistory {
    typealias Key = LoadedModel.ID
    private(set) var records: [Key: [ModelRecord]]
    private(set) var active: [Key: ModelRecord] = [:]
    private var lastSuccess: [ModelServer: Date] = [:]
    private var lastTrim: Date?
    var latest: Date? { lastSuccess.values.max() }

    init(archive: [ModelRecord] = []) {
        records = Dictionary(grouping: archive, by: \.model)
    }

    mutating func trim(at date: Date) {
        if let lastTrim, (0..<60).contains(date.timeIntervalSince(lastTrim)) { return }
        lastTrim = date
        let cutoff = date.addingTimeInterval(-604800)
        for id in Array(records.keys) {
            if let first = records[id]?.first, first.date < cutoff {
                records[id]?.removeAll { $0.date < cutoff }
                if records[id]?.isEmpty == true { records[id] = nil }
            }
        }
    }

    private mutating func save(_ row: ModelRecord, into batch: inout [ModelRecord]) {
        if let last = records[row.model]?.last, last.date >= row.date {
            records[row.model]?.removeAll { $0.date >= row.date }
        }
        records[row.model, default: []].append(row)
        batch.append(row)
    }

    mutating func interrupt(_ server: ModelServer? = nil) -> [ModelRecord] {
        var batch = [ModelRecord]()
        for (id, last) in active where server == nil || id.server == server {
            // Save the last confirmed timestamp, even between checkpoints.
            if records[id]?.last?.date != last.date { save(last, into: &batch) }
            active[id] = nil
        }
        if let server { lastSuccess[server] = nil } else { lastSuccess.removeAll() }
        return batch
    }

    mutating func observe(_ server: ModelServer, _ status: ModelStatus, at date: Date,
                          workerBytes: [Key: UInt64] = [:]) -> [ModelRecord] {
        guard case .ready(let models) = status else { return interrupt(server) }
        let continuous = lastSuccess[server].map { (0...40).contains(date.timeIntervalSince($0)) } ?? false
        var batch = continuous ? [] : interrupt(server)
        lastSuccess[server] = date
        let present = Set(models.map(\.id))
        for (id, old) in active where id.server == server && !present.contains(id) {
            if records[id]?.last?.date != old.date { save(old, into: &batch) }
            let row = ModelRecord(model: id, name: old.name, date: date, event: .unloaded, bytes: nil, source: .unknown)
            save(row, into: &batch)
            active[id] = nil
        }
        for model in models where model.id.server == server {
            let id = model.id
            let event: ModelRecord.Event = active[id] != nil ? .sample : continuous ? .loaded : .firstSeen
            let proxy = workerBytes[id]
            let source: ModelRecord.Source = model.gpuBytes != nil ? .reported : proxy != nil ? .worker : .unknown
            let row = ModelRecord(model: id, name: model.name, date: date, event: event,
                                  bytes: model.gpuBytes ?? proxy, source: source)
            active[id] = row
            // Keep every observed transition and short peak. Stable measurements
            // only need a heartbeat to bound the loss after a sudden app exit.
            if event == .sample, let last = records[id]?.last, row.bytes == last.bytes,
               row.source == last.source, (0..<29.5).contains(date.timeIntervalSince(last.date)) { continue }
            save(row, into: &batch)
        }
        return batch
    }

    func tracks(in range: ClosedRange<Date>) -> [ModelTrack] {
        var tracks = records.compactMap { id, rows in
            ModelTrack(rows: rows, live: active[id], range: range)
        }
        // An Ollama tag can refer to a different digest after a model update.
        let counts = Dictionary(grouping: tracks, by: { $0.model.server.rawValue + "/" + $0.title })
        for index in tracks.indices {
            let track = tracks[index]
            if (counts[track.model.server.rawValue + "/" + track.title]?.count ?? 0) > 1 {
                tracks[index].title += " · " + track.model.key.replacingOccurrences(of: "sha256:", with: "").prefix(10)
            }
        }
        return tracks.sorted {
            if $0.live != $1.live { return $0.live }
            if $0.model.server != $1.model.server { return $0.model.server.rawValue < $1.model.server.rawValue }
            return ($0.title, $0.model.key) < ($1.title, $1.model.key)
        }
    }
}

struct ModelSession: Identifiable {
    let start: ModelRecord
    var points: [ModelRecord]
    var lastSeen: Date
    var unloaded: Date?
    var live = false
    var id: Date { start.date }
    var end: Date { unloaded ?? lastSeen }
    var peak: UInt64? { points.compactMap(\.bytes).max() }
    var duration: TimeInterval { max(0, end.timeIntervalSince(start.date)) }

    func value(at date: Date) -> ModelRecord? {
        guard date >= start.date, date <= end, date != unloaded else { return nil }
        // Scrubbing a week of readings must not scan the whole series.
        var low = 0, high = points.count
        while low < high {
            let mid = low + (high - low) / 2
            if points[mid].date <= date { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : points[low - 1]
    }
}

struct ModelTrack: Identifiable {
    let model: LoadedModel.ID
    var title: String
    let sessions: [ModelSession]
    var live: Bool { sessions.last?.live == true }
    var id: LoadedModel.ID { model }
    var peak: UInt64? { sessions.compactMap(\.peak).max() }

    init?(rows: [ModelRecord], live: ModelRecord?, range: ClosedRange<Date>) {
        guard let last = rows.last, (live?.date ?? last.date) >= range.lowerBound else { return nil }
        var result = [ModelSession]()
        var session: ModelSession?
        func finish() {
            guard var item = session, item.end >= range.lowerBound, item.start.date <= range.upperBound else { return }
            // Carry the last known value into the window, but keep the actual
            // start in the session list. Earlier peaks stay outside the range.
            if let index = item.points.lastIndex(where: { $0.date <= range.lowerBound }), index > 0 {
                item.points.removeFirst(index)
            }
            result.append(item)
        }
        for row in rows where row.date <= range.upperBound {
            if row.event == .unloaded {
                session?.unloaded = row.date
                finish()
                session = nil
            } else if row.event != .sample || session == nil ||
                        row.date.timeIntervalSince(session?.lastSeen ?? row.date) > 75 {
                finish()
                session = ModelSession(start: row, points: [row], lastSeen: row.date)
            } else {
                if row.date < range.lowerBound {
                    // Only one preceding value is needed to draw the left edge.
                    session?.points[0] = row
                } else if session?.points.last?.bytes != row.bytes || session?.points.last?.source != row.source {
                    session?.points.append(row)
                }
                session?.lastSeen = row.date
            }
        }
        if let live, live.date <= range.upperBound {
            session?.lastSeen = live.date
            session?.live = true
        }
        finish()
        guard !result.isEmpty else { return nil }
        model = last.model
        title = last.title
        sessions = result
    }

    func value(at date: Date) -> ModelRecord? {
        sessions.last(where: { $0.start.date <= date })?.value(at: date)
    }
}

/// Step changes end at the next observation. Split the line wherever the
/// source changes or a measurement disappears, even within a loaded session.
struct ModelTrace: Identifiable {
    struct Point: Identifiable {
        let date: Date
        let bytes: UInt64
        var id: Date { date }
    }
    let source: ModelRecord.Source
    let points: [Point]
    var id: Date { points[0].date }

    static func lines(_ sessions: [ModelSession], in window: ClosedRange<Date>, limit: Int = 560) -> [Self] {
        var lines = [Self]()
        for session in sessions where session.start.date <= window.upperBound && session.end >= window.lowerBound {
            var points = [Point]()
            var source = ModelRecord.Source.unknown
            func finish() {
                guard !points.isEmpty else { return }
                let fraction = points.last!.date.timeIntervalSince(points[0].date) / max(1, window.upperBound.timeIntervalSince(window.lowerBound))
                let budget = max(4, Int(Double(limit) * fraction))
                if points.count > budget {
                    // Keep the min and max of each bucket in chronological order.
                    var reduced = [points[0]]
                    let width = max(2, Int(ceil(Double(points.count) * 2 / Double(budget))))
                    for i in stride(from: 1, to: points.count - 1, by: width) {
                        let bucket = points[i..<min(i + width, points.count - 1)]
                        guard let lo = bucket.min(by: { $0.bytes < $1.bytes }),
                              let hi = bucket.max(by: { $0.bytes < $1.bytes }) else { continue }
                        reduced.append(lo.date <= hi.date ? lo : hi)
                        if lo.date != hi.date { reduced.append(lo.date <= hi.date ? hi : lo) }
                    }
                    reduced.append(points.last!)
                    points = reduced
                }
                lines.append(ModelTrace(source: source, points: points))
                points = []
            }
            for (index, row) in session.points.enumerated() {
                let next = index + 1 < session.points.count ? session.points[index+1] : nil
                let start = max(row.date, window.lowerBound)
                let end = min(next?.date ?? session.end, window.upperBound)
                guard let bytes = row.bytes, start <= end, next?.date != window.lowerBound else { continue }
                source = row.source
                points.append(Point(date: start, bytes: bytes))
                if next == nil || next?.bytes == nil || next?.source != source || end == window.upperBound {
                    if end > start { points.append(Point(date: end, bytes: bytes)) }
                    finish()
                }
                if end == window.upperBound && next?.date != end { break }
            }
            finish()
        }
        return lines
    }
}
