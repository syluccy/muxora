import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let input = root.appendingPathComponent("Test H.264.mkv")
let engine = Engine()
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); exit(1) }
}
func execute(_ media: Media, _ settings: Settings, test: Bool = false) throws -> Media {
    var final = 0.0
    let output = try engine.run(media, settings: settings, source: root, destination: nil, test: test) { percent, _ in
        check((0...1).contains(percent), "progress range")
        final = percent
    }
    check(final == 1, "progress completion")
    return try engine.probe(output)
}

do {
    let original = try Data(contentsOf: input)
    let media = try engine.probe(input)
    check(media.tracks.count == 4 && media.chapters == 1, "input streams")
    var settings = Settings()
    func plan() -> Plan { engine.plan(media, settings: settings, source: root, destination: nil, test: false) }
    settings.rules = [Rule(action: "Remove")]
    check(plan().blocked, "ambiguous removal")
    settings.rules = [Rule(language: "fra", action: "Remove")]
    check(!plan().warnings.isEmpty, "missing track warning")
    settings.rules = []
    settings.subfolder = "../escape"
    check(plan().blocked, "unsafe subfolder")
    settings = Settings()
    settings.preset = "ultrafast"
    let encoded = try execute(media, settings)
    check(encoded.url.lastPathComponent == "Test x265.mkv", "automatic naming")
    check(encoded.tracks[0].codec == "hevc" && encoded.tracks[1].title == "Opus 2.0", "default codecs and title")
    check(encoded.tracks.last?.forced == true && encoded.chapters == 1, "flags and chapters")
    check(plan().skip, "collision skip")
    settings.collision = "Number"
    check(plan().output?.lastPathComponent == "Test x265 (2).mkv", "collision numbering")
    settings.audio = "Copy"
    let copyPlan = engine.plan(encoded, settings: settings, source: root, destination: nil, test: false)
    check(copyPlan.details.first?.contains("copy hevc") == true, "HEVC copy")
    settings.mode = "Remux"
    settings.rules = [Rule(language: "eng", action: "Add stereo", title: "{language} {codec} {channels}"),
                      Rule(language: "hun", action: "Remove"),
                      Rule(kind: "Subtitle", title: "English")]
    let remux = try execute(media, settings)
    check(remux.tracks.map(\.codec) == ["h264","aac","opus","subrip"], "remux mapping")
    check(remux.tracks.map(\.title).suffix(3) == ["Main","eng Opus 2.0","English"], "titles")
    let attachment = try engine.probe(root.appendingPathComponent("attachment.mkv"))
    var reorder = Settings()
    reorder.mode = "Remux"
    reorder.languages = "hun, eng"
    let reordered = try execute(attachment, reorder)
    check(reordered.tracks[1].language == "hun", "language priority")
    check(reordered.tracks.contains { $0.kind == "Attachment" }, "attachment preservation")
    reorder.languages = ""
    reorder.rules = [Rule(position: 1, action: "Convert to stereo", title: "Custom", outputCodec: "AAC"),
                     Rule(language: "eng", action: "Remove")]
    reorder.collision = "Number"
    let converted = try execute(media, reorder)
    check(converted.tracks[1].title == "Custom" && converted.tracks[1].channels == 2, "first rule and stereo")
    let paused = Engine()
    paused.pause(true)
    let finished = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        defer { finished.signal() }
        do {
            _ = try paused.probe(input)
            check(false, "paused operation completed")
        } catch is CancellationError {} catch { check(false, "unexpected stop error") }
    }
    check(finished.wait(timeout: .now() + 0.1) == .timedOut, "pause")
    paused.cancel()
    check(finished.wait(timeout: .now() + 3) == .success, "cancel paused job")
    settings = Settings()
    settings.testSeconds = 1
    settings.testStart = 1
    let clip = try execute(media, settings, test: true)
    check((0.8...1.3).contains(clip.duration), "test interval")
    check(try Data(contentsOf: input) == original, "source unchanged")
    settings.mode = "Quick Edit"
    settings.rules = [Rule(position: 1, title: "Updated")]
    if CommandLine.arguments[2] == "yes" {
        let edited = try execute(media, settings)
        check(edited.tracks[1].title == "Updated", "quick edit")
        check(try Data(contentsOf: input.appendingPathExtension("bak")) == original, "backup")
    } else { print("SKIP: mkvpropedit unavailable") }
    do {
        var stale = media
        stale.fingerprint = "stale"
        _ = try execute(stale, settings)
        check(false, "stale edit accepted")
    } catch { print("PASS: stale source rejected") }
    print("PASS: media engine")
} catch {
    print("FAIL: \(error.localizedDescription)")
    exit(1)
}

for (value, expected) in [(0.0, "0s"), (59, "59s"), (60, "1m 00s"), (62, "1m 02s"),
                          (3599, "59m 59s"), (3600, "1h 00m 00s"), (3784, "1h 03m 04s"),
                          (86399, "23h 59m 59s"), (86400, "1d 00h 00m 00s"), (93784, "1d 02h 03m 04s")] {
    check(EncodingProgress.eta(value) == expected, "ETA \(value)")
}
for value in [Double.nan, .infinity, .greatestFiniteMagnitude, -1] {
    check(EncodingProgress.eta(value) == nil, "invalid ETA")
}
var config = Settings()
config.testStart = 10
var parser = EncodingProgress(duration: 20, settings: config, test: true)
check(parser.consume("out_time_us=2000000") == nil, "wait for progress block")
_ = parser.consume("speed= 2x")
let first = parser.consume("progress=continue")
check(first?.fraction == 0.2 && first?.detail == "2x · ETA 4s", "sample duration and current speed")
for speed in ["N/A", "nanx", "infx", "0x", "-1x", "12", ""] {
    if !speed.isEmpty { _ = parser.consume("speed=" + speed) }
    _ = parser.consume("out_time_us=3000000")
    check(parser.consume("progress=continue")?.detail == "", "ignore stale or invalid speed")
}
_ = parser.consume("speed=3x")
_ = parser.consume("out_time_us=4000000")
check(parser.consume("progress=end")?.detail == "3x · ETA 2s", "final block")
let apple = ["-b:2", "6M"]
check(videoOptions("hevc_videotoolbox", index: 2, settings: config) == apple, "legacy Apple default")
for (load, threads, flags) in [("Light", 2, ["-power_efficient:2", "1"]), ("Medium", 4, []), ("High", 6, ["-prio_speed:2", "1"])] {
    config.cpuLoad = load
    config.appleLoad = load
    check(config.threads == threads && config.cpuLoad == load, "CPU load mapping")
    check(videoOptions("hevc_videotoolbox", index: 2, settings: config) == apple + flags, "Apple load options")
    let cpu = videoOptions("libx265", index: 2, settings: config)
    check(cpu.suffix(4) == ["-threads:2", String(threads), "-x265-params:2", "pools=\(threads):log-level=error"], "x265 load options")
    check(videoOptions("copy", index: 2, settings: config).isEmpty, "no options for copy")
}
config.threads = 5
check(config.cpuLoad == "Custom", "custom thread count")
print("PASS: ETA and encoder load")
