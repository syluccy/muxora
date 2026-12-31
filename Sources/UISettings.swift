import SwiftUI

func folder(_ title: String, _ path: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.teal).font(.title3).frame(width: 23)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(path).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }.contentShape(Rectangle())
    }.buttonStyle(.plain).help(path)
}

func choice(_ name: String, _ value: Binding<String>, _ options: [String]) -> some View {
    LabeledContent(name) {
        Picker(name, selection: value) {
            ForEach(options, id: \.self) { Text($0) }
            if !options.contains(value.wrappedValue) { Text(value.wrappedValue).tag(value.wrappedValue) }
        }.labelsHidden().fixedSize()
    }
}

func number(_ name: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
    LabeledContent(name) {
        TextField(name, value: Binding(get: { value.wrappedValue }, set: {
            value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0))
        }), format: .number.grouping(.never)).labelsHidden().multilineTextAlignment(.trailing).frame(width: 70)
        Stepper(name, value: value, in: range).labelsHidden()
    }
}

func field(_ name: String, _ value: Binding<String>, _ hint: String) -> some View {
    LabeledContent(name) {
        TextField(name, text: value, prompt: Text(hint)).labelsHidden().frame(maxWidth: 310)
    }
}

let audioCodecs = ["Opus", "AAC", "AC3", "E-AC3", "FLAC"]

struct CodecEditor: View {
    @Binding var settings: Settings

    let job: Job?
    let destination: URL?
    @ViewState private var suggesting = false

    private func loadPicker(_ label: String, _ selection: Binding<String>) -> some View {
        LabeledContent(label) {
            Picker(label, selection: selection) {
                ForEach(Settings.loadLevels, id: \.self) { Text($0) }
                if selection.wrappedValue == "Custom" { Text("Custom").tag("Custom") }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 310)
        }
    }

    var body: some View {
        if settings.mode != "Encode" {
            Label("Switch to Encode to change codecs or create a test clip.", systemImage: "info.circle")
        }
        Group {
            Panel("Video", "film") {
                choice("Encoder", $settings.video, ["x265", "Apple HEVC", "Copy"])
                if settings.video != "Copy" {
                    choice("Existing HEVC", $settings.hevc, ["Copy video", "Skip file", "Re-encode"])
                    if settings.hevc == "Copy video" {
                        Text("Existing HEVC video is copied unchanged. The video settings below apply only when encoding.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if settings.video == "x265" {
                        loadPicker("CPU load", $settings.cpuLoad)
                        number("Threads", $settings.threads, 1...256)
                        Text("Light, Medium and High use 2, 4 and 6 x265 worker threads. Enter another count for a custom load.")
                            .font(.callout).foregroundStyle(.secondary)
                        number("Constant rate factor · lower is higher quality", $settings.crf, 0...51)
                        choice("Speed preset", $settings.preset, ["ultrafast", "superfast", "veryfast", "faster", "fast", "medium", "slow", "slower", "veryslow"])
                    } else {
                        loadPicker("Hardware preference", $settings.hardwarePreference)
                        Text("Light favors energy efficiency, Medium is automatic and High favors speed. Results depend on the hardware. These preferences do not limit CPU usage.")
                            .font(.callout).foregroundStyle(.secondary)
                        HStack {
                            number("Target bitrate (kb/s)", Binding(
                                get: { settings.appleKbps ?? settings.videoMbps * 1000 },
                                set: { settings.appleKbps = $0 }
                            ), 50...100000).disabled(settings.appleSavingsPercent != nil)
                            Button("Suggest bitrate…") { suggesting = true }.disabled(job == nil)
                        }
                        if let percent = settings.appleSavingsPercent {
                            LabeledContent("Per-file target: \(percent)% smaller") {
                                Button("Use manual bitrate") { settings.appleSavingsPercent = nil }
                            }
                        }
                        if job == nil {
                            Text("Add a video to preview a bitrate suggestion.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    choice("Resolution", $settings.resolution, ["Original", "720p", "1080p", "2160p"])
                    choice("Frame rate", $settings.fps, ["Original", "23.976", "24", "25", "29.97", "30", "50", "59.94", "60", "120"])
                }
            }
            Panel("Audio", "waveform") {
                choice("Codec", $settings.audio, ["Copy"] + audioCodecs)
                if settings.audio != "Copy" {
                    choice("Channels", $settings.channels, ["Stereo", "Original"])
                    if settings.audio != "FLAC" { number("Bitrate (kb/s)", $settings.bitrate, 64...512) }
                    if settings.audio == "Opus" {
                        Toggle("Variable bitrate", isOn: $settings.vbr)
                        number("Compression level", $settings.compression, 0...10)
                    }
                    Toggle("Normalize loudness", isOn: $settings.normalize)
                    field("Track title", $settings.audioTitle, "{codec} {channels}")
                }
            }
            Panel("Test clip", "scissors") {
                number("Start (seconds)", $settings.testStart, 0...86400)
                number("Duration (seconds)", $settings.testSeconds, 1...3600)
            }
        }.disabled(settings.mode != "Encode")
        .sheet(isPresented: $suggesting) {
            if let job {
                BitrateSuggestionView(settings: $settings, job: job, destination: destination,
                                      percent: settings.appleSavingsPercent ?? 25)
            }
        }
    }
}

private struct BitrateSuggestionView: View {
    @Binding var settings: Settings
    let job: Job
    let destination: URL?
    @ViewState var percent: Int
    @ViewState private var preview: Plan?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Suggest bitrate").font(.title2.bold())
            Text(job.media.url.lastPathComponent).lineLimit(2)
            if let size = job.media.sizeBytes {
                LabeledContent("Source size", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
            }
            if let rate = job.media.videoBitRate {
                LabeledContent("Source video bitrate", value: "\(rate / 1000) kb/s")
            }
            LabeledContent("Manual target", value: "\(settings.appleKbps ?? settings.videoMbps * 1000) kb/s")
            number("Target size reduction (%)", $percent, 1...90)
            Divider()
            if let preview, let result = preview.appleRecommendation, result.savingsPercent == percent {
                Text(result.explanation)
                if result.videoKbps == nil && job.media.tracks.contains(where: { $0.bitRate == nil }) {
                    Text("For a restored queue, choose Files → Rescan source to refresh stream measurements.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let rate = result.videoKbps { LabeledContent("Suggested video bitrate", value: "\(rate) kb/s") }
                if let size = result.estimatedBytes {
                    LabeledContent("Estimated output size", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                }
            } else if let preview, preview.appleRecommendation == nil {
                Text("This file has no Apple HEVC encode target under the current settings.")
            } else {
                ProgressView("Calculating…")
            }
            Text("Apply calculates a separate target for each file encoded with Apple HEVC. Files without a usable target are blocked.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply to batch") {
                    settings.appleSavingsPercent = percent
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(preview?.appleRecommendation?.videoKbps == nil || preview?.appleRecommendation?.savingsPercent != percent)
            }
        }.padding(24).frame(width: 490)
        .task(id: percent) {
            preview = nil
            var proposed = settings
            proposed.appleSavingsPercent = percent
            let result = await Task.detached { [job, destination, proposed] in
                Engine().plan(job.media, settings: proposed, source: job.root, destination: destination, test: false)
            }.value
            if !Task.isCancelled { preview = result }
        }
    }
}

struct FileEditor: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Panel("Source scan", "folder.badge.gearshape") {
            Toggle("Include subfolders", isOn: $model.settings.recursive)
            field("File extensions", $model.settings.extensions, "mkv mp4 mov")
            Button("Rescan source", action: model.scan).disabled(model.source == nil && model.jobs.isEmpty)
        }
        if model.settings.mode == "Quick Edit" {
            Panel("In-place editing", "pencil") {
                Toggle("Back up original files", isOn: $model.settings.backup)
                if !model.settings.chapters || !model.settings.metadata || !model.settings.languages.isEmpty {
                    Text("Quick Edit requires original chapters, metadata and track order.").foregroundStyle(.orange)
                    Button("Restore original container settings") {
                        model.settings.chapters = true
                        model.settings.metadata = true
                        model.settings.languages = ""
                    }
                }
            }
        } else {
            Panel("MKV output", "folder") {
                choice("Layout", $model.settings.layout, ["Encode subfolder", "Preserve structure", "Single folder"])
                if model.settings.layout == "Encode subfolder" {
                    field("Subfolder", $model.settings.subfolder, "encode")
                } else {
                    folder("Destination", model.destination?.path ?? "Choose folder…", "folder.fill", model.pickDestination)
                }
                choice("File names", $model.settings.naming, ["Automatic", "Original", "Custom"])
                if model.settings.naming == "Custom" {
                    field("Template", $model.settings.template, "{name}.{encoder}")
                }
                choice("Existing files", $model.settings.collision, ["Skip", "Number"])
            }
            Panel("Container", "archivebox") {
                Toggle("Keep chapters", isOn: $model.settings.chapters)
                Toggle("Keep metadata", isOn: $model.settings.metadata)
            }
        }
        Toggle("Clear track statistics", isOn: $model.settings.clearStats)
    }
}

struct AutomationEditor: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Panel("Power & notifications", "bolt") {
            Toggle("Prevent idle sleep while processing", isOn: $model.settings.awake)
            Toggle("Put the display to sleep when processing starts", isOn: $model.settings.displaySleep)
            Toggle("Notify when finished", isOn: $model.settings.notify)
            Toggle("Sleep this Mac after processing", isOn: $model.settings.sleepAfter)
            if model.settings.sleepAfter { number("Countdown (seconds)", $model.settings.sleepDelay, 10...86400) }
            if model.running {
                Text("Display sleep changes apply to the next queue. Other settings here take effect immediately.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Panel("Encoding reports", "chart.bar.doc.horizontal") {
            Toggle("Save and show a report after each queue", isOn: Binding(
                get: { model.settings.reportsEnabled ?? true },
                set: { model.settings.reportsEnabled = $0 }
            ))
            if model.settings.reportsEnabled ?? true {
                Toggle("Measure video quality after encoding", isOn: Binding(
                    get: { model.settings.qualityEnabled ?? false },
                    set: { model.settings.qualityEnabled = $0 }
                ))
                Text("Quality analysis adds processing time. Available metrics depend on the media and installed tools.")
                    .font(.callout).foregroundStyle(.secondary)
                choice("Automatically export", Binding(
                    get: { model.settings.autoExportFormat ?? "Off" },
                    set: { model.settings.autoExportFormat = $0 == "Off" ? nil : $0 }
                ), ["Off"] + ReportExport.formats)
                if model.settings.autoExportFormat != nil {
                    folder("Export folder", (model.reportFolder ?? model.defaultExportFolder).path, "folder.fill", model.pickReportFolder)
                    if model.reportFolder != nil { Button("Use default folder") { model.reportFolder = nil } }
                }
                Text("Reports include local file paths and metadata. Review before sharing.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.disabled(model.running)
        Panel("Media tools", "wrench.and.screwdriver") {
            ForEach(model.tools.keys.sorted(), id: \.self) { key in
                let found = model.tools[key] == true
                LabeledContent(key) {
                    Label(found ? "Available" : "Missing", systemImage: found ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(found ? Color.teal : Color.orange)
                }
            }
        }
        Panel("Updates", "arrow.down.circle") {
            Toggle("Automatically check for updates", isOn: $model.autoUpdate)
            HStack {
                Button("Check now", action: model.checkUpdates)
                if let url = model.updateURL { Link("View release", destination: url) }
            }
            Text(model.updateStatus).foregroundStyle(.secondary).textSelection(.enabled)
        }.disabled(model.running)
    }
}
