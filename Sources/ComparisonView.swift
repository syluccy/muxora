import SwiftUI
import ImageIO

@MainActor
private final class ComparisonSession: ObservableObject {
    @Published var running = false
    @Published var stopping = false
    @Published var fraction = 0.0
    @Published var status = ""
    @Published var results: [ComparisonResult] = []
    @Published var measuredTarget: Double?
    private var engine: Engine?
    private var scratch: URL?

    func start(_ media: Media, settings: Settings, manualStart: Double?, qualityTarget: Double?) {
        guard !running else { return }
        close()
        measuredTarget = qualityTarget
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Muxora-comparison-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                   attributes: [.posixPermissions: 0o700])
        } catch {
            status = error.localizedDescription
            return
        }
        scratch = folder
        let worker = Engine()
        engine = worker
        running = true
        stopping = false
        fraction = 0
        status = "Preparing samples…"
        Task {
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try worker.compare(media, settings: settings, sceneCount: 3, secondsPerScene: 5,
                                       manualStart: manualStart, scratch: folder, qualityTarget: qualityTarget) { fraction, message in
                        Task { @MainActor in
                            guard self.engine === worker, !self.stopping else { return }
                            self.fraction = fraction
                            self.status = message
                        }
                    }
                }.value
                if !stopping { results = output }
                status = stopping ? "Comparison cancelled." : "Comparison complete."
            } catch {
                status = stopping ? "Comparison cancelled." : error.localizedDescription
            }
            engine = nil
            running = false
            stopping = false
            if results.isEmpty { removeSamples() }
        }
    }

    func cancel() {
        guard running, !stopping else { return }
        stopping = true
        status = "Cancelling…"
        engine?.cancel()
    }

    func close() {
        if running { cancel(); return }
        results = []
        removeSamples()
    }

    private func removeSamples() {
        guard let scratch else { return }
        do {
            try FileManager.default.removeItem(at: scratch)
            self.scratch = nil
        } catch {
            status = "Could not remove temporary samples: \(error.localizedDescription)"
        }
    }
}

struct ComparisonView: View {
    @ObservedObject var model: AppModel
    let job: Job
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = ComparisonSession()
    @ViewState private var manual = false
    @ViewState private var startSeconds = 0.0
    @ViewState private var appleRate: Int
    @ViewState private var crf: Int
    @ViewState private var goal = 95.0
    @ViewState private var scene = 0
    @ViewState private var frame = 0
    @ViewState private var actualPixels = false
    @ViewState private var center = CGPoint(x: 0.5, y: 0.5)

    init(model: AppModel, job: Job) {
        self.model = model
        self.job = job
        _appleRate = ViewState(initialValue: job.plan.effectiveAppleKbps ?? model.settings.appleKbps ?? model.settings.videoMbps * 1000)
        _crf = ViewState(initialValue: model.settings.crf)
    }

    private var original: ComparisonResult? { session.results.first { $0.settings.video == "Copy" } }
    private var reference: [ComparisonFrame] {
        if let original, !original.frames.isEmpty { return original.frames }
        return session.results.first { !$0.frames.isEmpty }?.frames ?? []
    }
    private var scenes: [Int] { Set(reference.map(\.sceneIndex)).sorted() }
    private var frames: [ComparisonFrame] { reference.filter { $0.sceneIndex == scene } }
    private var timestamp: Double? { frames.indices.contains(frame) ? frames[frame].timestamp : nil }
    private var valid: Bool {
        (50...100000).contains(appleRate) && (0...51).contains(crf) &&
        (!manual || (startSeconds.isFinite && startSeconds >= 0 && startSeconds < job.media.duration))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Compare encoding options").font(.title2.bold())
                Spacer()
                Button("Close") { dismiss() }.disabled(session.running).keyboardShortcut(.cancelAction)
            }
            Text(job.id.lastPathComponent).font(.headline).lineLimit(1).help(job.id.path)
            Text("Source · \(ReportText.bytes(job.media.sizeBytes)) · \(ReportText.time(job.media.duration)) · \(job.media.width ?? 0) × \(job.media.height ?? 0)")
                .foregroundStyle(.secondary)
            Divider()
            HStack {
                Picker("Scenes", selection: $manual) {
                    Text("Automatic").tag(false)
                    Text("Manual").tag(true)
                }.pickerStyle(.segmented).frame(width: 245)
                if manual {
                    TextField("Start (s)", value: $startSeconds, format: .number)
                        .frame(width: 140)
                } else {
                    Text("Up to 3 scenes · 5 seconds each").foregroundStyle(.secondary)
                }
                Spacer()
            }.disabled(session.running)
            HStack {
                TextField("Apple HEVC (kb/s)", value: $appleRate, format: .number.grouping(.never))
                    .frame(width: 200).disabled(session.running)
                Stepper("x265 CRF \(crf)", value: $crf, in: 0...51)
                    .disabled(session.running)
                Spacer()
                if session.running {
                    Button("Cancel", action: session.cancel).disabled(session.stopping)
                } else {
                    Button(session.results.isEmpty ? "Compare samples" : "Compare again") { run() }
                        .buttonStyle(.borderedProminent).disabled(!valid)
                }
            }
            HStack {
                Stepper("Quality goal (VMAF): \(Int(goal))", value: $goal, in: 0...100, step: 1)
                Text("Search tests additional settings on the selected samples.").foregroundStyle(.secondary)
                Spacer()
                Button("Find smallest qualifying encode") { run(qualityTarget: goal) }.disabled(!valid)
            }.disabled(session.running)
            if !valid { Text("Enter 50–100000 kb/s and a start time within the source.").foregroundStyle(.orange) }
            if let rate = job.media.videoBitRate ?? job.media.bitRate, rate > 0, appleRate > rate / 1000 {
                Text("Apple target exceeds the source \(job.media.videoBitRate == nil ? "total" : "video") bitrate (\(rate / 1000) kb/s).").font(.caption).foregroundStyle(.orange)
            }
            if session.running { ProgressView(value: session.fraction) }
            if !session.status.isEmpty { Text(session.status).foregroundStyle(.secondary).lineLimit(2) }
            if !session.results.isEmpty {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let target = session.measuredTarget {
                            recommendation(target)
                            Text("Estimates cover tested settings only. Other scenes may score lower or use more space.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !scenes.isEmpty {
                            frameControls
                        }
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(session.results.indices, id: \.self) { i in
                                column(session.results[i])
                            }
                        }
                        Text("Results use the last measured settings and frames. Copy projects the remuxed file size. Ranges show variation between scenes.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20).frame(width: 880, height: 610)
        .interactiveDismissDisabled(session.running)
        .onDisappear { session.close() }
    }

    private func recommendation(_ target: Double) -> some View {
        let candidates = session.results.filter { $0.settings.video != "Copy" }
        let incomplete = original?.searchHasIncompleteScores ?? true
        let winner = candidates.first(where: \.recommended)
        let scoresMetGoal = candidates.contains {
            $0.error == nil && $0.qualityError == nil && ($0.estimatedBytes ?? 0) > 0 &&
            $0.sceneScores.allSatisfy(\.isFinite) && ($0.sceneScores.min() ?? -.infinity) >= target
        }

        return GroupBox("Quality goal (VMAF): \(Int(target)) on every sample") {
            VStack(alignment: .leading, spacing: 5) {
                if let winner, let worst = winner.sceneScores.min(), let size = winner.estimatedBytes {
                    Text("Recommended: \(winner.title) · \(encodingDescription(winner.settings))")
                        .font(.headline)
                    Text("Worst sampled VMAF: \(ReportText.decimal(worst, "", digits: 2))")
                    Text("Estimated size: \(ReportText.bytes(size)) · \(sourceReduction(from: size))")
                    Text("Estimated processing time: \(winner.estimatedSeconds.map(ReportText.time) ?? "—")")
                    if incomplete {
                        Text("Some tested options had incomplete VMAF scores and were excluded.")
                            .foregroundStyle(.secondary)
                    }
                } else if incomplete {
                    Text("Search inconclusive").font(.headline)
                    Text("Some options have incomplete VMAF scores. No verified encode meets the goal and saves space.")
                } else if scoresMetGoal, (original?.estimatedBytes ?? 0) <= 0 || (job.media.sizeBytes ?? 0) <= 0 {
                    Text("Size savings unavailable").font(.headline)
                    Text("An encode met the goal. The source or video-copy size is unavailable.")
                } else {
                    Text("Use video copy").font(.headline)
                    if scoresMetGoal {
                        Text("Qualifying encodes did not improve on both source and projected copy size.")
                    } else {
                        Text("No tested encode met the goal on every sample.")
                    }
                    if let original {
                        if let size = original.estimatedBytes {
                            Text("Estimated copy size: \(ReportText.bytes(size))")
                        }
                        if let time = original.estimatedSeconds {
                            Text("Estimated copy time: \(ReportText.time(time))")
                        }
                    }
                }
                if let failures = original?.hiddenCandidateFailures, !failures.isEmpty {
                    DisclosureGroup("Other tested settings with errors") {
                        ForEach(failures.indices, id: \.self) { index in
                            Text(failures[index])
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sourceReduction(from estimatedSize: Int64) -> String {
        guard let sourceSize = job.media.sizeBytes, sourceSize > 0 else { return "Source reduction unavailable" }
        let reduction = (1 - Double(estimatedSize) / Double(sourceSize)) * 100
        return ReportText.decimal(reduction, "% smaller than source", digits: 1)
    }

    private func encodingDescription(_ settings: Settings) -> String {
        if settings.video == "Copy" { return "Original video frames" }
        if settings.video == "x265" { return "CRF \(settings.crf) · \(settings.preset)" }
        return "\(settings.appleKbps ?? settings.videoMbps * 1000) kb/s"
    }

    private var frameControls: some View {
        VStack(alignment: .leading) {
            HStack {
                Picker("Scene", selection: $scene) {
                    ForEach(scenes, id: \.self) { Text("\($0 + 1)").tag($0) }
                }.frame(width: 110).onChange(of: scene) { _, _ in frame = 0 }
                if frames.count > 1 {
                    Slider(value: Binding(get: { Double(frame) }, set: { frame = Int($0.rounded()) }),
                           in: 0...Double(frames.count - 1), step: 1) { Text("Frame") }
                }
                if let timestamp { Text(ReportText.decimal(timestamp, " s", digits: 3)).monospacedDigit() }
                Spacer()
                Toggle("Actual pixels", isOn: $actualPixels)
            }
            if actualPixels {
                HStack {
                    Slider(value: $center.x, in: 0...1) { Text("Horizontal position") }
                    Slider(value: $center.y, in: 0...1) { Text("Vertical position") }
                }
            }
        }
    }

    private func column(_ result: ComparisonResult) -> some View {
        let source = result.settings.video == "Copy"
        let picture = result.frames.first { $0.sceneIndex == scene && $0.timestamp == timestamp }
        return VStack(alignment: .leading, spacing: 7) {
            Text(source ? "Original / copy" : result.title).font(.headline)
            ComparisonPicture(url: picture?.url, actualPixels: actualPixels, center: center)
                .frame(height: 145)
            if let error = result.error {
                Text(error).foregroundStyle(.orange).textSelection(.enabled)
            } else {
                Text(encodingDescription(result.settings))
                if let worst = result.sceneScores.min() {
                    Text("Worst VMAF · \(ReportText.decimal(worst, "", digits: 2))").bold()
                    ForEach(result.sceneScores.indices, id: \.self) { index in
                        Text("Scene \(index + 1) · \(ReportText.decimal(result.sceneScores[index], "", digits: 2))")
                    }
                }
                if let error = result.qualityError {
                    Text(error).foregroundStyle(.orange).textSelection(.enabled)
                }
                Text("Projected size · \(ReportText.bytes(result.estimatedBytes))")
                if let range = result.bytesRange {
                    Text("\(ReportText.bytes(range.lowerBound)) – \(ReportText.bytes(range.upperBound))").foregroundStyle(.secondary)
                }
                Text("Projected time · \(result.estimatedSeconds.map(ReportText.time) ?? "—")")
                if let range = result.secondsRange {
                    Text("\(ReportText.time(range.lowerBound)) – \(ReportText.time(range.upperBound))").foregroundStyle(.secondary)
                }
                if !source, let original {
                    let hasVideo = original.previewClips[scene] != nil && result.previewClips[scene] != nil
                    let hasStills = original.frames.contains { referenceFrame in
                        referenceFrame.sceneIndex == scene && result.frames.contains {
                            $0.sceneIndex == scene && $0.timestamp == referenceFrame.timestamp
                        }
                    }
                    Button("Open full-screen A/B") {
                        ABComparisonViewer.open(original: original, candidate: result, sceneIndex: scene)
                    }
                    .disabled(!hasVideo && !hasStills)
                }
                Button("Use \(source ? "video copy" : result.title) for queue") { apply(result.settings) }
            }
        }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func run(qualityTarget: Double? = nil) {
        var settings = model.settings
        settings.appleSavingsPercent = nil
        settings.appleKbps = appleRate
        settings.crf = crf
        scene = 0
        frame = 0
        session.start(job.media, settings: settings, manualStart: manual ? startSeconds : nil, qualityTarget: qualityTarget)
    }

    private func apply(_ option: Settings) {
        var settings = model.settings
        settings.video = option.video
        if option.video != "Copy" { settings.hevc = "Re-encode" }
        if option.video == "Apple HEVC" {
            settings.appleSavingsPercent = nil
            settings.appleKbps = option.appleKbps
        }
        if option.video == "x265" {
            settings.crf = option.crf
            settings.preset = option.preset
        }
        model.settings = settings
        dismiss()
    }
}

private struct ComparisonPicture: View {
    let url: URL?
    let actualPixels: Bool
    let center: CGPoint
    @Environment(\.displayScale) private var scale
    @ViewState private var bitmap: CGImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let bitmap {
                    if actualPixels {
                        let w = min(CGFloat(bitmap.width), geo.size.width * scale).rounded(.down)
                        let h = min(CGFloat(bitmap.height), geo.size.height * scale).rounded(.down)
                        let x = ((CGFloat(bitmap.width) - w) * center.x).rounded(.down)
                        let y = ((CGFloat(bitmap.height) - h) * center.y).rounded(.down)
                        if let detail = bitmap.cropping(to: CGRect(x: x, y: y, width: w, height: h)) {
                            Image(decorative: detail, scale: scale).interpolation(.none)
                        }
                    } else {
                        Image(decorative: bitmap, scale: 1).resizable().scaledToFit()
                    }
                } else { Text("Frame unavailable").foregroundStyle(.white) }
            }.frame(width: geo.size.width, height: geo.size.height).clipped()
        }.task(id: url) {
            bitmap = nil
            guard let url else { return }
            let image = await Task.detached(priority: .userInitiated) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil as CGImage? }
                return CGImageSourceCreateImageAtIndex(source, 0, nil)
            }.value
            if !Task.isCancelled { bitmap = image }
        }
    }
}
