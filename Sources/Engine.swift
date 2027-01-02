import Foundation
import Darwin

private struct MediaError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private final class Diagnostics {
    var tail = Data()
    func read(_ file: FileHandle) {
        while true {
            let chunk = file.availableData
            if chunk.isEmpty { return }
            tail.append(chunk)
            tail = tail.suffix(8192)
        }
    }
}

final class Engine {
    private(set) var metrics = RunMetrics()
    private var pausedAt: TimeInterval?
    private var pausedSeconds: TimeInterval = 0

    private func activeClock() -> TimeInterval {
        gate.lock()
        defer { gate.unlock() }
        return (pausedAt ?? ProcessInfo.processInfo.systemUptime) - pausedSeconds
    }

    private let gate = NSCondition()
    private var stopped = false
    private var paused = false
    private var process: Process?
    private let fm = FileManager.default

    func pause(_ value: Bool) {
        gate.lock()
        defer { gate.unlock() }
        guard !stopped, paused != value else { return }
        paused = value
        let now = ProcessInfo.processInfo.systemUptime
        if let start = pausedAt { pausedSeconds += now - start }
        pausedAt = value ? now : nil
        if let task = process, task.isRunning {
            _ = value ? task.suspend() : task.resume()
        }
        gate.broadcast()
    }

    func cancel() {
        gate.lock()
        defer { gate.unlock() }
        stopped = true
        if let task = process, task.isRunning {
            kill(task.processIdentifier, SIGKILL)
        }
        gate.broadcast()
    }

    private func checkpoint() throws {
        gate.lock()
        defer { gate.unlock() }
        while paused && !stopped { gate.wait() }
        if stopped { throw CancellationError() }
    }

    private func launch(_ task: Process) throws {
        gate.lock()
        defer { gate.unlock() }
        while paused && !stopped { gate.wait() }
        if stopped { throw CancellationError() }
        try task.run()
        process = task
    }

    @discardableResult
    private func invoke(_ tool: String, _ arguments: [String], captureLog: Bool = false,
                        line: ((String) -> Void)? = nil) throws -> Data {
        let task = Process()
        let bundle = Bundle.main.bundleURL
        let directory = bundle.pathExtension == "app" ? bundle.appendingPathComponent("Contents/Helpers")
            : URL(fileURLWithPath: "/opt/homebrew/bin")
        let executable = directory.appendingPathComponent(tool)
        guard fm.isExecutableFile(atPath: executable.path) else {
            throw MediaError("Missing executable: \(executable.path)")
        }
        task.executableURL = executable
        task.arguments = arguments
        let out = Pipe(), err = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = out
        task.standardError = err
        try launch(task)
        let diagnostics = Diagnostics()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { diagnostics.read(err.fileHandleForReading) }
        var data = Data()
        while true {
            let part = out.fileHandleForReading.availableData
            if part.isEmpty { break }
            data.append(part)
            if let line {
                while let end = data.firstIndex(of: 10) {
                    line(String(decoding: data[..<end], as: UTF8.self))
                    data.removeSubrange(...end)
                }
            }
        }
        task.waitUntilExit()
        group.wait()
        gate.lock()
        process = nil
        gate.unlock()
        try checkpoint()
        guard task.terminationStatus == 0 else {
            let message = String(decoding: diagnostics.tail.isEmpty ? data.suffix(4096) : diagnostics.tail, as: UTF8.self)
            throw MediaError("\(tool) failed (\(task.terminationStatus)): \(message)")
        }
        return captureLog ? diagnostics.tail : data
    }

    func probe(_ url: URL) throws -> Media {
        typealias Object = [String: Any]
        guard url.isFileURL else { throw MediaError("Only local files are supported.") }
        let identity = try fingerprint(url)
        let bytes = try invoke("ffprobe", ["-v", "error", "-protocol_whitelist", "file", "-show_streams",
            "-show_format", "-show_chapters", "-of", "json", url.path])
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? Object,
              let streams = object["streams"] as? [Object] else { throw MediaError("Invalid media description.") }
        var media = Media(url: url)
        media.chapters = (object["chapters"] as? [Object])?.count ?? 0
        let format = object["format"] as? Object
        media.sizeBytes = Int64(format?["size"] as? String ?? "")
        media.bitRate = positiveInt(format?["bit_rate"])
        if let duration = Double(format?["duration"] as? String ?? ""), duration.isFinite && duration > 0 {
            media.duration = duration
        }
        var hdr = Set<String>()
        for stream in streams {
            guard let index = stream["index"] as? Int else { throw MediaError("Invalid stream index.") }
            let flags = stream["disposition"] as? [String: Int] ?? [:]
            let tags = stream["tags"] as? [String: String] ?? [:]
            let kind = flags["attached_pic"] == 1 ? "Cover" : (stream["codec_type"] as? String ?? "unknown").capitalized
            var track = Track(id: index, kind: kind, codec: stream["codec_name"] as? String ?? "unknown",
                              language: tags["language"] ?? "und", title: tags["title"] ?? "",
                              channels: stream["channels"] as? Int ?? 0, isDefault: flags["default"] == 1,
                              forced: flags["forced"] == 1)
            track.dispositions = flags.filter { $0.value == 1 }.keys.sorted()
            track.stats = tags.keys.filter { key in
                let name = key.uppercased()
                return name.hasPrefix("_STATISTICS_") || ["BPS", "NUMBER_OF_BYTES", "NUMBER_OF_FRAMES", "DURATION"]
                    .contains { name == $0 || name.hasPrefix($0 + "-") }
            }.sorted()
            track.bitRate = positiveInt(stream["bit_rate"]) ?? positiveInt(tags["BPS"] ?? tags["BPS-eng"])
            media.tracks.append(track)
            if kind == "Video" {
                if media.tracks.first(where: { $0.kind == "Video" })?.id == index {
                    media.width = stream["width"] as? Int
                    media.height = stream["height"] as? Int
                    media.videoBitRate = positiveInt(stream["bit_rate"]) ?? positiveInt(tags["BPS"] ?? tags["BPS-eng"])
                    media.fps = frameRate(stream["avg_frame_rate"]) ?? frameRate(stream["r_frame_rate"])
                    media.pixelFormat = stream["pix_fmt"] as? String
                    media.bitDepth = positiveInt(stream["bits_per_raw_sample"]) ?? pixelDepth(media.pixelFormat)
                }
                switch stream["color_transfer"] as? String {
                case "smpte2084": hdr.insert("HDR (PQ)")
                case "arib-std-b67": hdr.insert("HLG")
                default: break
                }
                for side in stream["side_data_list"] as? [Object] ?? [] {
                    let key = (side["side_data_type"] as? String ?? "").lowercased()
                    if key.contains("dovi") || key.contains("dolby vision") { hdr.insert("Dolby Vision") }
                    if key.contains("mastering display") || key.contains("hdr") { hdr.insert("HDR") }
                }
            }
        }
        if media.duration > 0, media.tracks.contains(where: { $0.bitRate == nil }),
           let size = media.sizeBytes, size <= 512 * 1024 * 1024 {
            var totals = [Int: Double]()
            let completed = try? invoke("ffprobe", ["-v", "error", "-protocol_whitelist", "file", "-show_packets",
                "-show_entries", "packet=stream_index,size", "-of", "csv=p=0", url.path]) { line in
                let fields = line.split(separator: ",")
                if fields.count >= 2, let index = Int(fields[0]), let bytes = Double(fields[1]) {
                    totals[index, default: 0] += bytes
                }
            }
            if completed != nil {
                for i in media.tracks.indices where media.tracks[i].bitRate == nil {
                    if let bytes = totals[media.tracks[i].id] {
                        media.tracks[i].bitRate = Int(exactly: ceil(bytes * 8 / media.duration))
                    }
                }
            }
            media.videoBitRate = media.tracks.first { $0.kind == "Video" }?.bitRate
        }
        media.hdr = hdr.sorted().joined(separator: ", ")
        guard try fingerprint(url) == identity else { throw MediaError("Source changed while probing.") }
        media.fingerprint = identity
        return media
    }
}

private func positiveInt(_ value: Any?) -> Int? {
    guard let number = Int(value as? String ?? ""), number > 0 else { return nil }
    return number
}

private func frameRate(_ value: Any?) -> Double? {
    let parts = (value as? String ?? "").split(separator: "/")
    guard parts.count == 2, let n = Double(parts[0]), let d = Double(parts[1]),
          n > 0, d > 0, (n / d).isFinite else { return nil }
    return n / d
}

private func pixelDepth(_ format: String?) -> Int? {
    guard let format else { return nil }
    if let range = format.range(of: #"(09|10|12|14|16)(le|be)$"#, options: .regularExpression) {
        return Int(format[range].prefix(2))
    }
    if format.hasSuffix("p") || ["nv12", "nv21", "rgb24", "bgr24", "gray", "yuyv422"].contains(format) { return 8 }
    return nil
}

private struct StreamPlan {
    var input: Track
    var output: Track
    var position: Int
    var codec = "copy"
    var bitrate = 0
    var priority = 0
    var languageRank = Int.max
    var duplicate = false
}

private func recommendation(_ media: Media, _ streams: [StreamPlan], _ percent: Int) -> AppleRecommendation {
    func unavailable(_ reason: String) -> AppleRecommendation {
        AppleRecommendation(savingsPercent: percent, explanation: reason)
    }
    let videos = streams.filter { $0.codec == "hevc_videotoolbox" }
    guard videos.count == 1, let bytes = media.sizeBytes, bytes > 0, media.duration > 0 else {
        return unavailable("Target sizing requires a measured file size, duration and one encoded video stream.")
    }
    var retained = 0.0
    for stream in streams where stream.codec != "hevc_videotoolbox" {
        if stream.codec == "copy", let rate = stream.input.bitRate {
            retained += Double(rate)
        } else if stream.input.kind == "Audio", stream.codec != "flac", stream.bitrate > 0 {
            retained += Double(stream.bitrate) * 1000
        } else {
            return unavailable("Cannot estimate output size for stream #\(stream.input.id) (\(stream.codec)).")
        }
    }
    let budget = Double(bytes) * (1 - Double(percent) / 100)
    let available = budget * 8 / media.duration * 0.98 - retained
    guard let rate = Int(exactly: floor(available / 1000)), rate >= 50 else {
        return unavailable("Retained streams and container allowance leave insufficient video bitrate.")
    }
    let sourceRate = videos[0].input.bitRate ?? media.videoBitRate
    let target = min(rate, 100000, max(50, (sourceRate ?? Int.max) / 1000))
    let copy = (sourceRate ?? Int.max) < 1_000_000
    let estimate = (Double(target) * 1000 + retained) * media.duration / 8 / 0.98
    return AppleRecommendation(savingsPercent: percent, videoKbps: target, estimatedBytes: Int64(exactly: estimate.rounded()),
        explanation: "\(percent)% smaller target · video \(target) kb/s · retained streams \(Int(retained / 1000)) kb/s · 2% container allowance." + (copy ? " Low source bitrate. Consider copying video." : ""), suggestCopy: copy)
}

private struct MediaPlan {
    var plan = Plan()
    var streams: [StreamPlan] = []
    var edits: [String] = []
    mutating func block(_ message: String) {
        plan.warnings.append(message)
        plan.blocked = true
    }
}

extension Rule {
    func matches(_ track: Track, _ number: Int) -> Bool {
        func matchesValue(_ pattern: String, _ value: String) -> Bool {
            pattern.isEmpty || pattern == "*" || pattern.caseInsensitiveCompare(value) == .orderedSame
        }
        return kind == track.kind && (position == 0 || position == number) &&
            matchesValue(language, track.language) && matchesValue(codec, track.codec) &&
            (contains.isEmpty || contains == "*" || track.title.localizedCaseInsensitiveContains(contains)) &&
            (flag == "Any" || (flag == "Default" && track.isDefault) || (flag == "Forced" && track.forced))
    }
}

private func render(_ template: String, _ track: Track) -> String {
    let channel = [1: "1.0", 2: "2.0", 6: "5.1", 8: "7.1"][track.channels] ?? "\(track.channels).0"
    let name = ["opus":"Opus", "ac3":"AC3", "eac3":"E-AC3"][track.codec] ?? track.codec.uppercased()
    return template.replacingOccurrences(of: "{codec}", with: name)
        .replacingOccurrences(of: "{channels}", with: channel)
        .replacingOccurrences(of: "{language}", with: track.language)
}

extension Engine {
    func plan(_ media: Media, settings: Settings, source: URL, destination: URL?, test: Bool) -> Plan {
        prepare(media, settings, source, destination, test).plan
    }

    private func prepare(_ media: Media, _ s: Settings, _ source: URL, _ destination: URL?, _ test: Bool) -> MediaPlan {
        var job = MediaPlan()
        if (try? s.validatedProfile()) == nil {
            job.block("Invalid profile settings.")
            job.plan.summary = "Blocked"
            return job
        }
        if !["ultrafast", "superfast", "veryfast", "faster", "fast", "medium", "slow", "slower", "veryslow", "placebo"].contains(s.preset) {
            job.block("Invalid x265 preset.")
        }
        let quick = s.mode == "Quick Edit"
        let encode = s.mode == "Encode"
        let videos = media.tracks.filter { $0.kind == "Video" }
        if videos.isEmpty { job.block("No video stream.") }
        if encode && s.hevc == "Skip file" && videos.first?.codec == "hevc" {
            job.plan.skip = true
            job.plan.summary = "Skipped HEVC source"
            return job
        }
        if quick {
            if media.url.pathExtension.lowercased() != "mkv" || test { job.block("Quick Edit requires an MKV and cannot create samples.") }
            if !s.languages.isEmpty || !s.chapters || !s.metadata { job.block("Quick Edit only changes track metadata.") }
            if s.backup && fm.fileExists(atPath: media.url.appendingPathExtension("bak").path) {
                job.block("Backup already exists. Move the .bak file before editing.")
            }
            if !s.backup { job.plan.warnings.append("Original will be replaced without a backup.") }
        }
        if test && (s.testStart < 0 || s.testSeconds <= 0 || (media.duration > 0 && Double(s.testStart) >= media.duration)) {
            job.block("Invalid sample interval.")
        }
        let languages = s.languages.lowercased().split { ", ;\n".contains($0) }.map(String.init)
        var positions = [String: Int]()
        var counts = Array(repeating: 0, count: s.rules.count)
        var encoder = "remux"
        for track in media.tracks {
            positions[track.kind, default: 0] += 1
            let number = positions[track.kind]!
            var item = StreamPlan(input: track, output: track, position: number)
            let label = "\(track.kind) \(number) · \(track.codec) \(track.language) \(track.title)"
            if track.kind == "Video" && encode && s.video != "Copy" && !(track.codec == "hevc" && s.hevc == "Copy video") {
                item.codec = s.video == "Apple HEVC" ? "hevc_videotoolbox" : "libx265"
                item.output.codec = "hevc"
                encoder = s.video == "Apple HEVC" ? "hevc" : "x265"
            }
            guard ["Audio", "Subtitle"].contains(track.kind) else {
                if !quick && track.kind == "Data" { job.block("MKV cannot preserve data stream #\(track.id).") }
                job.streams.append(item)
                continue
            }
            let match = s.rules.firstIndex { $0.matches(track, number) }
            if let match { counts[match] += 1 }
            let rule = match.map { s.rules[$0] } ?? Rule()
            let stereo = ["Convert to stereo", "Add stereo"].contains(rule.action)
            if quick && (!["Rename", "Keep"].contains(rule.action) || rule.priority != 0) {
                job.block("Quick Edit cannot remove, convert or reorder tracks.")
            }
            if rule.action == "Remove" {
                job.plan.details.append("\(label) → Remove")
                continue
            }
            if stereo && track.kind != "Audio" { job.block("Stereo conversion requires an audio track.") }
            item.priority = rule.priority
            if rule.action == "Add stereo" {
                item.languageRank = languages.firstIndex(of: track.language.lowercased()) ?? Int.max
                job.streams.append(item)
                item.duplicate = true
                item.output.isDefault = false
            }
            if !rule.newLanguage.isEmpty {
                if rule.newLanguage.range(of: "^[a-zA-Z]{3}$", options: .regularExpression) == nil {
                    job.block("Use a three-letter language code.")
                }
                item.output.language = rule.newLanguage.lowercased()
            }
            item.languageRank = languages.firstIndex(of: item.output.language.lowercased()) ?? Int.max
            if rule.defaultFlag != "Keep" { item.output.isDefault = rule.defaultFlag == "On" }
            if rule.forcedFlag != "Keep" { item.output.forced = rule.forcedFlag == "On" }
            if track.kind == "Audio" && (stereo || (encode && s.audio != "Copy" && !["Keep", "Copy"].contains(rule.action))) {
                let selected = stereo && rule.outputCodec != "Profile" ? rule.outputCodec : (s.audio == "Copy" ? "Opus" : s.audio)
                item.output.codec = selected.lowercased().replacingOccurrences(of: "-", with: "")
                item.codec = selected == "Opus" ? "libopus" : item.output.codec
                if stereo || s.channels == "Stereo" { item.output.channels = 2 }
                item.bitrate = rule.bitrate == 0 ? s.bitrate : rule.bitrate
                if selected == "Copy" { job.block("Select a stereo encoder.") }
                if ["AC3", "E-AC3"].contains(selected) && item.output.channels > 6 {
                    job.block("Dolby audio requires at most six channels.")
                }
                if selected == "AC3" && ![32,40,48,56,64,80,96,112,128,160,192,224,256,320,384,448,512,576,640].contains(item.bitrate) {
                    job.block("Unsupported AC3 bitrate.")
                }
                if selected == "Opus" && (!(6...512).contains(item.bitrate) || item.output.channels > 8) {
                    job.block("Opus requires 6–512 kb/s and at most eight channels.")
                }
                if !s.audioTitle.isEmpty { item.output.title = render(s.audioTitle, item.output) }
            }
            if !rule.title.isEmpty { item.output.title = render(rule.title, item.output) }
            if !quick && track.codec == "mov_text" {
                item.codec = "srt"
                item.output.codec = "subrip"
                job.plan.warnings.append("Converting mov_text to SRT for MKV. Subtitle styling may change.")
            }
            if quick {
                var options = [String]()
                if item.output.language != track.language { options += ["--set", "language=\(item.output.language)"] }
                if item.output.title != track.title { options += ["--set", "name=\(item.output.title)"] }
                if item.output.isDefault != track.isDefault { options += ["--set", "flag-default=\(item.output.isDefault ? 1 : 0)"] }
                if item.output.forced != track.forced { options += ["--set", "flag-forced=\(item.output.forced ? 1 : 0)"] }
                if !options.isEmpty {
                    let kind = track.kind == "Audio" ? "a" : "s"
                    job.edits += ["--edit", "track:\(kind)\(number)"] + options
                }
            }
            job.streams.append(item)
        }
        for (i, count) in counts.enumerated() {
            let rule = s.rules[i]
            if count == 0 {
                let message = "Rule \(i + 1) matched no available tracks."
                job.plan.warnings.append(message)
            }
            if count > 1 && rule.action == "Remove" && rule.language != "*" && rule.codec != "*" {
                job.block("Rule \(i + 1) removes multiple tracks. Use a position or an explicit * filter.")
            }
        }
        for kind in ["Audio", "Subtitle"] {
            let indices = job.streams.indices.filter { job.streams[$0].input.kind == kind }
            let ordered = indices.map { job.streams[$0] }.sorted {
                if $0.priority != $1.priority { return $0.priority > $1.priority }
                return $0.languageRank < $1.languageRank
            }
            for (i, stream) in zip(indices, ordered) { job.streams[i] = stream }
            if ordered.filter({ $0.output.isDefault }).count > 1 { job.plan.warnings.append("Multiple default \(kind.lowercased()) tracks.") }
            if indices.isEmpty && media.tracks.contains(where: { $0.kind == kind }) {
                job.plan.warnings.append("All \(kind.lowercased()) tracks removed.")
            }
        }
        if !media.hdr.isEmpty && encoder != "remux" { job.plan.warnings.append("\(media.hdr) metadata may be lost during video encoding.") }
        if encoder == "hevc" {
            if let percent = s.appleSavingsPercent {
                let rec = recommendation(media, job.streams, percent)
                job.plan.appleRecommendation = rec
                job.plan.details.append(rec.explanation)
                if rec.videoKbps == nil { job.block(rec.explanation) }
            }
            let kbps = job.plan.appleRecommendation?.videoKbps ?? s.appleKbps ?? s.videoMbps * 1000
            if !job.plan.blocked { job.plan.effectiveAppleKbps = kbps }
            let target = kbps * 1000
            let count = job.streams.filter { $0.codec == "hevc_videotoolbox" }.count
            if let rate = media.bitRate, Double(target) * Double(count) > Double(rate) {
                job.plan.warnings.append("Apple HEVC target (\(target / 1000 * count) kb/s) exceeds the total source bitrate (\(rate / 1000) kb/s). Output may be larger. Try a test clip.")
            } else if let rate = media.videoBitRate, target > rate,
                      job.streams.first(where: { $0.input.kind == "Video" })?.codec == "hevc_videotoolbox" {
                job.plan.warnings.append("Apple HEVC target (\(target / 1000) kb/s) exceeds the source video bitrate (\(rate / 1000) kb/s). Output may be larger. Try a test clip.")
            }
            let seconds = test ? min(Double(s.testSeconds), media.duration - Double(s.testStart)) : media.duration
            if seconds > 0, let bytes = Int64(exactly: (seconds * Double(target) * Double(count) / 8).rounded()) {
                let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                job.plan.details.append("Estimated Apple HEVC video size: \(size) (excluding other streams and container).")
            }
        }
        for item in job.streams {
            let t = item.output
            let action = item.duplicate ? "Copy + stereo" : item.codec
            let flags = (t.isDefault ? " default" : "") + (t.forced ? " forced" : "")
            job.plan.details.append("\(t.kind) \(item.position) · \(item.input.codec) → \(action) \(t.codec) \(t.language) \(t.title)\(flags)")
        }
        if quick {
            job.plan.output = media.url
            if job.edits.isEmpty && !job.plan.blocked {
                job.plan.skip = true
                job.plan.warnings.append("No metadata changes.")
            }
        } else {
            setOutput(&job, media.url, s, source, destination, encoder, test)
        }
        job.plan.summary = job.plan.blocked ? "Blocked" : job.plan.skip ? "Skipped" : quick ? "Edit MKV metadata" :
            "\(encoder) · \(job.streams.count) streams → \(job.plan.output?.lastPathComponent ?? "")"
        return job
    }

    private func setOutput(_ job: inout MediaPlan, _ input: URL, _ s: Settings, _ source: URL,
                           _ destination: URL?, _ encoder: String, _ test: Bool) {
        let parent = input.deletingLastPathComponent()
        var directory = destination ?? parent
        func safe(_ text: String) -> Bool {
            !text.isEmpty && text != "." && text != ".." && !text.contains("/") && !text.contains("\0")
        }
        if s.layout == "Encode subfolder" {
            guard safe(s.subfolder) else { job.block("Invalid subfolder name."); return }
            directory = parent.appendingPathComponent(s.subfolder, isDirectory: true)
        } else if destination == nil {
            job.block("Choose a destination folder.")
            return
        } else if s.layout == "Preserve structure" && source.standardizedFileURL.path != input.standardizedFileURL.path {
            let root = source.standardizedFileURL.pathComponents
            let parts = parent.standardizedFileURL.pathComponents
            guard parts.starts(with: root) else { job.block("Input lies outside source folder."); return }
            for part in parts.dropFirst(root.count) { directory.appendPathComponent(part, isDirectory: true) }
        }
        let base = input.deletingPathExtension().lastPathComponent
        var name = base
        if s.naming == "Automatic" {
            if encoder != "remux" { name = base.replacingOccurrences(of: "[Hh]\\.?264", with: encoder, options: .regularExpression) }
            if name == base { name += "." + encoder }
        } else if s.naming == "Custom" {
            name = s.template.replacingOccurrences(of: "{encoder}", with: encoder).replacingOccurrences(of: "{name}", with: base)
        }
        guard safe(name) else { job.block("Invalid output name."); return }
        if test { name += ".sample" }
        var url = directory.appendingPathComponent(name + ".mkv")
        if fm.fileExists(atPath: url.path) {
            if s.collision == "Number" {
                var number = 2
                while fm.fileExists(atPath: url.path) {
                    url = directory.appendingPathComponent("\(name) (\(number)).mkv")
                    number += 1
                }
            } else {
                job.plan.skip = true
                job.plan.warnings.append("Output already exists.")
            }
        }
        job.plan.output = url
    }
}

extension Engine {
    private func fingerprint(_ url: URL) throws -> String {
        let attributes = try fm.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let date = attributes[.modificationDate] as? Date else { throw MediaError("Expected a regular file.") }
        return [.systemNumber, .systemFileNumber, .size].map {
            (attributes[$0] as? NSNumber)?.stringValue ?? "-"
        }.joined(separator: ":") + ":\(date.timeIntervalSince1970)"
    }

    private func arguments(_ job: MediaPlan, _ s: Settings, _ input: URL, _ output: URL, _ test: Bool,
                           interval: Range<Double>? = nil) -> [String] {
        var args = ["-nostdin", "-hide_banner", "-loglevel", "error", "-xerror", "-n", "-progress", "pipe:1", "-nostats"]
        if test { args += ["-ss", String(interval?.lowerBound ?? Double(s.testStart))] }
        args += ["-protocol_whitelist", "file", "-i", input.path]
        if test {
            let length = interval.map { $0.upperBound - $0.lowerBound } ?? Double(s.testSeconds)
            args += ["-t", String(length), "-avoid_negative_ts", "disabled"]
        }
        for item in job.streams { args += ["-map", "0:\(item.input.id)"] }
        args += ["-map_metadata", s.metadata ? "0" : "-1", "-map_chapters", s.chapters ? "0" : "-1"]
        for (index, item) in job.streams.enumerated() {
            let track = item.output
            args += ["-c:\(index)", item.codec]
            if item.codec != "copy" {
                if track.kind == "Video" {
                    var effective = s
                    effective.appleKbps = job.plan.effectiveAppleKbps ?? s.appleKbps
                    args += videoOptions(item.codec, index: index, settings: effective)
                    if s.resolution != "Original" { args += ["-filter:\(index)", "scale=-2:\(s.resolution.dropLast())"] }
                    if s.fps != "Original" { args += ["-r:\(index)", s.fps] }
                } else if track.kind == "Audio" {
                    if track.channels > 0 { args += ["-ac:\(index)", String(track.channels)] }
                    if item.codec != "flac" { args += ["-b:\(index)", "\(item.bitrate)k"] }
                    if item.codec == "libopus" {
                        args += ["-vbr:\(index)", s.vbr ? "on" : "off", "-compression_level:\(index)", String(s.compression)]
                    }
                    if s.normalize { args += ["-filter:\(index)", "loudnorm"] }
                }
                if s.clearStats {
                    for key in item.input.stats { args += ["-metadata:s:\(index)", key + "="] }
                }
            }
            if ["Audio", "Subtitle"].contains(track.kind) {
                args += ["-metadata:s:\(index)", "title=\(track.title)", "-metadata:s:\(index)", "language=\(track.language)"]
            }
            var flags = track.dispositions.filter { $0 != "default" && $0 != "forced" }
            if track.isDefault { flags.append("default") }
            if track.forced { flags.append("forced") }
            args += ["-disposition:\(index)", flags.isEmpty ? "0" : flags.joined(separator: "+")]
        }
        return args + ["-f", "matroska", output.path]
    }

    private func validate(_ file: URL, _ job: MediaPlan, _ media: Media, _ s: Settings, _ test: Bool) throws -> Media {
        let result = try probe(file)
        guard result.duration > 0 || media.duration == 0,
              result.tracks.count == job.streams.count,
              test || result.chapters == (s.chapters ? media.chapters : 0) else {
            throw MediaError("Validation failed: duration, stream or chapter count mismatch.")
        }
        for kind in Set(job.streams.map({ $0.output.kind })) {
            let expected = job.streams.map(\.output).filter { $0.kind == kind }
            let actual = result.tracks.filter { $0.kind == kind }
            guard expected.count == actual.count else { throw MediaError("Missing \(kind) stream.") }
            for (a, b) in zip(expected, actual) {
                guard a.codec == b.codec,
                      !["Audio", "Subtitle"].contains(kind) ||
                      (a.title == b.title && a.language == b.language && a.channels == b.channels &&
                       a.isDefault == b.isDefault && a.forced == b.forced) else {
                    throw MediaError("Validation failed for \(kind) stream #\(a.id).")
                }
            }
        }
        return result
    }

    func run(_ media: Media, settings s: Settings, source: URL, destination: URL?, test: Bool,
             progress: @escaping (Double, String) -> Void) throws -> URL {
        metrics = RunMetrics()
        try checkpoint()
        _ = try s.validatedProfile()
        let job = prepare(media, s, source, destination, test)
        let codecs = Set(job.streams.filter { $0.input.kind == "Video" }.map(\.codec))
        metrics.encoder = codecs.sorted().joined(separator: " + ")
        guard !job.plan.blocked && !job.plan.skip, let output = job.plan.output else {
            throw MediaError(job.plan.warnings.first ?? job.plan.summary)
        }
        func checkSource() throws {
            guard try fingerprint(media.url) == media.fingerprint else {
                throw MediaError("Source changed. Scan the file again.")
            }
        }
        try checkSource()
        let directory = output.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".muxora-\(UUID().uuidString).mkv")
        defer { try? fm.removeItem(at: temporary) }
        if s.mode == "Quick Edit" {
            try invoke("mkvpropedit", ["--version"])
            progress(0.1, "Preparing edit")
            try fm.copyItem(at: media.url, to: temporary)
            guard try probe(temporary).tracks == media.tracks else { throw MediaError("Track order changed. Rescan the file.") }
            try invoke("mkvpropedit", [temporary.path] + job.edits)
        } else {
            var parser = EncodingProgress(duration: media.duration, settings: s, test: test)
            let start = activeClock()
            defer {
                let elapsed = activeClock() - start
                if elapsed > 0 {
                    if let seconds = parser.processedSeconds, seconds > 0 { metrics.speed = seconds / elapsed }
                    if let frames = parser.frames, frames > 0 { metrics.averageFPS = Double(frames) / elapsed }
                }
                metrics.peakFPS = parser.peakFPS
            }
            try invoke("ffmpeg", arguments(job, s, media.url, temporary, test)) { line in
                if let update = parser.consume(line) { progress(update.fraction, update.detail) }
            }
        }
        progress(0.99, "Validating")
        var result: Media
        do { result = try validate(temporary, job, media, s, test) }
        catch {
            if !(error is CancellationError) { metrics.warnings.append(error.localizedDescription) }
            throw error
        }
        metrics.checkOutput(media, result, settings: s, test: test)
        if s.reportsEnabled != false && s.qualityEnabled == true {
            if test || codecs == ["copy"] || job.streams.first(where: { $0.input.kind == "Video" })?.codec == "copy" {
                metrics.warnings.append("Quality skipped: requires a full encode of the first video stream.")
            } else {
                progress(0.99, "Comparing video quality")
                var measurement = metrics
                try measureQuality(media, result, metrics: &measurement)
                metrics = measurement
            }
        }
        try checkpoint()
        try checkSource()
        if s.mode == "Quick Edit" {
            if s.backup {
                let backup = output.appendingPathExtension("bak")
                try fm.copyItem(at: output, to: backup)
            }
            try checkpoint()
            try checkSource()
            guard rename(temporary.path, output.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else {
            guard renamex_np(temporary.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        result.url = output
        metrics.output = result
        progress(1, "Complete")
        return output
    }
}

extension Engine {
    func compare(_ media: Media, settings: Settings, sceneCount: Int, secondsPerScene: Int,
                 manualStart: Double? = nil, scratch: URL, qualityTarget: Double? = nil,
                 progress: @escaping (Double, String) -> Void) throws -> [ComparisonResult] {
        try checkpoint()
        let scenes = try ComparisonScene.select(duration: media.duration, count: sceneCount,
                                                seconds: secondsPerScene, manualStart: manualStart)
        guard let video = media.tracks.first(where: { $0.kind == "Video" }) else {
            throw MediaError("No video stream.")
        }
        func checkInput() throws {
            try checkpoint()
            guard try fingerprint(media.url) == media.fingerprint else { throw MediaError("Source changed. Scan again.") }
        }
        try checkInput()
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        let work = scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false)
        var finished = false
        defer { if !finished { try? fm.removeItem(at: work) } }
        var profiles = [Settings]()
        for codec in ["Copy", "Apple HEVC", "x265"] {
            var profile = settings
            profile.mode = "Encode"
            profile.video = codec
            profile.hevc = "Re-encode"
            profiles.append(profile)
            guard qualityTarget != nil else { continue }
            if codec == "Apple HEVC" {
                let rate = media.bitRate.map { Double($0) } ?? Double(media.sizeBytes ?? 0) * 8 / media.duration
                for fraction in [0.35, 0.55, 0.8] where rate.isFinite && rate > 0 {
                    profile.appleSavingsPercent = nil
                    profile.appleKbps = Int(min(100000, max(50, (rate * fraction / 1000).rounded())))
                    if !profiles.contains(where: { $0.video == codec && $0.appleSavingsPercent == nil && $0.appleKbps == profile.appleKbps }) {
                        profiles.append(profile)
                    }
                }
            } else if codec == "x265" {
                for crf in [18, 24, 30] where crf != settings.crf {
                    profile.crf = crf
                    profiles.append(profile)
                }
            }
        }
        let intermediate = work.appendingPathComponent("samples", isDirectory: true)
        try fm.createDirectory(at: intermediate, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: intermediate) }
        var results = [ComparisonResult]()
        var playbackSources: [Int: [(scene: Int, url: URL, stream: Int)]] = [
            0: scenes.indices.map { ($0, media.url, video.id) }
        ]
        for (index, profile) in profiles.enumerated() {
            try checkInput()
            let candidate = profile.video
            var result = ComparisonResult(title: candidate == "Copy" ? "Original (copy)" : candidate, settings: profile)
            do {
                var sample = profile
                sample.layout = "Single folder"
                sample.naming = "Automatic"
                sample.testStart = 0
                sample.testSeconds = secondsPerScene
                let job = prepare(media, sample, media.url, work, true)
                guard !job.plan.blocked, !job.plan.skip,
                      let encodedVideo = job.streams.firstIndex(where: { $0.input.id == video.id }) else {
                    throw MediaError(job.plan.warnings.joined(separator: "\n"))
                }
                if candidate == "Apple HEVC", let rate = job.plan.effectiveAppleKbps {
                    result.settings.appleSavingsPercent = nil
                    result.settings.appleKbps = rate
                }
                var sizes = [Double](), times = [Double]()
                var totalDuration = 0.0, totalSize = 0.0, totalTime = 0.0
                for (sceneIndex, scene) in scenes.enumerated() {
                    try checkInput()
                    let fraction = Double(index * scenes.count + sceneIndex) / Double(profiles.count * scenes.count)
                    progress(fraction, "\(result.title) · Scene \(sceneIndex + 1)/\(scenes.count)")
                    let clip = intermediate.appendingPathComponent("\(index)-\(sceneIndex).mkv")
                    let isReference = candidate == "Copy"
                    defer { if isReference { try? fm.removeItem(at: clip) } }
                    let interval = scene.interval
                    let length = interval.upperBound - interval.lowerBound
                    let start = activeClock()
                    try invoke("ffmpeg", arguments(job, sample, media.url, clip, true, interval: interval)) { _ in }
                    let elapsed = activeClock() - start
                    let size = try comparisonSize(clip, duration: length, fullDuration: media.duration)
                    sizes.append(size)
                    times.append(elapsed * media.duration / length)
                    totalDuration += length
                    totalSize += size * length
                    totalTime += elapsed

                    if !isReference && result.qualityError == nil {
                        do {
                            var measurement = RunMetrics()
                            let output = try probe(clip)
                            try measureQuality(media, output, interval: interval, metrics: &measurement)
                            if let score = measurement.vmaf {
                                result.sceneScores.append(score)
                            } else {
                                result.qualityError = measurement.warnings.first ?? "VMAF unavailable."
                            }
                        } catch is CancellationError { throw CancellationError() }
                        catch { result.qualityError = "VMAF unavailable for this sample." }
                    }
                    // Decode through the same input seek as the encoder. Stream-copy samples may
                    // include an earlier keyframe and cannot serve as an aligned visual reference.
                    let offsets = [0.0, length * 0.5]
                    for offset in offsets {
                        let png = work.appendingPathComponent(UUID().uuidString + ".png")
                        let input = isReference ? media.url : clip
                        var args = ["-nostdin", "-v", "error", "-n"]
                        if isReference { args += ["-ss", String(interval.lowerBound)] }
                        args += ["-protocol_whitelist", "file", "-i", input.path, "-map",
                                 "0:\(isReference ? video.id : encodedVideo)", "-vf",
                                 "setpts=PTS-STARTPTS,select=gte(t\\,\(offset))", "-frames:v", "1",
                                 "-threads", "1", "-c:v", "png", "-f", "image2", png.path]
                        try invoke("ffmpeg", args)
                        if fm.fileExists(atPath: png.path) {
                            result.frames.append(ComparisonFrame(sceneIndex: sceneIndex,
                                timestamp: interval.lowerBound + offset, url: png))
                        } else if offset == 0 { throw MediaError("No video frame in the sampled interval.") }
                    }
                    if !isReference {
                        playbackSources[index, default: []].append((sceneIndex, clip, encodedVideo))
                    }
                }
                guard let mean = Int64(exactly: (totalSize / totalDuration).rounded()),
                      let lo = sizes.min().flatMap({ Int64(exactly: $0.rounded()) }),
                      let hi = sizes.max().flatMap({ Int64(exactly: $0.rounded()) }),
                      let fastest = times.min(), let slowest = times.max() else {
                    throw MediaError("Sample estimates are outside the supported range.")
                }
                result.estimatedBytes = mean
                result.bytesRange = lo...hi
                result.estimatedSeconds = totalTime * media.duration / totalDuration
                result.secondsRange = fastest...slowest
            } catch is CancellationError { throw CancellationError() }
            catch { result.error = error.localizedDescription }
            results.append(result)
        }
        try checkInput()
        var retained = Array(results.indices)
        if let target = qualityTarget, let original = results.first {
            let baseline = min(original.estimatedBytes ?? 0, media.sizeBytes ?? 0)
            retained = [0]
            for codec in ["Apple HEVC", "x265"] {
                let group = results.indices.filter { results[$0].settings.video == codec }
                if let index = ComparisonResult.bestIndex(in: results, among: group, target: target)
                    ?? group.first(where: { results[$0].error == nil }) ?? group.first {
                    retained.append(index)
                }
            }
            let winnerIndex = retained.dropFirst().filter { index in
                let row = results[index]
                return row.error == nil && row.qualityError == nil && row.sceneScores.count == scenes.count &&
                    row.sceneScores.allSatisfy { $0.isFinite && $0 >= target } && (row.estimatedBytes ?? .max) < baseline
            }.min { (results[$0].estimatedBytes ?? .max) < (results[$1].estimatedBytes ?? .max) }
            if let winnerIndex { results[winnerIndex].recommended = true }
            results[0].searchHasIncompleteScores = results.dropFirst().contains {
                $0.error != nil || $0.qualityError != nil || $0.sceneScores.count != scenes.count ||
                    !$0.sceneScores.allSatisfy { $0.isFinite }
            }
            for index in results.indices where !retained.contains(index) {
                let row = results[index]
                if let issue = row.error ?? row.qualityError {
                    let detail = row.settings.video == "x265" ? "CRF \(row.settings.crf)" :
                        row.settings.appleKbps.map { "\($0) kb/s" } ?? "profile bitrate"
                    let message = issue.split(whereSeparator: \.isNewline).first.map(String.init) ?? issue
                    results[0].hiddenCandidateFailures.append("\(row.title) (\(detail)): \(message)")
                }
                for frame in row.frames { try? fm.removeItem(at: frame.url) }
                for source in playbackSources[index] ?? [] where source.url.deletingLastPathComponent() == intermediate {
                    try? fm.removeItem(at: source.url)
                }
            }
        }
        let previewCount = retained.reduce(0) { $0 + (playbackSources[$1]?.count ?? 0) }
        var previewsDone = 0
        for index in retained {
            let isReference = results[index].settings.video == "Copy"
            for source in playbackSources[index] ?? [] {
                try checkInput()
                let endOfEncoding = 1 - 1 / Double(profiles.count * scenes.count)
                let fraction = endOfEncoding + (1 - endOfEncoding) * Double(previewsDone) / Double(previewCount)
                progress(fraction, "Preparing playback · \(results[index].title) · Scene \(source.scene + 1)/\(scenes.count)")
                previewsDone += 1
                let preview = work.appendingPathComponent(UUID().uuidString + ".mp4")
                do {
                    let isProxy = try comparisonPreview(source.url, stream: source.stream, output: preview,
                        reference: isReference ? media : nil, interval: scenes[source.scene].interval)
                    results[index].previewClips[source.scene] = preview
                    if isProxy { results[index].previewProxyScenes.insert(source.scene) }
                } catch is CancellationError { throw CancellationError() }
                catch { try? fm.removeItem(at: preview) }
            }
        }
        try checkInput()
        finished = true
        progress(1, "Complete")
        return retained.map { results[$0] }
    }

    private func comparisonPreview(_ source: URL, stream: Int, output: URL, reference: Media?,
                                   interval: Range<Double>) throws -> Bool {
        let length = interval.upperBound - interval.lowerBound
        var args = ["-nostdin", "-v", "error", "-xerror", "-abort_on", "empty_output", "-n"]
        if reference != nil { args += ["-ss", String(interval.lowerBound)] }
        args += ["-protocol_whitelist", "file", "-i", source.path, "-map", "0:\(stream)",
                 "-map_metadata", "-1", "-map_chapters", "-1"]
        let container = ["-movflags", "+faststart", "-f", "mp4", output.path]
        var tenBit = false
        if let reference {
            tenBit = (reference.bitDepth ?? 0) > 8 || !reference.hdr.isEmpty
        } else {
            let data = try invoke("ffprobe", ["-v", "error", "-protocol_whitelist", "file",
                "-select_streams", String(stream), "-show_entries", "stream=codec_name,profile,pix_fmt,color_transfer",
                "-of", "json", source.path])
            let document = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let track = (document?["streams"] as? [[String: Any]])?.first
            let format = track?["pix_fmt"] as? String
            let transfer = track?["color_transfer"] as? String ?? ""
            tenBit = (pixelDepth(format) ?? 0) > 8 || ["smpte2084", "arib-std-b67"].contains(transfer)
            if track?["codec_name"] as? String == "hevc",
               ["Main", "Main 10"].contains(track?["profile"] as? String ?? ""),
               ["yuv420p", "yuv420p10le"].contains(format ?? "") {
                do {
                    try invoke("ffmpeg", args + ["-c:v", "copy", "-tag:v", "hvc1"] + container)
                    return false
                } catch is CancellationError { throw CancellationError() }
                catch { try? fm.removeItem(at: output) }
            }
        }
        // Accurate seeking requires decoding the source. Encode a high-quality 4:2:0 proxy with
        // original cadence and dimensions (pad odd dimensions for codec alignment).
        args += ["-t", String(length), "-vf", "setpts=PTS-STARTPTS,pad=ceil(iw/2)*2:ceil(ih/2)*2",
                 "-fps_mode", "passthrough", "-crf", "12", "-threads", "4"]
        if tenBit {
            args += ["-c:v", "libx265", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le",
                     "-x265-params", "pools=4:log-level=error", "-tag:v", "hvc1"]
        } else {
            args += ["-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p"]
        }
        try invoke("ffmpeg", args + container)
        return true
    }

    private func comparisonSize(_ clip: URL, duration: Double, fullDuration: Double) throws -> Double {
        let attributes = try fm.attributesOfItem(atPath: clip.path)
        guard let size = attributes[.size] as? NSNumber else { throw MediaError("Sample size unavailable.") }
        // Attachments are stored once per file. Exclude keyframe preroll from copied video.
        let info = try invoke("ffprobe", ["-v", "error", "-protocol_whitelist", "file", "-show_entries",
            "stream=codec_type,extradata_size", "-of", "json", clip.path])
        let object = try JSONSerialization.jsonObject(with: info) as? [String: Any]
        let streams = object?["streams"] as? [[String: Any]] ?? []
        let fixed = streams.filter { $0["codec_type"] as? String == "attachment" }
            .reduce(0.0) { $0 + (($1["extradata_size"] as? NSNumber)?.doubleValue ?? 0) }
        var preroll = 0.0
        try invoke("ffprobe", ["-v", "error", "-protocol_whitelist", "file", "-select_streams", "v",
            "-show_packets", "-show_entries", "packet=pts_time,size", "-of", "csv=p=0", clip.path]) { line in
            let fields = line.split(separator: ",")
            if fields.count >= 2, let pts = Double(fields[0]), pts < 0, let bytes = Double(fields[1]) {
                preroll += bytes
            }
        }
        return fixed + max(0, size.doubleValue - fixed - preroll) * fullDuration / duration
    }
}

func videoOptions(_ codec: String, index: Int, settings s: Settings) -> [String] {
    switch codec {
    case "libx265":
        return ["-crf:\(index)", String(s.crf), "-preset:\(index)", s.preset,
                "-threads:\(index)", String(s.threads), "-x265-params:\(index)", "pools=\(s.threads):log-level=error"]
    case "hevc_videotoolbox":
        var args = ["-b:\(index)", s.appleKbps.map { "\($0)k" } ?? "\(s.videoMbps)M"]
        switch s.appleLoad {
        case "Light": args += ["-power_efficient:\(index)", "1"]
        case "High": args += ["-prio_speed:\(index)", "1"]
        default: break
        }
        return args
    default: return []
    }
}

struct EncodingProgress {
    private(set) var frames: Int?
    private(set) var peakFPS: Double?
    private(set) var processedSeconds: Double?
    private let duration: Double
    private var speed = ""
    private var microseconds: Double?

    init(duration: Double, settings: Settings, test: Bool) {
        let available = duration.isFinite && duration > 0 ? duration : 0
        self.duration = test ? min(Double(settings.testSeconds), max(0, available - Double(settings.testStart))) : available
    }

    static func eta(_ seconds: Double) -> String? {
        guard seconds >= 0, let total = Int(exactly: seconds.rounded(.up)) else { return nil }
        let days = total / 86400, hours = total / 3600 % 24, minutes = total / 60 % 60
        let tail = String(format: "%02ds", total % 60)
        if days > 0 { return "\(days)d " + String(format: "%02dh %02dm ", hours, minutes) + tail }
        if hours > 0 { return String(format: "%dh %02dm ", hours, minutes) + tail }
        if minutes > 0 { return "\(minutes)m " + tail }
        return "\(total)s"
    }

    mutating func consume(_ line: String) -> (fraction: Double, detail: String)? {
        if line.hasPrefix("frame="), let n = Int(line.dropFirst(6).trimmingCharacters(in: .whitespaces)), n > 0 {
            frames = n
        }
        if line.hasPrefix("fps="), let fps = Double(line.dropFirst(4).trimmingCharacters(in: .whitespaces)),
           fps.isFinite, fps > 0 { peakFPS = max(peakFPS ?? 0, fps) }
        if line.hasPrefix("speed=") { speed = line.dropFirst(6).trimmingCharacters(in: .whitespaces) }
        if line.hasPrefix("out_time_us=") { microseconds = Double(line.dropFirst(12)) }
        guard line == "progress=continue" || line == "progress=end" else { return nil }
        defer { speed = ""; microseconds = nil }
        guard let us = microseconds, us.isFinite else { return nil }
        let seconds = max(0, us / 1_000_000)
        processedSeconds = seconds
        let fraction = duration > 0 ? min(0.98, seconds / duration) : 0
        guard speed.hasSuffix("x"), let rate = Double(speed.dropLast()), rate.isFinite, rate > 0 else {
            return (fraction, "")
        }
        guard duration > 0, let remaining = Self.eta(max(0, duration - seconds) / rate) else {
            return (fraction, speed)
        }
        return (fraction, "\(speed) · ETA \(remaining)")
    }
}

extension RunMetrics {
    mutating func checkOutput(_ source: Media, _ result: Media, settings: Settings, test: Bool) {
        if !test, let input = source.sizeBytes, let output = result.sizeBytes, output > input {
            warnings.append("Output is larger than the source.")
        }
        if source.hdr != result.hdr { warnings.append("HDR metadata changed.") }
        let expected = test ? min(Double(settings.testSeconds), source.duration - Double(settings.testStart)) : source.duration
        if expected > 0 && abs(expected - result.duration) > 1 {
            warnings.append("Output duration differs from the expected duration by more than one second.")
        }
    }
}

// Compare decoded timestamps before accepting scores. The filter graph pairs frames by
// ordinal so container time-base rounding cannot reuse the previous reference frame.
struct FrameAlignment {
    private var pending = [Int: Double]()
    private var counts = [0, 0]
    private var valid = true

    var aligned: Bool { valid && counts[0] > 0 && counts[0] == counts[1] && pending.isEmpty }

    mutating func consume(_ line: String) {
        guard valid else { return }
        let parts = line.split(separator: " ")
        guard parts.count == 3, let stream = Int(parts[0]), counts.indices.contains(stream),
              let frame = Int(parts[1]), frame == counts[stream],
              let pts = Double(parts[2]), pts.isFinite, pts >= 0 else {
            valid = false
            return
        }
        counts[stream] += 1
        if let other = pending.removeValue(forKey: frame) {
            valid = abs(other - pts) <= 2_000
        } else if pending.count < 4096 {
            pending[frame] = pts
        } else {
            valid = false
        }
    }
}

extension Engine {
    private func measureQuality(_ source: Media, _ output: Media, interval: Range<Double>? = nil, metrics: inout RunMetrics) throws {
        guard let original = source.tracks.first(where: { $0.kind == "Video" }),
              let encoded = output.tracks.first(where: { $0.kind == "Video" }),
              source.hdr.isEmpty, output.hdr.isEmpty,
              let width = source.width, let height = source.height,
              width == output.width, height == output.height,
              let fps = source.fps, let outputFPS = output.fps, abs(fps - outputFPS) < 0.001,
              let format = source.pixelFormat, format == output.pixelFormat,
              ["yuv420p", "yuv420p10le"].contains(format) else {
            metrics.warnings.append("Quality skipped: requires matching SDR 4:2:0 video, dimensions, pixel format and FPS.")
            return
        }
        let filters = [
            "[0:\(encoded.id)]settb=AVTB,setpts=PTS-STARTPTS,split[outputTime][out]",
            "[1:\(original.id)]settb=AVTB,setpts=PTS-STARTPTS,split[sourceTime][src]",
            "[src]setpts=N,split=3[r1][r2][r3]", "[out]setpts=N[distorted]",
            "[distorted][r1]ssim=shortest=1[s]", "[s][r2]psnr=shortest=1[p]",
            "[p][r3]libvmaf=shortest=1[v]"
        ]
        var args = ["-hide_banner", "-nostdin", "-nostats", "-xerror",
                    "-protocol_whitelist", "file", "-i", output.url.path]
        if let interval {
            args += ["-ss", String(interval.lowerBound), "-t", String(interval.upperBound - interval.lowerBound)]
        }
        args += ["-protocol_whitelist", "file", "-i", source.url.path,
                    "-filter_complex", filters.joined(separator: ";"),
                    "-map", "[outputTime]", "-map", "[sourceTime]", "-map", "[v]",
                    "-fps_mode", "passthrough", "-enc_time_base", "filter",
                    "-stats_mux_pre:0", "pipe:1", "-stats_mux_pre:1", "pipe:1",
                    "-stats_mux_pre_fmt", "{sidx} {n} {pts}", "-f", "null", "-"]
        var alignment = FrameAlignment()
        do {
            let log = try invoke("ffmpeg", args, captureLog: true) { alignment.consume($0) }
            guard alignment.aligned else {
                metrics.warnings.append("Quality skipped: frame counts or timestamps did not align.")
                return
            }
            let lines = String(decoding: log, as: UTF8.self).components(separatedBy: "\n")
            func score(_ filter: String, _ label: String) -> Double? {
                guard let line = lines.last(where: { $0.hasPrefix("[Parsed_\(filter)_") && $0.contains(label) }),
                      let token = line.components(separatedBy: label).last?.split(separator: " ").first else { return nil }
                return Double(token)
            }
            guard let vmaf = score("libvmaf", "VMAF score:"), vmaf.isFinite,
                  let ssim = score("ssim", "All:"), ssim.isFinite,
                  let psnr = score("psnr", "average:"), psnr.isFinite || psnr == .infinity else {
                metrics.warnings.append("Quality unavailable: incomplete FFmpeg scores.")
                return
            }
            metrics.vmaf = vmaf
            metrics.ssim = ssim
            metrics.psnr = psnr.isFinite ? psnr : nil
            metrics.psnrInfinite = psnr == .infinity
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            metrics.warnings.append("Quality unavailable: FFmpeg could not compare these streams.")
        }
    }
}
