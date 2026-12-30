import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

@MainActor
final class QueuePower {
    private let acquire: () -> () -> Void
    private let authorize: () -> Void
    private var release: (() -> Void)?
    private var notificationsEnabled = false

    init(acquire: @escaping () -> () -> Void = {
        let token = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Muxora processing")
        return { ProcessInfo.processInfo.endActivity(token) }
    }, authorize: @escaping () -> Void = AppServices.requestNotifications) {
        self.acquire = acquire
        self.authorize = authorize
    }

    func update(_ settings: Settings) {
        if settings.awake, release == nil { release = acquire() }
        if !settings.awake { releaseAssertion() }
        if settings.notify && !notificationsEnabled { authorize() }
        notificationsEnabled = settings.notify
    }

    private func releaseAssertion() {
        release?()
        release = nil
    }

    func stop() {
        releaseAssertion()
        notificationsEnabled = false
    }

    func finish(_ settings: Settings, cancelled: Bool, safeToSleep: Bool,
                notify: () -> Void, schedule: (Int) -> Void) {
        stop()
        guard !cancelled else { return }
        if settings.notify { notify() }
        if safeToSleep && settings.sleepAfter { schedule(settings.sleepDelay) }
    }
}

enum ReleaseEndpoints {
    private static let repository = "syluccy/muxora"
    static let latestAPI = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    static let latestRelease = URL(string: "https://github.com/\(repository)/releases/latest")!
}

enum AppServices {
    static func checkTools() -> [String: Bool] {
        var result: [String: Bool] = [:]
        for name in ["ffmpeg", "ffprobe", "mkvpropedit"] {
            let p = Process()
            let bundle = Bundle.main.bundleURL
            p.executableURL = bundle.pathExtension == "app" ? bundle.appending(path: "Contents/Helpers/\(name)") : URL(fileURLWithPath: "/opt/homebrew/bin/\(name)")
            p.arguments = [name == "mkvpropedit" ? "--version" : "-version"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do {
                try p.run()
                p.waitUntilExit()
                result[name] = p.terminationStatus == 0
            } catch { result[name] = false }
        }
        return result
    }

    static func discover(_ roots: [URL], _ config: Settings, _ destination: URL?) -> (files: [(URL, URL)], errors: Int) {
        let fm = FileManager.default
        var files: [(URL, URL)] = []
        var errors = 0
        let allowed = Set(config.extensions.lowercased().split { $0.isWhitespace || ",.;".contains($0) }.map(String.init))
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let excluded = Set(["encode", config.subfolder.lowercased()])
        let target = config.layout == "Encode subfolder" ? nil : destination?.standardizedFileURL.path
        for root in roots {
            if Task.isCancelled { break }
            do {
                let props = try root.resourceValues(forKeys: keys)
                if props.isRegularFile == true {
                    if allowed.contains(root.pathExtension.lowercased()) { files.append((root, root.deletingLastPathComponent())) }
                    continue
                }
                if root.path == target || excluded.contains(root.lastPathComponent.lowercased()) { errors += 1; continue }
                var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants, .skipsHiddenFiles]
                if !config.recursive { options.insert(.skipsSubdirectoryDescendants) }
                guard let iterator = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: options, errorHandler: { _, _ in
                    errors += 1
                    return true
                }) else { errors += 1; continue }
                for case let file as URL in iterator {
                    if Task.isCancelled { break }
                    do {
                        let info = try file.resourceValues(forKeys: keys)
                        if info.isSymbolicLink == true { continue }
                        if info.isDirectory == true {
                            if excluded.contains(file.lastPathComponent.lowercased()) || file.standardizedFileURL.path == target {
                                iterator.skipDescendants()
                            }
                        } else if info.isRegularFile == true && allowed.contains(file.pathExtension.lowercased()) {
                            files.append((file, root))
                        }
                    } catch { errors += 1 }
                }
            } catch { errors += 1 }
        }
        return (files.sorted { $0.0.path.localizedStandardCompare($1.0.path) == .orderedAscending }, errors)
    }

    static func spaceWarning(_ media: Media, _ output: URL, _ config: Settings, _ test: Bool) -> String? {
        let fm = FileManager.default
        var parent = output.deletingLastPathComponent()
        while !fm.fileExists(atPath: parent.path), parent.path != "/" { parent.deleteLastPathComponent() }
        guard fm.isWritableFile(atPath: parent.path) else { return "Destination is not writable" }
        guard let free = try? fm.attributesOfFileSystem(forPath: parent.path)[.systemFreeSize] as? NSNumber,
              let size = try? media.url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return "Cannot verify available disk space" }
        let fraction = test ? min(1, Double(config.testSeconds) / max(media.duration, 1)) : 1
        let copies = config.mode == "Quick Edit" && config.backup ? 2.0 : 1.0
        let estimate = Double(size) * fraction * copies
        return free.doubleValue < estimate ? "Insufficient disk space for estimated output (based on source size)" : nil
    }

    static func requestNotifications() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func notify(_ text: String) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = "Muxora"
        content.body = text
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    static func power(_ action: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = [action]
        try? task.run()
    }
}

extension AppModel {
    func cancelSleep() {
        sleepTask?.cancel()
        countdown = nil
    }

    func scheduleSleep(_ delay: Int) {
        cancelSleep()
        countdown = max(10, delay)
        sleepTask = Task {
            while let left = countdown, left > 0 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                countdown = left - 1
            }
            guard !Task.isCancelled, settings.sleepAfter, !running, !scanning else { return }
            countdown = nil
            AppServices.power("sleepnow")
        }
    }

    func saveProfile(_ name: String) {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { message = "Enter a profile name"; return }
        profiles[key] = settings
        persist()
    }

    func loadProfile(_ name: String) {
        guard let saved = profiles[name], !running, !scanning else { return }
        settings = saved
        settings.sleepAfter = false
        settings.displaySleep = false
    }

    func deleteProfile(_ name: String) {
        profiles.removeValue(forKey: name)
        persist()
    }

    func importProfile() {
        guard !running, !scanning else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_000_000 else {
                throw CocoaError(.fileReadTooLarge)
            }
            settings = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: url)).validatedProfile()
            var name = url.deletingPathExtension().lastPathComponent
            if profiles[name] != nil { name += " \(UUID().uuidString.prefix(5))" }
            saveProfile(name)
            message = "Imported \(name) • Sleep disabled, backups enabled"
        } catch { message = "Import failed: \(error.localizedDescription)" }
    }

    func exportProfile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Muxora.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(settings).write(to: url, options: .atomic)
            message = "Profile exported"
        } catch { message = "Export failed: \(error.localizedDescription)" }
    }

    func checkUpdates() {
        guard updateStatus != "Checking…" else { return }
        updateStatus = "Checking…"
        updateURL = nil
        Task {
            do {
                let url = ReleaseEndpoints.latestAPI
                let (data, response) = try await URLSession.shared.data(from: url)
                let status = (response as? HTTPURLResponse)?.statusCode
                if status == 404 { updateStatus = "No public release available"; return }
                struct Release: Decodable { let tag_name: String }
                guard status == 200 else { throw URLError(.badServerResponse) }
                let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
                let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                guard version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
                      let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else {
                    throw URLError(.cannotParseResponse)
                }
                if version.compare(current, options: .numeric) == .orderedDescending {
                    updateStatus = "Muxora \(version) is available"
                    updateURL = ReleaseEndpoints.latestRelease
                } else { updateStatus = "Up to date" }
            } catch { updateStatus = "Check failed: \(error.localizedDescription)" }
        }
    }
}
