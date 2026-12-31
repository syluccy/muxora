import AppKit
import CoreText

private extension String {
    var htmlEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    var csvCell: String {
        let first = trimmingCharacters(in: .whitespacesAndNewlines).first
        let unsafe = first.map { "=+-@".contains($0) } ?? false
        return (unsafe ? "\"'" : "\"") + replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

private func paginatedPDF(_ document: NSAttributedString) throws -> Data {
    let data = NSMutableData()
    var bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
    guard let consumer = CGDataConsumer(data: data),
          let context = CGContext(consumer: consumer, mediaBox: &bounds, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let setter = CTFramesetterCreateWithAttributedString(document)
    let path = CGPath(rect: bounds.insetBy(dx: 40, dy: 48), transform: nil)
    var offset = 0
    var page = 1
    while offset < document.length {
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: offset, length: 0), path, nil)
        let count = CTFrameGetVisibleStringRange(frame).length
        guard count > 0 else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        context.textPosition = CGPoint(x: 40, y: 24)
        let footer = NSAttributedString(string: "Muxora   /   Encoding Report     •     \(page)",
                                        attributes: [.font: NSFont.systemFont(ofSize: 9)])
        CTLineDraw(CTLineCreateWithAttributedString(footer), context)
        context.endPDFPage()
        offset += count
        page += 1
    }
    context.closePDF()
    return data as Data
}

enum ReportText {
    static func bytes(_ value: Int64?) -> String {
        guard let value else { return "—" }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func decimal(_ value: Double?, _ suffix: String = "", digits: Int = 2) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.*f", digits, value) + suffix
    }

    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        if seconds < 60 { return decimal(seconds, " s", digits: 1) }
        return Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond))
    }

    static func savings(_ bytes: Int64?, _ percent: Double?) -> String {
        guard let bytes, let percent else { return "—" }
        let label = bytes < 0 ? "Larger by" : "Saved"
        return "\(label) \(self.bytes(abs(bytes))) (\(decimal(abs(percent), "%")))"
    }

    static func summary(_ totals: ReportTotals) -> String {
        "\(totals.completed) completed   ·   \(totals.failed) failed   ·   \(totals.skipped) skipped   ·   \(totals.cancelled) cancelled"
    }
}

extension EncodingReport {
    var heading: String {
        "\(test ? "Test clip" : settings.mode) · \(started.ISO8601Format()) – \(finished.ISO8601Format())\(cancelled ? " · Cancelled" : "")"
    }

    var configuration: String {
        guard settings.mode == "Encode" else { return settings.mode }
        let video: String
        switch settings.video {
        case "x265": video = "x265 · CRF \(settings.crf) · \(settings.preset) · \(settings.threads) threads"
        case "Apple HEVC":
            let target = settings.appleSavingsPercent.map { "Per-file target: \($0)% smaller" }
                ?? "\(settings.appleKbps ?? settings.videoMbps * 1000) kb/s"
            video = "Apple HEVC · \(target) · \(settings.hardwarePreference)"
        default: video = "Copy video"
        }
        return "\(video) · Audio: \(settings.audio) · Existing HEVC: \(settings.hevc)"
    }
}

extension ReportItem {
    var reportWarnings: [String] { job.plan.warnings + metrics.warnings }

    var quality: String {
        let psnr = metrics.psnrInfinite == true ? "∞" : ReportText.decimal(metrics.psnr, " dB")
        return "VMAF \(ReportText.decimal(metrics.vmaf))   ·   SSIM \(ReportText.decimal(metrics.ssim, digits: 4))   ·   PSNR \(psnr)"
    }

    var timing: String {
        "Elapsed \(ReportText.time(elapsed))   ·   Active \(ReportText.time(active))   ·   Paused \(ReportText.time(paused))   ·   Speed \(ReportText.decimal(speed, "×"))"
    }

    var performance: String {
        let target = job.plan.effectiveAppleKbps.map { " · Target \($0) kb/s" } ?? ""
        return "\(encoder)\(target)   ·   Average \(ReportText.decimal(metrics.averageFPS, " fps"))   ·   Peak \(ReportText.decimal(metrics.peakFPS, " fps"))"
    }

    var comparison: [(String, String, String)] {
        let before = job.media
        let after = metrics.output
        func row(_ name: String, _ value: (Media) -> String?) -> (String, String, String) {
            (name, value(before) ?? "—", after.flatMap(value) ?? "—")
        }
        func tracks(_ media: Media, _ kind: String) -> String {
            let list = media.tracks.filter { $0.kind == kind }.map { track in
                [track.codec, track.language, track.channels > 0 ? "\(track.channels) ch" : "", track.title]
                    .filter { !$0.isEmpty }.joined(separator: " · ")
            }
            return list.isEmpty ? "None" : list.joined(separator: "\n")
        }
        return [
            ("Size", ReportText.bytes(inputBytes), ReportText.bytes(outputBytes)),
            row("Duration") { $0.duration > 0 ? ReportText.time($0.duration) : nil },
            row("Video") { tracks($0, "Video") },
            row("Resolution") { media in
                guard let width = media.width, let height = media.height else { return nil }
                return "\(width) × \(height)"
            },
            row("Frame rate") { ReportText.decimal($0.fps, " fps", digits: 3) },
            row("Video bitrate") { $0.videoBitRate.map { ReportText.decimal(Double($0) / 1000, " kb/s") } },
            row("Total bitrate") { $0.bitRate.map { ReportText.decimal(Double($0) / 1000, " kb/s") } },
            row("Bit depth") { $0.bitDepth.map { "\($0) bit" } },
            row("Pixel format") { $0.pixelFormat },
            row("HDR") { $0.hdr.isEmpty ? nil : $0.hdr },
            row("Audio") { tracks($0, "Audio") },
            row("Subtitles") { tracks($0, "Subtitle") },
            row("Chapters") { String($0.chapters) }
        ]
    }
}

enum ReportExport {
    static let formats = ["HTML", "CSV", "JSON", "PDF"]

    static func write(_ report: EncodingReport, format: String, to url: URL) throws {
        let data: Data
        switch format {
        case "JSON":
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(report)
        case "CSV": data = Data(csv(report).utf8)
        case "HTML": data = Data(html(report).utf8)
        case "PDF": data = try pdf(report)
        default: throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url, options: .atomic)
    }

    private static func csv(_ report: EncodingReport) -> String {
        var headers = ["Source", "Output", "Status", "Encoder", "Input bytes", "Output bytes", "Saved bytes",
                       "Saved %", "Elapsed s", "Active s", "Paused s", "Speed x", "Average fps", "Peak fps",
                       "VMAF", "SSIM", "PSNR dB", "Warnings", "Detail", "Started", "Finished", "Settings", "Apple HEVC target kb/s"]
        headers += report.items.first?.comparison.dropFirst().flatMap { ["Before \($0.0)", "After \($0.0)"] } ?? []
        var lines = [headers.map(\.csvCell).joined(separator: ",")]
        func number<T: CustomStringConvertible>(_ value: T?) -> String { value?.description ?? "" }
        for item in report.items {
            let m = item.metrics
            let job = item.job
            var cells = [job.id.path.csvCell, (job.output?.path ?? "").csvCell, job.status.csvCell, item.encoder.csvCell]
            cells += [number(item.inputBytes), number(item.outputBytes), report.test ? "" : number(item.savedBytes), report.test ? "" : number(item.percent)]
            cells += [number(item.elapsed), number(item.active), number(item.paused), number(item.speed)]
            cells += [number(m.averageFPS), number(m.peakFPS), number(m.vmaf), number(m.ssim), m.psnrInfinite == true ? "Inf" : number(m.psnr)]
            cells += [item.reportWarnings.joined(separator: " | ").csvCell, job.detail.csvCell,
                      report.started.ISO8601Format(), report.finished.ISO8601Format(), report.configuration.csvCell, number(job.plan.effectiveAppleKbps)]
            cells += item.comparison.dropFirst().flatMap { [$0.1.csvCell, $0.2.csvCell] }
            lines.append(cells.joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    private static func overview(_ report: EncodingReport) -> [String] {
        let t = report.totals
        return [
            report.heading, report.configuration, "\(t.count) found · " + ReportText.summary(t),
            "\(ReportText.bytes(t.inputBytes)) → \(ReportText.bytes(t.outputBytes))" + (report.test || t.percent == nil ? "" : " · " + ReportText.savings(t.savedBytes, t.percent)),
            "Elapsed \(ReportText.time(t.elapsed)) · Active \(ReportText.time(t.active)) · Paused \(ReportText.time(t.paused))",
            "Media \(ReportText.time(t.duration)) · Speed \(ReportText.decimal(t.speed, "×"))"
        ]
    }

    private static func details(_ item: ReportItem, test: Bool) -> [String] {
        [
            item.job.id.path, item.job.output?.path ?? "", item.job.detail,
            test || item.percent == nil ? "" : ReportText.savings(item.savedBytes, item.percent),
            item.timing, item.performance, item.quality
        ].filter { !$0.isEmpty }
    }

    private static func html(_ report: EncodingReport) -> String {
        let t = report.totals
        let limit = max(1, t.inputBytes, t.outputBytes)
        func paragraphs(_ lines: [String]) -> String {
            lines.map { "<p>\($0.htmlEscaped)</p>" }.joined()
        }
        var page = """
        <!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <title>Muxora · Encoding Report</title><style>
        body{font:15px/1.45 system-ui;background:#f2f4fa;color:#1b2441;max-width:860px;margin:auto;padding:3vw;overflow-wrap:anywhere}
        section{background:white;border-radius:16px;padding:3%;margin:1em 0}h1,h2{color:#4345ab;margin:.3em 0}
        p{margin:.4em 0}table{width:100%;table-layout:fixed;border-collapse:collapse;text-align:left}
        td,th{padding:.45em;border-bottom:1px solid #e5e7ed;white-space:pre-line}th{color:#535b70}
        meter{width:65%;height:22px;vertical-align:middle}aside{color:#914300;font-weight:600}
        </style><body><h1>Muxora · Encoding Report</h1><section>\(paragraphs(overview(report)))
        <p>Input <meter max="\(limit)" value="\(t.inputBytes)"></meter> \(ReportText.bytes(t.inputBytes))</p>
        <p>Output <meter max="\(limit)" value="\(t.outputBytes)"></meter> \(ReportText.bytes(t.outputBytes))</p></section>
        """
        for item in report.items {
            page += "<section><h2>\(item.job.id.lastPathComponent.htmlEscaped) · \(item.job.status.htmlEscaped)</h2>"
            page += paragraphs(details(item, test: report.test)) + "<aside>\(paragraphs(item.reportWarnings))</aside>"
            page += "<table><tr><th>Media</th><th>Before</th><th>After</th></tr>"
            for (label, before, after) in item.comparison {
                page += "<tr><th>\(label)</th><td>\(before.htmlEscaped)</td><td>\(after.htmlEscaped)</td></tr>"
            }
            page += "</table></section>"
        }
        return page + "</body></html>"
    }

    private static func pdf(_ report: EncodingReport) throws -> Data {
        let document = NSMutableAttributedString()
        func line(_ text: String, size: CGFloat = 11, color: NSColor = .black) {
            let font = NSFont.systemFont(ofSize: size, weight: size > 11 ? .bold : .regular)
            document.append(NSAttributedString(string: text + "\n", attributes: [.font: font, .foregroundColor: color]))
        }
        line("Muxora · Encoding Report\n", size: 20, color: .systemIndigo)
        for value in overview(report) { line(value) }
        for item in report.items {
            line("\n\(item.job.id.lastPathComponent) · \(item.job.status)", size: 14, color: .systemIndigo)
            for value in details(item, test: report.test) { line(value) }
            for warning in item.reportWarnings { line(warning, color: .brown) }
            line("\nBefore → After", size: 12)
            for (label, before, after) in item.comparison { line("\(label): \(before) → \(after)") }
        }
        return try paginatedPDF(document)
    }
}
