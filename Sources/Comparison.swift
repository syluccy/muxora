import Foundation

struct ComparisonFrame {
    let sceneIndex: Int
    let timestamp: Double
    let url: URL
}

struct ComparisonResult {
    let title: String
    let settings: Settings
    var error: String?
    var estimatedBytes: Int64?
    var bytesRange: ClosedRange<Int64>?
    var estimatedSeconds: Double?
    var secondsRange: ClosedRange<Double>?
    var frames = [ComparisonFrame]()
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
