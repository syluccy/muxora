import Foundation

@main
struct ReportTests {
    @MainActor static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let store = ReportStore(directory: folder.appendingPathComponent("reports"))
        let input = Media(url: folder.appendingPathComponent("<clip>.mkv"), duration: 20, sizeBytes: 100)
        let output = Media(url: folder.appendingPathComponent("output.mkv"), duration: 20, sizeBytes: 60)
        var job = Job(media: input, status: "Done", detail: "=unsafe", output: output.url, root: folder)
        let metrics = RunMetrics(encoder: "libx265", output: output)
        let item = ReportItem(job: job, metrics: metrics, elapsed: 12, paused: 2, encoder: metrics.encoderName)
        precondition(item.percent == 40 && item.active == 10 && item.speed == 2)
        var items = [item]
        for status in ["Failed", "Cancelled", "Skipped"] {
            job.status = status
            items.append(ReportItem(job: job, metrics: metrics))
        }
        let now = Date()
        let report = EncodingReport(started: now, finished: now.addingTimeInterval(15), settings: Settings(),
                                    test: false, items: items, paused: 3)
        let totals = report.totals
        precondition(totals.count == 4 && totals.completed == 1 && totals.cancelled == 1 && totals.skipped == 1 && totals.failed == 1)
        precondition(totals.savedBytes == 40 && totals.percent == 40 && totals.active == 12 && totals.speed == 2)
        var missing = report
        missing.items[0].metrics.output = nil
        precondition(missing.totals.inputBytes == 0 && missing.totals.percent == nil)
        var test = report
        test.test = true
        test.items[0].test = true
        precondition(test.items[0].savedBytes == nil && test.totals.percent == nil)
        for invalid in [Settings(appleKbps: Int.max), Settings(appleKbps: 49), Settings(autoExportFormat: "../CSV")] {
            precondition((try? invalid.validatedProfile()) == nil)
        }
        let all = Array(repeating: report, count: 501) + [test]
        let history = ReportTotals.history(all)
        precondition(history.lifetime.completed == 501 && history.monthly.values.first?.savedBytes == 501 * 40)
        precondition(ReportTotals.byEncoder(all)["x265"]?.completed == 501)
        var clock = PauseClock()
        clock.setPaused(true, at: now)
        clock.setPaused(false, at: now.addingTimeInterval(5))
        precondition(clock.total() == 5)
        let invalidDirectory = folder.appendingPathComponent("not-a-directory")
        try Data().write(to: invalidDirectory)
        let invalidStore = ReportStore(directory: invalidDirectory)
        precondition((try? invalidStore.save(report)) == nil)
        try store.save(report)
        do {
            try store.export(report, format: "CSV", to: invalidDirectory) { _, _, file in try Data().write(to: file) }
            fatalError("Export unexpectedly succeeded")
        } catch {
            let retained = try store.load()
            precondition(retained.reports.map(\.id) == [report.id])
        }
        try Data("bad".utf8).write(to: store.directory.appendingPathComponent("bad.json"))
        let loaded = try store.load()
        precondition(loaded.reports.first?.id == report.id && loaded.unreadable == 1)
        for format in ["CSV", "HTML", "JSON", "PDF"] {
            try store.export(report, format: format, to: folder) { try ReportExport.write($0, format: $1, to: $2) }
            let url = folder.appendingPathComponent("Muxora-\(report.id.uuidString).\(format.lowercased())")
            let data = try Data(contentsOf: url)
            switch format {
            case "CSV": precondition(String(decoding: data, as: UTF8.self).contains("'=unsafe"))
            case "HTML":
                let text = String(decoding: data, as: UTF8.self)
                precondition(text.contains("<meter") && text.contains("&lt;clip&gt;"))
            case "JSON":
                let decoded = try JSONDecoder().decode(EncodingReport.self, from: data)
                precondition(decoded.id == report.id)
            default: precondition(data.starts(with: "%PDF".utf8))
            }
            do {
                try store.export(report, format: format, to: folder) { _, _, file in try Data().write(to: file) }
                fatalError("Existing report overwritten")
            } catch {
                let preserved = try Data(contentsOf: url)
                precondition(preserved == data)
            }
        }
        let old = try JSONEncoder().encode(Session())
        let restored = try JSONDecoder().decode(Session.self, from: old)
        precondition(restored.reportFolder == nil && restored.settings.reportsEnabled == nil)
        print("Report tests passed")
    }
}
