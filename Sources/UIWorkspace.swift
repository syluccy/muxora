import SwiftUI

typealias ViewState<Value> = SwiftUI.State<Value>

enum WorkspaceTab: String, CaseIterable {
    case overview = "Inspector", rules = "Track Rules", codecs = "Encoding", files = "Files", power = "Automation"
    var icon: String {
        switch self {
        case .overview: "rectangle.and.text.magnifyingglass"
        case .rules: "list.bullet.indent"
        case .codecs: "slider.horizontal.3"
        case .files: "folder"
        case .power: "bolt"
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ViewState private var page = WorkspaceTab.overview
    @ViewState private var sheet: WorkspaceSheet?
    @ViewState private var dropping = false
    @ViewState private var confirmStop = false
    @ViewState private var comparison: Job?

    private var busy: Bool { model.running || model.scanning || model.comparing }
    private var selected: Job? { model.jobs.first { $0.id == model.selected } ?? model.jobs.first }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar.frame(width: 264).background(.thinMaterial)
                Divider()
                VStack(spacing: 0) {
                    header
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if model.settings.mode == "Quick Edit" {
                                Label("Quick Edit changes the original MKV files. Review the backup setting before starting.", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            }
                            switch page {
                            case .overview:
                                InspectorView(job: selected, open: model.pickSource, busy: busy, quick: model.settings.mode == "Quick Edit") { track, action in
                                    let tracks = selected?.media.tracks.filter { $0.kind == track.kind } ?? []
                                    var rule = Rule(kind: track.kind, language: track.language, codec: track.codec, action: action)
                                    if action == "Rename" { rule.title = track.title }
                                    if action == "Add stereo" || action == "Convert to stereo" {
                                        rule.title = "{language} {codec} {channels}"
                                    }
                                    if tracks.filter({ rule.matches($0, 0) }).count > 1,
                                       let index = tracks.firstIndex(where: { $0.id == track.id }) {
                                        rule.position = index + 1
                                    }
                                    model.settings.rules.insert(rule, at: 0)
                                    page = .rules
                                }
                            case .rules:
                                RuleEditor(settings: $model.settings, media: selected?.media).disabled(busy)
                            case .codecs:
                                CodecEditor(settings: $model.settings, job: selected, destination: model.destination).disabled(busy)
                            case .files:
                                FileEditor(model: model).disabled(busy)
                            case .power:
                                AutomationEditor(model: model).disabled(model.scanning)
                            }
                        }.frame(maxWidth: 980, alignment: .leading).padding(22)
                            .frame(maxWidth: .infinity)
                    }.id(page)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 955, minHeight: 640)
        .tint(.indigo)
        .overlay {
            if dropping && !busy {
                RoundedRectangle(cornerRadius: 14).strokeBorder(.indigo, lineWidth: 3).padding(5).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !busy, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            model.add(urls)
            return true
        } isTargeted: { dropping = $0 }
        .onChange(of: model.reports.first?.id) { _, id in
            if id != nil { sheet = .reports }
        }
        .sheet(item: $sheet) { dialog in
            WorkspaceDialog(model: model, sheet: dialog) { sheet = .reports }
        }
        .sheet(item: $comparison, onDismiss: { model.comparing = false }) { job in
            ComparisonView(model: model, job: job)
        }
        .alert("Cancel the queue?", isPresented: $confirmStop) {
            Button("Continue", role: .cancel) {}
            Button("Cancel queue", role: .destructive) { model.cancel() }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "play.square.stack.fill").font(.title)
                    .foregroundStyle(.white).frame(width: 38, height: 38)
                    .background(LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 10))
                Text("Muxora").font(.system(size: 22, weight: .bold, design: .rounded))
                Spacer()
                Button { sheet = .reports } label: { Image(systemName: "chart.bar.fill") }
                    .buttonStyle(.borderless).help("Encoding reports and lifetime statistics")
                Button { sheet = .history } label: { Image(systemName: "clock.arrow.circlepath") }
                    .buttonStyle(.borderless).help("Queue history")
            }.padding(.top, 4)
            VStack(spacing: 12) {
                folder("Source", model.source?.path ?? "Add files or folders…", "folder.fill", model.pickSource)
                folder("Destination", destinationText, "folder.badge.plus", model.pickDestination)
                    .disabled(model.settings.mode == "Quick Edit")
            }.disabled(busy)
            Divider()
            HStack {
                Text("Queue").font(.headline)
                Text("\(model.jobs.count)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                if model.scanning { ProgressView().controlSize(.small) }
                Button(action: model.scan) { Image(systemName: "arrow.clockwise") }
                    .help("Scan source again").disabled(busy || model.source == nil)
                Button(action: model.clear) { Image(systemName: "trash") }
                    .help("Clear queue").disabled(busy || model.jobs.isEmpty)
            }.buttonStyle(.borderless)
            if model.jobs.isEmpty {
                VStack(spacing: 9) {
                    Image(systemName: "square.and.arrow.down").font(.title2)
                    Text(model.scanning ? "Scanning…" : "Drop files or folders here")
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 30)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.4), style: StrokeStyle(dash: [5, 4])))
                Spacer()
            } else {
                List(model.jobs, selection: $model.selected) { job in
                    QueueRow(job: job).tag(job.id)
                        .contextMenu {
                            Button("Show in Finder") { reveal(job.id) }
                            if let url = job.output { Button("Reveal output") { reveal(url) } }
                            if ["Failed", "Cancelled"].contains(job.status) {
                                Button("Retry") { model.retry(job) }.disabled(busy)
                            }
                            Button("Remove from queue") { model.remove(job) }.disabled(busy)
                        }
                }.listStyle(.sidebar).scrollContentBackground(.hidden).padding(.horizontal, -12)
            }
            Button(action: model.pickSource) { Label("Add media…", systemImage: "plus").frame(maxWidth: .infinity) }
                .controlSize(.large).disabled(busy)
        }.padding(16)
    }

    private var destinationText: String {
        let s = model.settings
        if s.mode == "Quick Edit" { return "Original files" }
        if s.layout == "Encode subfolder" { return "\(s.subfolder)/ · Next to source" }
        return model.destination?.path ?? s.layout
    }

    private var header: some View {
        VStack(spacing: 16) {
            HStack {
                Picker("Mode", selection: $model.settings.mode) {
                    ForEach(["Encode", "Remux", "Quick Edit"], id: \.self) { Text($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 375).disabled(busy)
                Spacer()
                Button("Compare encoding options…") {
                    guard let job = model.jobs.first(where: { $0.id == model.selected }) else { return }
                    model.cancelSleep()
                    model.comparing = true
                    comparison = job
                }.disabled(busy || model.settings.mode != "Encode" || model.selected == nil)
                Button { sheet = .profiles } label: { Label("Profiles", systemImage: "square.stack.3d.up") }
                    .disabled(busy)
            }
            HStack(spacing: 0) {
                ForEach(WorkspaceTab.allCases, id: \.self) { tab in
                    Button { page = tab } label: {
                        Label(tab.rawValue, systemImage: tab.icon).fontWeight(page == tab ? .semibold : .regular)
                            .foregroundStyle(page == tab ? Color.indigo : Color.secondary)
                            .frame(maxWidth: .infinity).padding(.bottom, 11)
                            .overlay(alignment: .bottom) {
                                if page == tab { Capsule().fill(.indigo).frame(height: 3) }
                            }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.padding([.horizontal, .top], 18)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if let seconds = model.countdown {
                Label("Sleep in \(seconds)s", systemImage: "moon.fill")
                Button("Cancel sleep", action: model.cancelSleep)
            } else {
                Image(systemName: model.running ? "waveform" : "square.stack.3d.up.fill").foregroundStyle(.teal).font(.title2)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(model.message.isEmpty ? "One file at a time" : model.message)
                    .lineLimit(2).help(model.message).textSelection(.enabled)
                if let job = model.jobs.first(where: { $0.status == "Running" }) {
                    ProgressView(value: min(1, max(0, job.progress)))
                    Text(job.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if model.scanning {
                Button("Cancel scan", action: model.cancel)
            } else if model.running {
                Button(model.paused ? "Resume" : "Pause", action: model.pause)
                Button("Cancel…") { confirmStop = true }
            } else {
                if let job = selected, ["Failed", "Cancelled"].contains(job.status) {
                    Button("Retry selected") { model.retry(job) }.disabled(busy)
                }
                Button("Test clip…") { model.selected = selected?.id; model.preview(); sheet = .test }
                    .disabled(busy || selected == nil || model.settings.mode != "Encode")
                Button { model.preview(); sheet = .review } label: {
                    Label("Review queue", systemImage: "play.fill")
                }.buttonStyle(.borderedProminent).disabled(busy || model.jobs.isEmpty).keyboardShortcut(.return, modifiers: .command)
            }
        }.controlSize(.large).padding(.horizontal, 19).padding(.vertical, 13)
    }
}

func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

struct QueueRow: View {
    let job: Job
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "film.fill").foregroundStyle(.white).font(.title3)
                .frame(width: 33, height: 37)
                .background(LinearGradient(colors: [.teal, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 4) {
                Text(job.id.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(job.status + (job.plan.blocked ? " · Blocked" : job.plan.skip ? " · Skip" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                if job.status == "Running" { ProgressView(value: min(1, max(0, job.progress))) }
            }
            Spacer(minLength: 0)
            if job.status == "Done" { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            if job.status == "Failed" || job.plan.blocked { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        }.padding(.vertical, 4).help(job.id.path + "\n" + job.detail)
    }
}
