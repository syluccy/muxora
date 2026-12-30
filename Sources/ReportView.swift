import SwiftUI
import Charts
import UniformTypeIdentifiers

struct ReportView: View {
    @ObservedObject var model: AppModel
    @ViewState private var selected: UUID?
    @ViewState private var lifetime = false
    @ViewState private var exportError: String?

    private var report: EncodingReport? {
        model.reports.first { $0.id == selected } ?? model.reports.first
    }

    var body: some View {
        HStack {
            Picker("View", selection: $lifetime) {
                Text("Queue").tag(false)
                Text("Lifetime").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 190)
            Spacer()
            if !lifetime, let report {
                Picker("Queue", selection: Binding(get: { report.id }, set: { selected = $0 })) {
                    ForEach(model.reports) { entry in
                        Text("\(entry.finished.ISO8601Format()) · \(entry.test ? "Test" : entry.settings.mode) · \(entry.items.count) files").tag(entry.id)
                    }
                }.labelsHidden().frame(maxWidth: 330)
                Menu("Export…") {
                    ForEach(ReportExport.formats, id: \.self) { format in
                        Button(format) { export(report, format) }
                    }
                }.fixedSize().disabled(model.countdown != nil).help("Exports include local file paths and metadata.")
            }
        }.onChange(of: model.reports.first?.id) { _, id in selected = id; lifetime = false }
        .alert("Export failed", isPresented: Binding(get: { exportError != nil }, set: { _ in exportError = nil })) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "") }
        if lifetime {
            statistics
        } else if let report {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if report.id == model.reports.first?.id, model.message.contains("Report saved, export failed") {
                        Label(model.message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    Text(report.heading).font(.headline)
                    Text(report.configuration).foregroundStyle(.secondary)
                    ReportSummary(totals: report.totals, test: report.test)
                    ForEach(report.items) { item in
                        ReportFile(item: item, test: report.test)
                        Divider()
                    }
                }.padding(.trailing, 10)
            }.id(report.id)
        } else {
            ContentUnavailableView("No reports yet", systemImage: "chart.bar",
                                   description: Text("Enable reporting in Automation and finish a queue."))
        }
    }

    private var statistics: some View {
        let totals = model.lifetime
        let months = model.monthly
        let encoders = model.encoderTotals
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("\(totals.batches) recorded queues · Test clips excluded").font(.headline)
                ReportSummary(totals: totals, test: false)
                if !months.isEmpty {
                    Panel("Monthly savings · GB", "chart.bar") {
                        Chart(months.keys.sorted(), id: \.self) { month in
                            let gb = Double(months[month]?.savedBytes ?? 0) / 1e9
                            BarMark(x: .value("Month", month), y: .value("GB saved", gb))
                                .foregroundStyle(gb < 0 ? Color.orange : Color.teal)
                        }.frame(height: 125)
                    }
                }
                Panel("Encoder comparison", "cpu") {
                    ForEach(["Apple HEVC", "x265", "Copy"], id: \.self) { name in
                        let t = encoders[name] ?? ReportTotals()
                        LabeledContent(name) {
                            Text("\(t.completed) files  ·  \(ReportText.decimal(t.speed, "×"))  ·  \(ReportText.savings(t.savedBytes, t.percent))")
                        }
                    }
                }
            }.padding(.trailing, 10)
        }
    }

    private func export(_ report: EncodingReport, _ format: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Muxora-\(report.id.uuidString).\(format.lowercased())"
        panel.directoryURL = model.reportFolder
        panel.message = "The report contains local file paths and media metadata."
        if let type = UTType(filenameExtension: format.lowercased()) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try ReportExport.write(report, format: format, to: url) }
        catch { exportError = error.localizedDescription }
    }
}

private struct ReportSummary: View {
    let totals: ReportTotals
    let test: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(totals.count) found   ·   " + ReportText.summary(totals)).font(.headline)
            HStack(spacing: 22) {
                metric("Input", ReportText.bytes(totals.inputBytes))
                metric("Output", ReportText.bytes(totals.outputBytes))
                if !test, totals.percent != nil {
                    metric("Storage", ReportText.savings(totals.savedBytes, totals.percent))
                        .foregroundStyle(totals.savedBytes < 0 ? Color.orange : Color.teal)
                }
                Spacer()
                metric("Media", ReportText.time(totals.duration))
                metric("Speed", ReportText.decimal(totals.speed, "×"))
            }
            Text("Elapsed \(ReportText.time(totals.elapsed))   ·   Active \(ReportText.time(totals.active))   ·   Paused \(ReportText.time(totals.paused))")
            Text(test ? "Full source and test clip sizes are not directly comparable." : "Size totals include completed files with measured sizes on both sides.")
                .font(.caption).foregroundStyle(.secondary)
        }.monospacedDigit().padding(14).background(.indigo.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold())
        }
    }
}

private struct ReportFile: View {
    let item: ReportItem
    let test: Bool

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 9) {
                Text(item.job.id.path).foregroundStyle(.secondary)
                if let url = item.job.output { Button(url.path) { reveal(url) }.buttonStyle(.link) }
                if !item.job.detail.isEmpty { Text(item.job.detail) }
                Text(item.performance)
                Text(item.quality)
                Grid(alignment: .leading, horizontalSpacing: 15, verticalSpacing: 7) {
                    GridRow { Text("Media"); Text("Before"); Text("After") }.font(.headline)
                    ForEach(item.comparison, id: \.0) { row in
                        GridRow(alignment: .top) {
                            Text(row.0).foregroundStyle(.secondary)
                            Text(row.1).frame(maxWidth: .infinity, alignment: .leading)
                            Text(row.2).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }.textSelection(.enabled).padding(.top, 8)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(item.job.id.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if !test, let saved = item.savedBytes {
                        Text(ReportText.savings(saved, item.percent)).foregroundStyle(saved < 0 ? Color.orange : Color.teal)
                    }
                    Text(item.job.status).fontWeight(.medium)
                }
                Text(item.timing).foregroundStyle(.secondary)
                ForEach(Array(item.reportWarnings.enumerated()), id: \.offset) { _, warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
        }
    }
}
