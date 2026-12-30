import SwiftUI

struct Panel<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    init(_ title: String, _ symbol: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: symbol).foregroundStyle(.indigo).font(.title3)
                Text(title).font(.headline)
            }
            Divider()
            content
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.secondary.opacity(0.16)))
    }
}

struct InspectorView: View {
    let job: Job?
    let open: () -> Void
    let busy: Bool
    let quick: Bool
    let createRule: (Track, String) -> Void

    var body: some View {
        if let job {
            VStack(alignment: .leading, spacing: 6) {
                Text(job.id.lastPathComponent).font(.title2.bold()).textSelection(.enabled)
                Text(job.id.path).foregroundStyle(.secondary).textSelection(.enabled)
                HStack(spacing: 16) {
                    Label(Duration.seconds(job.media.duration).formatted(.time(pattern: .hourMinuteSecond)), systemImage: "clock")
                    Label("\(job.media.chapters) chapters", systemImage: "bookmark")
                    if !job.media.hdr.isEmpty { Text(job.media.hdr).fontWeight(.semibold) }
                    Spacer()
                    Button("Show in Finder") { reveal(job.id) }.buttonStyle(.link)
                }.font(.callout)
                if !job.detail.isEmpty { Text(job.detail).textSelection(.enabled) }
            }
            Panel("Planned output", "arrow.triangle.branch") { PlanView(plan: job.plan) }
            Panel("Source tracks · \(job.media.tracks.count)", "square.stack.3d.up") {
                ForEach(job.media.tracks) { track in
                    HStack {
                        TrackRow(track: track)
                        Spacer()
                        if track.kind == "Audio" || track.kind == "Subtitle" {
                            Menu("Create rule") {
                                Button("Rename") { createRule(track, "Rename") }
                                if !quick {
                                    if track.kind == "Audio" {
                                        Button("Add stereo") { createRule(track, "Add stereo") }
                                        Button("Convert to stereo") { createRule(track, "Convert to stereo") }
                                    }
                                    Button("Remove") { createRule(track, "Remove") }
                                }
                            }.fixedSize().disabled(busy).help("Insert a batch rule matching this language and codec")
                        }
                    }
                    if track.id != job.media.tracks.last?.id { Divider() }
                }
            }
        } else {
            VStack(spacing: 15) {
                Image(systemName: "film.stack").font(.system(size: 54, weight: .light))
                    .foregroundStyle(LinearGradient(colors: [.teal, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(busy ? "Reading media…" : "Build your queue").font(.title.bold())
                Text("Drop files or folders anywhere in this window to inspect their tracks and preview the output.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 350)
                Button("Choose media…", action: open).controlSize(.large).buttonStyle(.borderedProminent).disabled(busy)
            }.frame(maxWidth: .infinity).padding(.vertical, 48)
            Panel("Choose a workflow", "arrow.triangle.branch") {
                workflow("Encode", "Compress video or audio and apply track rules.")
                workflow("Remux", "Copy video and apply track rules, including optional stereo conversion.")
                workflow("Quick Edit", "Change MKV metadata directly in the source files.")
            }
        }
    }

    private func workflow(_ title: String, _ detail: String) -> some View {
        HStack {
            Text(title).fontWeight(.medium).frame(width: 86, alignment: .leading)
            Text(detail).foregroundStyle(.secondary)
        }
    }
}

struct TrackRow: View {
    let track: Track
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: track.kind == "Audio" ? "waveform" : track.kind == "Subtitle" ? "captions.bubble" : "film")
                .foregroundStyle(track.kind == "Audio" ? Color.teal : Color.indigo)
                .frame(width: 34, height: 34).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text("#\(track.id)  \(track.kind)   ·   \(track.codec.uppercased())   \(track.channels > 0 ? "\(track.channels) ch" : "")")
                    .fontWeight(.medium)
                Text([track.language, track.title, track.dispositions.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    .foregroundStyle(.secondary)
                if !track.stats.isEmpty { Text(track.stats.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary) }
            }.textSelection(.enabled)
        }
    }
}

struct PlanView: View {
    let plan: Plan
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(plan.summary, systemImage: plan.blocked ? "xmark.octagon.fill" : plan.skip ? "forward.end.fill" : "checkmark.circle.fill")
                .foregroundStyle(plan.blocked ? Color.red : plan.skip ? Color.orange : Color.teal).fontWeight(.semibold)
            if let output = plan.output { Text(output.path).foregroundStyle(.secondary) }
            ForEach(plan.details.indices, id: \.self) { i in Text(plan.details[i]) }
            ForEach(plan.warnings.indices, id: \.self) { i in
                Label(plan.warnings[i], systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }.textSelection(.enabled)
    }
}
