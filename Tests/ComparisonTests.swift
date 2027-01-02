import CoreGraphics
import Foundation
import ImageIO

private func isRedFrame(_ url: URL) -> Bool {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        check(false, "read comparison frame at \(url.path)")
        return false
    }
    return isRedFrame(image)
}

private func isRedFrame(_ image: CGImage) -> Bool {
    guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let data = context.data else {
        check(false, "create frame inspection context")
        return false
    }
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let rgb = data.assumingMemoryBound(to: UInt8.self)
    check(max(rgb[0], rgb[2]) > 160 && min(rgb[0], rgb[2]) < 80, "expected red or blue fixture frame")
    return rgb[0] > rgb[2]
}

func testComparison(root: URL, hardwareAvailable: Bool) throws {
    func candidate(_ bytes: Int64, _ scores: [Double]) -> ComparisonResult {
        var row = ComparisonResult(title: "Candidate", settings: Settings())
        row.estimatedBytes = bytes
        row.sceneScores = scores
        return row
    }
    var failed = candidate(10, [99, 99])
    failed.qualityError = "Measurement failed"
    var broken = candidate(20, [99, 99])
    broken.error = "Encoding failed"
    let excluded = [failed, broken, candidate(30, []), candidate(40, [89, 99]), candidate(100, [99, 99])]
    check(ComparisonResult.best(Array(excluded.prefix(3)), target: 90, baseline: 100) == nil,
          "reject failed and missing measurements")
    check(ComparisonResult.best(excluded, target: 90, baseline: 100)?.recommended == false,
          "no recommendation without savings")
    check(ComparisonResult.best([excluded[3]], target: 90, baseline: 100)?.recommended == false,
          "one weak scene prevents recommendation")
    let options = excluded + [candidate(80, [99, 99]), candidate(70, [90, 95])]
    let winner = ComparisonResult.best(options, target: 90, baseline: 100)
    check(winner?.estimatedBytes == 70 && winner?.recommended == true,
          "choose smallest qualifying estimate including exact target")
    let clipped = try ComparisonScene.select(duration: 8, count: 3, seconds: 30, manualStart: 6)
    check(clipped.map(\.interval) == [6..<8], "clip manual interval at end of file")
    let tiny = try ComparisonScene.select(duration: 0.25, count: 3, seconds: 30, manualStart: nil)
    check(tiny.map(\.interval) == [0..<0.25], "short source produces one bounded scene")
    let engine = Engine()
    let input = root.appendingPathComponent("comparison.mkv")
    let media = try engine.probe(input)
    let original = try Data(contentsOf: input)
    let scratch = root.appendingPathComponent("comparison-scratch")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
    var settings = Settings()
    settings.preset = "ultrafast"
    let bundled = FileManager.default.fileExists(atPath: root.appendingPathComponent("Test.app").path)
    let results = try engine.compare(media, settings: settings, sceneCount: 2, secondsPerScene: 1,
                                     scratch: scratch, qualityTarget: bundled ? 90 : nil) { progress, _ in
        check((0...1).contains(progress), "comparison progress range")
    }
    guard let reference = results.first(where: { $0.settings.video == "Copy" }) else {
        check(false, "original reference present")
        return
    }
    check(reference.error == nil && Set(reference.frames.map(\.sceneIndex)).count == 2, "two original scenes")
    check(Set(reference.frames.map { isRedFrame($0.url) }).count == 2, "sample both source scenes")
    check(reference.previewProxyScenes == [0, 1], "original previews are marked as proxies")
    check(results.contains { $0.settings.video == "x265" }, "x265 comparison present")
    check(results.contains { $0.settings.video == "Apple HEVC" }, "Apple HEVC comparison present")
    let helpers = bundled ? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers") :
        URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true)
    for row in results {
        if row.settings.video == "Apple HEVC", !hardwareAvailable, let error = row.error {
            check(!error.isEmpty && row.estimatedBytes == nil, "unavailable hardware has explicit failure")
            if bundled {
                check(reference.searchHasIncompleteScores && !reference.hiddenCandidateFailures.isEmpty,
                      "failed hardware profiles are visible in search diagnostics")
            }
            print("SKIP: hardware encode unavailable: \(error)")
            continue
        }
        check(row.error == nil, "\(row.title): \(row.error ?? "")")
        check(row.frames.map(\.timestamp) == reference.frames.map(\.timestamp), "synchronized frame positions")
        for frame in row.frames {
            check(frame.url.standardizedFileURL.path.hasPrefix(scratch.standardizedFileURL.path + "/"),
                  "comparison artifacts stay inside scratch")
            check(isRedFrame(frame.url) == (frame.timestamp < 4), "sample matches source timeline")
        }
        check(Set(row.previewClips.keys) == [0, 1], "playback available for both scenes of \(row.title)")
        for (scene, clip) in row.previewClips {
            check(clip.pathExtension == "mp4" && clip.path.hasPrefix(scratch.path + "/"),
                  "playback MP4 stays inside scratch")
            let preview = try engine.probe(clip)
            check(preview.tracks.count == 1 && preview.tracks.first?.kind == "Video" &&
                  ["h264", "hevc"].contains(preview.tracks.first?.codec ?? ""),
                  "silent preview contains compatible video")
            check(abs(preview.duration - 1) < 0.1, "preview duration matches sample duration")
            let image = root.appendingPathComponent(UUID().uuidString + ".png")
            defer { try? FileManager.default.removeItem(at: image) }
            let decode = Process()
            decode.executableURL = helpers.appendingPathComponent("ffmpeg")
            decode.arguments = ["-v", "error", "-nostdin", "-i", clip.path, "-frames:v", "1", image.path]
            try decode.run()
            decode.waitUntilExit()
            check(decode.terminationStatus == 0 && isRedFrame(image) == (scene == 0),
                  "playback starts with the selected scene")
        }
        if row.settings.video != "Copy" {
            if bundled {
                check(row.qualityError == nil && row.sceneScores.count == 2 &&
                      row.sceneScores.allSatisfy { $0.isFinite && $0 > 0 },
                      "bundled VMAF measures both scenes: \(row.qualityError ?? "")")
            }
            check((row.estimatedBytes ?? 0) > 0 && (row.estimatedSeconds ?? 0) > 0, "sample estimates")
            check(row.bytesRange?.contains(row.estimatedBytes ?? 0) == true, "size estimate within range")
            check(row.secondsRange?.contains(row.estimatedSeconds ?? 0) == true, "time estimate within range")
        }
    }
    if let artifacts = FileManager.default.enumerator(at: scratch, includingPropertiesForKeys: nil) {
        let files = artifacts.compactMap { $0 as? URL }.filter { !$0.pathExtension.isEmpty }
        let retained = Set(results.flatMap { $0.frames.map(\.url) + Array($0.previewClips.values) })
        check(Set(files.map(\.path)) == Set(retained.map(\.path)), "no temporary or rejected artifacts retained")
    }
    let shortScratch = root.appendingPathComponent("short-scratch")
    try FileManager.default.createDirectory(at: shortScratch, withIntermediateDirectories: false)
    let short = try engine.compare(media, settings: settings, sceneCount: 1, secondsPerScene: 30,
                                   manualStart: 6, scratch: shortScratch) { _, _ in }
    check(short.contains { $0.settings.video == "x265" && $0.error == nil && !$0.frames.isEmpty },
          "manual sample longer than remaining media")
    let stopped = Engine()
    stopped.cancel()
    do {
        _ = try stopped.compare(media, settings: settings, sceneCount: 1, secondsPerScene: 1,
                                scratch: root.appendingPathComponent("cancel-scratch")) { _, _ in }
        check(false, "cancelled comparison completed")
    } catch is CancellationError {}
    check(try Data(contentsOf: input) == original, "comparison preserves source")
    print("PASS: encoding comparison")
}
