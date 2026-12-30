import Foundation

extension RunMetrics {
    var encoderName: String {
        guard let encoder else { return "Copy" }
        if encoder.contains("x265") { return "x265" }
        if encoder.contains("hevc_videotoolbox") || encoder.contains("Apple HEVC") { return "Apple HEVC" }
        return "Copy"
    }
}

extension ReportItem {
    var active: Double { max(0, elapsed - paused) }
    var inputBytes: Int64? { job.media.sizeBytes }
    var outputBytes: Int64? { job.status == "Done" ? metrics.output?.sizeBytes : nil }
    var savedBytes: Int64? {
        guard test != true, let inputBytes, let outputBytes else { return nil }
        return inputBytes - outputBytes
    }
    var percent: Double? {
        guard let savedBytes, let inputBytes, inputBytes > 0 else { return nil }
        return Double(savedBytes) * 100 / Double(inputBytes)
    }
    var duration: Double { max(0, metrics.output?.duration ?? job.media.duration) }
    var speed: Double? {
        guard job.status == "Done", active > 0, duration > 0 else { return nil }
        return duration / active
    }
}

extension EncodingReport {
    var totals: ReportTotals { ReportTotals([self]) }
}

struct ReportTotals {
    var batches = 0, completed = 0, failed = 0, skipped = 0, cancelled = 0
    var count: Int { completed + failed + skipped + cancelled }
    var inputBytes: Int64 = 0, outputBytes: Int64 = 0
    var savedBytes: Int64 { inputBytes - outputBytes }
    private var hasSamples = false
    var percent: Double? { !hasSamples && inputBytes > 0 ? Double(savedBytes) * 100 / Double(inputBytes) : nil }
    var elapsed = 0.0, paused = 0.0, duration = 0.0
    var active: Double { max(0, elapsed - paused) }
    private var timedSeconds = 0.0, timedDuration = 0.0
    var speed: Double? { timedSeconds > 0 ? timedDuration / timedSeconds : nil }

    init(_ reports: [EncodingReport] = []) {
        for report in reports {
            batches += 1
            hasSamples = hasSamples || report.test
            let wall = max(0, report.finished.timeIntervalSince(report.started))
            elapsed += wall
            paused += min(wall, max(0, report.paused))
            for item in report.items {
                switch item.job.status {
                case "Done":
                    completed += 1
                    duration += item.duration
                    if item.speed != nil {
                        timedDuration += item.duration
                        timedSeconds += item.active
                    }
                    if let input = item.inputBytes, let output = item.outputBytes {
                        inputBytes += input
                        outputBytes += output
                    }
                case "Failed": failed += 1
                case "Skipped": skipped += 1
                case "Cancelled": cancelled += 1
                default: break
                }
            }
        }
    }

    static func byEncoder(_ reports: [EncodingReport]) -> [String: ReportTotals] {
        var groups: [String: [EncodingReport]] = [:]
        for report in reports where !report.test {
            for (encoder, items) in Dictionary(grouping: report.items.filter { $0.job.status == "Done" }, by: \.encoder) {
                var group = report
                group.items = items
                group.finished = group.started.addingTimeInterval(items.reduce(0) { $0 + $1.elapsed })
                group.paused = items.reduce(0) { $0 + $1.paused }
                groups[encoder, default: []].append(group)
            }
        }
        return groups.mapValues(ReportTotals.init)
    }

    static func history(_ reports: [EncodingReport]) -> (lifetime: ReportTotals, monthly: [String: ReportTotals]) {
        let batches = reports.filter { !$0.test }
        let calendar = Calendar(identifier: .gregorian)
        let months = Dictionary(grouping: batches) { report in
            let date = calendar.dateComponents([.year, .month], from: report.finished)
            return String(format: "%04d-%02d", date.year ?? 0, date.month ?? 0)
        }
        return (ReportTotals(batches), months.mapValues(ReportTotals.init))
    }
}

struct PauseClock {
    private var start: Date?
    private var elapsed = 0.0

    mutating func setPaused(_ paused: Bool, at now: Date = Date()) {
        if paused {
            if start == nil { start = now }
        } else if let start {
            elapsed += max(0, now.timeIntervalSince(start))
            self.start = nil
        }
    }

    func total(at now: Date = Date()) -> Double {
        elapsed + (start.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }
}

struct ReportStore {
    let directory: URL

    func load() throws -> (reports: [EncodingReport], unreadable: Int) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return ([], 0) }
        let urls = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        var reports: [EncodingReport] = []
        var unreadable = 0
        for file in urls where file.pathExtension == "json" && !file.lastPathComponent.hasPrefix("Muxora-") {
            do {
                let report = try JSONDecoder().decode(EncodingReport.self, from: Data(contentsOf: file))
                guard file.deletingPathExtension().lastPathComponent == report.id.uuidString else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                reports.append(report)
            } catch { unreadable += 1 }
        }
        return (reports.sorted { $0.finished > $1.finished }, unreadable)
    }

    func save(_ report: EncodingReport) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(report.id.uuidString + ".json")
        try JSONEncoder().encode(report).write(to: url, options: .atomic)
    }

    func export(_ report: EncodingReport, format: String, to folder: URL,
                writer: (EncodingReport, String, URL) throws -> Void) throws {
        guard ["HTML", "CSV", "JSON", "PDF"].contains(format), folder.isFileURL else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let name = "Muxora-" + report.id.uuidString + "." + format.lowercased()
        let target = folder.appendingPathComponent(name)
        let temporary = folder.appendingPathComponent("." + UUID().uuidString + "." + format.lowercased())
        let fm = FileManager.default
        defer { try? fm.removeItem(at: temporary) }
        try writer(report, format, temporary)
        try fm.moveItem(at: temporary, to: target)
    }
}
