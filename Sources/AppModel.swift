import SwiftUI
import UserNotifications
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var settings = Settings() { didSet { settingsChanged(from: oldValue) } }
    @Published var source: URL?
    @Published var destination: URL? { didSet { changed() } }
    @Published var jobs: [Job] = []
    @Published var history: [Job] = []
    @Published private(set) var reports: [EncodingReport] = [] {
        didSet {
            (lifetime, monthly) = ReportTotals.history(reports)
            encoderTotals = ReportTotals.byEncoder(reports)
        }
    }
    @Published var reportFolder: URL? { didSet { persist() } }
    private(set) var lifetime = ReportTotals()
    private(set) var monthly: [String: ReportTotals] = [:]
    private(set) var encoderTotals: [String: ReportTotals] = [:]
    private let reportStore = ReportStore(directory: URL.applicationSupportDirectory.appending(path: "Muxora/Reports"))
    var reportsDirectory: URL { reportStore.directory }
    var defaultExportFolder: URL { reportsDirectory.appendingPathComponent("Exports", isDirectory: true) }
    private var pauseClock = PauseClock()
    @Published var selected: URL?
    @Published var running = false
    @Published var scanning = false
    @Published var comparing = false
    @Published var paused = false
    @Published var message = ""
    @Published var profiles: [String: Settings] = [:]
    @Published var autoUpdate = false { didSet { persist() } }
    @Published var updateStatus = ""
    @Published var updateURL: URL?
    @Published var countdown: Int?
    @Published var tools: [String: Bool] = [:]
    var sleepTask: Task<Void, Never>?
    private var inputs: [URL] = []
    private var restoring = true
    private var engine: Engine?
    private let power = QueuePower()
    private var stopping = false
    private var discovery: Task<(files: [(URL, URL)], errors: Int), Never>?
    private var scanIncomplete = false
    private var refresh: Task<Void, Never>?
    private let store = URL.applicationSupportDirectory.appending(path: "Muxora/session.json")

    init() {
        if FileManager.default.fileExists(atPath: store.path) {
            do {
                let saved = try JSONDecoder().decode(Session.self, from: Data(contentsOf: store))
                settings = saved.settings
                settings.sleepAfter = false
                settings.displaySleep = false
                source = saved.source
                destination = saved.destination
                inputs = saved.inputs
                jobs = saved.jobs
                for i in jobs.indices where jobs[i].status == "Running" {
                    jobs[i].status = "Pending"
                    jobs[i].progress = 0
                    jobs[i].detail = "Interrupted • Ready to restart"
                }
                selected = jobs.first?.id
                history = saved.history
                reportFolder = saved.reportFolder
                profiles = saved.profiles
                autoUpdate = saved.autoUpdate
            } catch { message = "Cannot restore queue: \(error.localizedDescription)" }
        }
        profiles["Original x265 • Opus"] = Settings(hevc: "Skip file")
        loadReports()
        restoring = false
        preview()
        if autoUpdate { checkUpdates() }
        Task { tools = await Task.detached { AppServices.checkTools() }.value }
    }

    func persist() {
        guard !restoring else { return }
        do {
            let state = Session(settings: settings, source: source, destination: destination, inputs: inputs,
                                jobs: jobs, history: history, profiles: profiles, autoUpdate: autoUpdate, reportFolder: reportFolder)
            try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: store, options: .atomic)
        } catch { message = "Cannot save queue: \(error.localizedDescription)" }
    }

    private func settingsChanged(from previous: Settings) {
        guard !restoring else { return }
        if running && !stopping { power.update(settings) }
        if !settings.sleepAfter && previous.sleepAfter { cancelSleep() }
        var media = previous
        media.awake = settings.awake
        media.notify = settings.notify
        media.sleepAfter = settings.sleepAfter
        media.sleepDelay = settings.sleepDelay
        media.displaySleep = settings.displaySleep
        if media == settings {
            persist()
        } else {
            changed()
        }
    }

    private func changed() {
        guard !restoring else { return }
        cancelSleep()
        refresh?.cancel()
        refresh = Task {
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            preview()
            persist()
        }
    }

    private func loadReports() {
        do {
            let result = try reportStore.load()
            reports = result.reports
            if result.unreadable > 0 { message = "Unreadable reports: \(result.unreadable)" }
        } catch { message = "Cannot load reports: \(error.localizedDescription)" }
    }

    func pickReportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK { reportFolder = panel.url?.resolvingSymlinksInPath() }
    }

    private func saveReport(_ report: EncodingReport, folder: URL?, probeFailures: [Int]) -> Bool {
        do {
            try reportStore.save(report)
        } catch {
            message += " • Report save failed: \(error.localizedDescription) • Sleep disabled"
            return false
        }
        for i in probeFailures { jobs[i].probeReported = true }
        reports.insert(report, at: 0)
        do {
            if let format = report.settings.autoExportFormat {
                if folder == nil {
                    try FileManager.default.createDirectory(at: defaultExportFolder, withIntermediateDirectories: true)
                }
                try reportStore.export(report, format: format, to: folder ?? defaultExportFolder) { report, format, file in
                    try ReportExport.write(report, format: format, to: file)
                }
            }
            return true
        } catch {
            message += " • Report saved, export failed: \(error.localizedDescription) • Sleep disabled"
            return false
        }
    }

    func pickSource() {
        guard !running, !scanning, !comparing else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Scan"
        if panel.runModal() == .OK { beginScan(panel.urls, replace: false) }
    }

    func pickDestination() {
        guard !running, !scanning else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK {
            if settings.layout == "Encode subfolder" { settings.layout = "Preserve structure" }
            destination = panel.url?.resolvingSymlinksInPath()
        }
    }

    func add(_ urls: [URL]) { beginScan(urls, replace: false) }
    func scan() { beginScan(inputs.isEmpty ? [source].compactMap { $0 } : inputs, replace: true) }

    private func beginScan(_ urls: [URL], replace: Bool) {
        let roots = urls.filter(\.isFileURL).map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        guard !running, !scanning, !comparing, !roots.isEmpty else { return }
        cancelSleep()
        if replace { clear() }
        for root in roots where !inputs.contains(root) { inputs.append(root) }
        source = inputs.first
        scanning = true
        stopping = false
        message = "Looking for media…"
        let worker = Engine()
        engine = worker
        let config = settings
        let target = destination
        Task {
            discovery = Task.detached { AppServices.discover(roots, config, target) }
            guard let discovery else { return }
            let result = await discovery.value
            self.discovery = nil
            var seen = Set(jobs.map(\.id))
            for (url, root) in result.files {
                if stopping { break }
                guard seen.insert(url).inserted else { continue }
                message = "Inspecting \(url.lastPathComponent)"
                do {
                    let media = try await Task.detached { try worker.probe(url) }.value
                    if stopping { break }
                    jobs.append(Job(media: media, root: root))
                } catch {
                    if stopping { break }
                    jobs.append(Job(media: Media(url: url), status: "Failed", detail: error.localizedDescription,
                                    root: root, probeError: error.localizedDescription))
                }
                if selected == nil { selected = url }
            }
            engine = nil
            scanning = false
            scanIncomplete = scanIncomplete || stopping || result.errors > 0
            message = stopping ? "Scan cancelled" : "\(jobs.count) files • \(result.errors) scan errors"
            preview()
            persist()
        }
    }

    private func makePlan(_ job: Job, test: Bool) -> Plan {
        if let error = job.probeError { return Plan(summary: "Probe failed", warnings: [error], blocked: true) }
        var plan = Engine().plan(job.media, settings: settings, source: job.root, destination: destination, test: test)
        if let output = plan.output, !plan.skip, !plan.blocked,
           let warning = AppServices.spaceWarning(job.media, output, settings, test) {
            plan.warnings.append(warning)
            plan.blocked = true
        }
        return plan
    }

    func testPlan(_ job: Job) -> Plan { makePlan(job, test: true) }

    func preview() {
        guard !running, !scanning else { return }
        var queue = jobs
        var outputs = Set<String>()
        for i in queue.indices {
            var plan = makePlan(queue[i], test: false)
            if let output = plan.output, !plan.blocked, !plan.skip, queue[i].status == "Pending",
               !outputs.insert(output.standardizedFileURL.path.lowercased()).inserted {
                plan.warnings.append("Earlier job targets this path • \(settings.collision)")
                if settings.collision == "Skip" { plan.skip = true }
            }
            queue[i].plan = plan
        }
        jobs = queue
    }

    func retry(_ job: Job) {
        guard !running, !scanning else { return }
        cancelSleep()
        jobs.removeAll { $0.id == job.id }
        selected = job.id
        if !inputs.contains(job.root) { inputs.append(job.root) }
        if source == nil { source = job.root }
        scanning = true
        stopping = false
        let worker = Engine()
        engine = worker
        Task {
            do {
                let media = try await Task.detached { try worker.probe(job.id) }.value
                jobs.append(Job(media: media, root: job.root))
            } catch {
                jobs.append(Job(media: Media(url: job.id), status: "Failed", detail: error.localizedDescription,
                                root: job.root, probeError: error.localizedDescription))
            }
            scanning = false
            engine = nil
            preview()
            persist()
        }
    }

    func remove(_ job: Job) {
        guard !running, !scanning else { return }
        jobs.removeAll { $0.id == job.id }
        inputs.removeAll { $0 == job.id }
        source = inputs.first
        if selected == job.id { selected = jobs.first?.id }
        preview()
        persist()
    }

    func clear() {
        guard !running, !scanning else { return }
        cancelSleep()
        jobs = []
        scanIncomplete = false
        selected = nil
        inputs = []
        source = nil
        message = ""
        persist()
    }

    func clearHistory() { history = []; persist() }

    func start(test: Bool = false, reportOnly: Bool = false) {
        guard !running, !scanning, !comparing else { return }
        cancelSleep()
        preview()
        let indices = jobs.indices.filter { test ? jobs[$0].id == selected : jobs[$0].status == "Pending" }
        let reporting = settings.reportsEnabled ?? true
        let probeFailures = !test && reporting ? jobs.indices.filter {
            jobs[$0].probeError != nil && jobs[$0].probeReported != true
        } : []
        guard !indices.isEmpty || !probeFailures.isEmpty else { message = test ? "Select a file" : "No pending files"; return }
        if reportOnly {
            guard !test && reporting else { return }
            guard indices.allSatisfy({ jobs[$0].plan.blocked || jobs[$0].plan.skip }) else {
                message = "Queue changed. Review again before starting."
                return
            }
        } else if settings.mode == "Quick Edit" {
            guard !test else { message = "Quick Edit does not support samples"; return }
            let alert = NSAlert()
            alert.messageText = "Edit original MKV files in place?"
            alert.informativeText = settings.backup ? "A backup will be created before each edit." : "Backups are disabled. Changes may be irreversible."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Edit Originals")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        pauseClock = PauseClock()
        let batchStart = Date()
        let exportFolder = reportFolder
        running = true
        paused = false
        stopping = false
        let config = settings
        let target = destination
        power.update(config)
        Task {
            var completed = 0, failed = probeFailures.count, skipped = 0
            var items = probeFailures.map { ReportItem(job: jobs[$0]) }
            var displayRequested = false
            for (offset, i) in indices.enumerated() {
                while paused && !stopping { try? await Task.sleep(for: .milliseconds(150)) }
                if stopping { break }
                let started = Date()
                let pausedBefore = pauseClock.total(at: started)
                let initial = jobs[i]
                let root = initial.root
                let worker = Engine()
                engine = worker
                if reporting && !reportOnly && initial.media.sizeBytes == nil,
                   let refreshed = try? await Task.detached(operation: { try worker.probe(initial.id) }).value,
                   refreshed.fingerprint == initial.media.fingerprint {
                    jobs[i].media = refreshed
                }
                let media = jobs[i].media
                let before = try? media.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                let plan = reportOnly ? initial.plan : worker.plan(media, settings: config, source: root, destination: target, test: test)
                jobs[i].plan = plan
                jobs[i].status = "Running"
                jobs[i].progress = 0
                jobs[i].detail = ""
                jobs[i].output = nil
                persist()
                message = "\(offset + 1)/\(indices.count) • \(media.url.lastPathComponent)"
                let space = plan.output.flatMap { AppServices.spaceWarning(media, $0, config, test) }
                if stopping {
                    jobs[i].status = "Cancelled"
                    jobs[i].detail = "Cancelled"
                    failed += 1
                } else if plan.skip && !plan.blocked {
                    jobs[i].status = "Skipped"
                    jobs[i].detail = plan.summary
                    skipped += 1
                } else if plan.blocked || space != nil {
                    jobs[i].status = "Failed"
                    jobs[i].detail = space ?? (plan.warnings + [plan.summary]).joined(separator: " • ")
                    failed += 1
                } else {
                    if !test && config.displaySleep && !displayRequested {
                        displayRequested = true
                        AppServices.power("displaysleepnow")
                    }
                    do {
                        let url = try await Task.detached {
                            try worker.run(media, settings: config, source: root, destination: target, test: test) { progress, detail in
                                Task { @MainActor in
                                    guard self.engine === worker, progress.isFinite else { return }
                                    self.jobs[i].progress = min(1, max(0, progress))
                                    self.jobs[i].detail = detail
                                    let fraction = (Double(offset) + self.jobs[i].progress) / Double(indices.count)
                                    NSApp.dockTile.badgeLabel = "\(Int(fraction * 100))%"
                                }
                            }
                        }.value
                        completed += 1
                        jobs[i].output = url
                        jobs[i].status = "Done"
                        jobs[i].progress = 1
                        jobs[i].detail = test ? "Sample ready" : "Completed"
                        if let before, before > 0, let after = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                            jobs[i].detail += " • " + ByteCountFormatter.string(fromByteCount: Int64(after), countStyle: .file)
                            if !test { jobs[i].detail += String(format: " • %+.1f%%", (Double(after) / Double(before) - 1) * 100) }
                        }
                    } catch {
                        jobs[i].status = stopping ? "Cancelled" : "Failed"
                        jobs[i].detail = error.localizedDescription
                        failed += 1
                    }
                }
                engine = nil
                let finished = Date()
                jobs[i].finished = finished
                if reporting {
                    var snapshot = jobs[i]
                    if let before { snapshot.media.sizeBytes = Int64(before) }
                    let metrics = worker.metrics
                    items.append(ReportItem(job: snapshot, metrics: metrics,
                                            elapsed: max(0, finished.timeIntervalSince(started)),
                                            paused: pauseClock.total(at: finished) - pausedBefore,
                                            encoder: metrics.encoderName, test: test))
                }
                jobs[i].detail += String(format: " • %.1fs", -started.timeIntervalSinceNow)
                history.insert(jobs[i], at: 0)
                history = Array(history.prefix(500))
                if test {
                    let sample = jobs[i]
                    jobs[i] = initial
                    jobs[i].detail = "Sample: \(sample.detail)"
                    if let url = sample.output { jobs[i].output = url }
                }
                persist()
            }
            NSApp.dockTile.badgeLabel = nil
            running = false
            paused = false
            message = stopping ? "Cancelled" : "\(completed) completed • \(failed) failed • \(skipped) skipped"
            var saved = true
            if reporting {
                let finished = Date()
                let report = EncodingReport(started: batchStart, finished: finished, settings: config,
                                            test: test, items: items, cancelled: stopping,
                                            paused: pauseClock.total(at: finished))
                saved = saveReport(report, folder: exportFolder, probeFailures: probeFailures)
            }
            let safeToSleep = saved && !test && !scanIncomplete && completed > 0 && failed == 0 &&
                !jobs.contains(where: { ["Failed", "Cancelled"].contains($0.status) })
            power.finish(settings, cancelled: stopping, safeToSleep: safeToSleep,
                         notify: { AppServices.notify(message) }, schedule: scheduleSleep)
            persist()
        }
    }

    func pause() {
        guard running, !stopping else { return }
        paused.toggle()
        pauseClock.setPaused(paused)
        engine?.pause(paused)
    }

    func cancel() {
        cancelSleep()
        stopping = true
        pauseClock.setPaused(false)
        power.stop()
        paused = false
        discovery?.cancel()
        engine?.cancel()
    }
}
