import SwiftUI

enum WorkspaceSheet: String, Identifiable {
    case review = "Review queue", test = "Test clip", history = "History", profiles = "Profiles"
    case reports = "Encoding Report"
    var id: String { rawValue }
}

struct WorkspaceDialog: View {
    @ObservedObject var model: AppModel
    let sheet: WorkspaceSheet
    let showReports: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name = ""
    private var test: Bool { sheet == .test }
    private var queue: [Job] {
        model.jobs.filter { job in
            if test { return job.id == model.selected }
            return job.status == "Pending" ||
                (model.settings.reportsEnabled != false && job.probeError != nil && job.probeReported != true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(sheet.rawValue).font(.title2.bold())
                Spacer()
                if let seconds = model.countdown {
                    Label("Sleep in \(seconds)s", systemImage: "moon.fill")
                    Button("Cancel sleep", action: model.cancelSleep)
                }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            switch sheet {
            case .reports: ReportView(model: model)
            case .profiles: profiles
            case .history: history
            case .review, .test: review
            }
        }.padding(22).frame(width: sheet == .reports ? 850 : 650, height: sheet == .reports ? 580 : 540)
    }

    private var review: some View {
        let items = queue
        let plans = items.map { test ? model.testPlan($0) : $0.plan }
        let runnable = plans.filter { !$0.blocked && !$0.skip }.count
        return Group {
            if model.settings.mode == "Quick Edit" {
                Label(model.settings.backup ? "Original files will change. Backups enabled." : "Original files will change without backups.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if test { Text("Start at \(model.settings.testStart)s · Duration \(model.settings.testSeconds)s") }
            if items.isEmpty {
                Text("There are no pending items. Retry failed files or rescan the source.").foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(items.indices, id: \.self) { index in
                        Panel(items[index].id.lastPathComponent, "film") { PlanView(plan: plans[index]) }
                    }
                }
            }
            HStack {
                Text("\(runnable) ready · \(plans.count - runnable) blocked or skipped").foregroundStyle(.secondary)
                Spacer()
                Button(test ? "Create test clip" : runnable == 0 ? "Create report" : "Start queue") {
                    dismiss()
                    Task { @MainActor in model.start(test: test, reportOnly: runnable == 0) }
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(items.isEmpty || (runnable == 0 && (test || model.settings.reportsEnabled == false)) || model.running || model.scanning)
            }
        }
    }

    private var profiles: some View {
        Group {
            HStack {
                TextField("Profile name", text: $name)
                Button(model.profiles[name] == nil ? "Save current" : "Replace profile") {
                    model.saveProfile(name)
                    name = ""
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            List(model.profiles.keys.sorted(), id: \.self) { key in
                HStack {
                    Text(key)
                    Spacer()
                    Button("Load") { model.loadProfile(key); dismiss() }
                    Button("Delete", role: .destructive) { model.deleteProfile(key) }
                }.padding(.vertical, 5)
            }
            Text(model.message).foregroundStyle(.secondary).lineLimit(3)
            HStack {
                Button("Import…", action: model.importProfile)
                Button("Export current…", action: model.exportProfile)
            }
        }
    }

    private var history: some View {
        Group {
            Button("Encoding reports and statistics…", action: showReports)
            if model.history.isEmpty { ContentUnavailableView("No history yet", systemImage: "clock") }
            else {
                List(model.history.indices, id: \.self) { i in
                    let job = model.history[i]
                    VStack(alignment: .leading, spacing: 6) {
                        QueueRow(job: job)
                        if let date = job.finished { Text(date.formatted()).font(.caption).foregroundStyle(.secondary) }
                        Text(job.detail).textSelection(.enabled)
                        if let url = job.output { Button(url.path) { reveal(url) }.buttonStyle(.link) }
                    }.padding(.vertical, 5)
                }
                Button("Clear history", role: .destructive, action: model.clearHistory).disabled(model.running)
            }
        }
    }
}
