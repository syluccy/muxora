import Foundation

struct ComparisonFrame {
    let sceneIndex: Int
    let timestamp: Double
    let url: URL
}

struct ComparisonResult {
    let title: String
    var settings: Settings
    var error: String?
    var estimatedBytes: Int64?
    var bytesRange: ClosedRange<Int64>?
    var estimatedSeconds: Double?
    var secondsRange: ClosedRange<Double>?
    var frames = [ComparisonFrame]()
    var sceneScores: [Double] = []
    var qualityError: String?
    var recommended: Bool = false
    var previewClips: [Int: URL] = [:]
    var previewProxyScenes: Set<Int> = []
    var searchHasIncompleteScores = false
    var hiddenCandidateFailures: [String] = []

    static func best(_ candidates: [ComparisonResult], target: Double, baseline: Int64) -> ComparisonResult? {
        guard let index = bestIndex(in: candidates, among: Array(candidates.indices), target: target) else {
            return nil
        }
        var winner = candidates[index]
        winner.recommended = winner.sceneScores.allSatisfy { $0 >= target } &&
            (winner.estimatedBytes ?? .max) < baseline
        return winner
    }

    static func bestIndex(in candidates: [ComparisonResult], among indices: [Int], target: Double) -> Int? {
        let scored = indices.filter { index in
            let candidate = candidates[index]
            return candidate.error == nil && candidate.qualityError == nil &&
                (candidate.estimatedBytes ?? 0) > 0 && !candidate.sceneScores.isEmpty &&
                candidate.sceneScores.allSatisfy { $0.isFinite }
        }
        let passing = scored.filter { (candidates[$0].sceneScores.min() ?? -.infinity) >= target }
        return passing.min { (candidates[$0].estimatedBytes ?? .max) < (candidates[$1].estimatedBytes ?? .max) }
            ?? scored.max { (candidates[$0].sceneScores.min() ?? 0) < (candidates[$1].sceneScores.min() ?? 0) }
    }
}

struct ComparisonScene {
    let interval: Range<Double>

    static func select(duration: Double, count: Int, seconds: Int, manualStart: Double?) throws -> [Self] {
        guard duration.isFinite, duration > 0, (1...12).contains(count), (1...600).contains(seconds),
              manualStart.map({ $0.isFinite && $0 >= 0 && $0 < duration }) ?? true else {
            throw NSError(domain: "Muxora.Comparison", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid comparison interval."])
        }
        if let start = manualStart {
            return [Self(interval: start..<min(duration, start + Double(seconds)))]
        }
        let number = min(count, max(1, Int(min(Double(count), duration / Double(seconds)))))
        let stride = duration / Double(number)
        let length = min(Double(seconds), stride)
        return (0..<number).map { index in
            let start = Double(index) * stride + (stride - length) / 2
            return Self(interval: start..<min(duration, start + length))
        }
    }
}
