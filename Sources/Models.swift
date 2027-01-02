import Foundation

struct Settings: Codable, Equatable {
    var mode = "Encode"
    var video = "x265"
    var crf = 24
    var preset = "medium"
    var threads = 4
    var appleLoad: String?
    static let loadLevels = ["Light", "Medium", "High"]

    var cpuLoad: String {
        get {
            switch threads {
            case 2: return "Light"
            case 4: return "Medium"
            case 6: return "High"
            default: return "Custom"
            }
        }
        set {
            switch newValue {
            case "Light": threads = 2
            case "Medium": threads = 4
            case "High": threads = 6
            default: break
            }
        }
    }

    var hardwarePreference: String {
        get { appleLoad ?? "Medium" }
        set { appleLoad = newValue }
    }

    var videoMbps = 6
    var hevc = "Copy video"
    var resolution = "Original"
    var fps = "Original"
    var audio = "Opus"
    var channels = "Stereo"
    var bitrate = 128
    var vbr = true
    var compression = 10
    var normalize = false
    var audioTitle = "{codec} {channels}"
    var rules: [Rule] = []
    var chapters = true
    var metadata = true
    var clearStats = true
    var backup = true
    var recursive = true
    var extensions = "mkv mp4 avi mov webm m4v"
    var layout = "Encode subfolder"
    var subfolder = "encode"
    var naming = "Automatic"
    var template = "{name}.{encoder}"
    var collision = "Skip"
    var languages = ""
    var awake = true
    var displaySleep = false
    var sleepAfter = false
    var sleepDelay = 10
    var notify = true
    var testSeconds = 60
    var testStart = 0
    var reportsEnabled: Bool?
    var qualityEnabled: Bool?
    var appleSavingsPercent: Int?
    var appleKbps: Int?
    var autoExportFormat: String?
}

struct Rule: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind = "Audio"
    var language = ""
    var contains = ""
    var codec = ""
    var flag = "Any"
    var position = 0
    var action = "Rename"
    var title = ""
    var newLanguage = ""
    var defaultFlag = "Keep"
    var forcedFlag = "Keep"
    var priority = 0
    var outputCodec = "Profile"
    var bitrate = 0
}

struct Track: Codable, Equatable, Identifiable {
    var id = 0
    var kind = ""
    var codec = ""
    var language = ""
    var title = ""
    var channels = 0
    var isDefault = false
    var forced = false
    var dispositions: [String] = []
    var bitRate: Int?
    var stats: [String] = []
}

struct Media: Codable, Identifiable {
    var id: URL { url }
    var url: URL
    var duration: Double = 0
    var tracks: [Track] = []
    var hdr = ""
    var chapters = 0
    var fingerprint: String? = nil
    var sizeBytes: Int64?
    var bitRate: Int?
    var videoBitRate: Int?
    var width: Int?
    var height: Int?
    var fps: Double?
    var bitDepth: Int?
    var pixelFormat: String?
}

struct AppleRecommendation: Codable {
    var savingsPercent: Int
    var videoKbps: Int?
    var estimatedBytes: Int64?
    var explanation: String
    var suggestCopy = false
}

struct Plan: Codable {
    var appleRecommendation: AppleRecommendation?
    var effectiveAppleKbps: Int?
    var summary = ""
    var details: [String] = []
    var warnings: [String] = []
    var blocked = false
    var skip = false
    var output: URL?
}

struct Job: Codable, Identifiable {
    var id: URL { media.url }
    var media: Media
    var plan = Plan()
    var status = "Pending"
    var progress: Double = 0
    var detail = ""
    var output: URL?
    var root: URL
    var probeError: String?
    var finished: Date?
    var probeReported: Bool?
}

struct Session: Codable {
    var settings = Settings()
    var source: URL?
    var destination: URL?
    var inputs: [URL] = []
    var jobs: [Job] = []
    var history: [Job] = []
    var profiles: [String: Settings] = [:]
    var autoUpdate = false
    var reportFolder: URL?
}

extension Settings {
    func validatedProfile() throws -> Settings {
        func require(_ condition: Bool) throws {
            if !condition { throw CocoaError(.fileReadCorruptFile) }
        }
        let codecs = ["Copy", "Opus", "AAC", "AC3", "E-AC3", "FLAC"]
        try require(["Encode", "Remux", "Quick Edit"].contains(mode))
        try require(["x265", "Apple HEVC", "Copy"].contains(video))
        try require(["Copy video", "Skip file", "Re-encode"].contains(hevc))
        try require(["Original", "720p", "1080p", "2160p"].contains(resolution))
        try require(fps == "Original" || (1...240).contains(Double(fps) ?? 0))
        try require(Settings.loadLevels.contains(hardwarePreference))
        if let appleSavingsPercent { try require((1...90).contains(appleSavingsPercent)) }
        if let appleKbps { try require((50...100000).contains(appleKbps)) }
        if let autoExportFormat { try require(["HTML", "CSV", "JSON", "PDF"].contains(autoExportFormat)) }
        try require((0...51).contains(crf) && (1...256).contains(threads) && (1...500).contains(videoMbps))
        try require(codecs.contains(audio) && ["Stereo", "Original"].contains(channels))
        try require((1...1536).contains(bitrate) && (0...10).contains(compression))
        try require(["Encode subfolder", "Preserve structure", "Single folder"].contains(layout))
        try require(["Automatic", "Original", "Custom"].contains(naming) && ["Skip", "Number"].contains(collision))
        try require(!subfolder.isEmpty && ![".", ".."].contains(subfolder) && !subfolder.contains("/"))
        try require(!template.contains("/") && (1...86400).contains(testSeconds) && (0...864000).contains(testStart))
        try require((1...86400).contains(sleepDelay) && Set(rules.map(\.id)).count == rules.count)
        for rule in rules {
            try require(["Audio", "Subtitle"].contains(rule.kind) && ["Any", "Default", "Forced"].contains(rule.flag))
            try require(["Rename", "Keep", "Remove", "Convert to stereo", "Add stereo", "Copy"].contains(rule.action))
            try require((codecs + ["Profile"]).contains(rule.outputCodec))
            try require([rule.defaultFlag, rule.forcedFlag].allSatisfy { ["Keep", "On", "Off"].contains($0) })
            try require((0...1536).contains(rule.bitrate) && (0...65535).contains(rule.position) && (-65535...65535).contains(rule.priority))
        }
        var safe = self
        safe.sleepAfter = false
        safe.displaySleep = false
        safe.backup = true
        safe.autoExportFormat = nil
        return safe
    }
}

struct RunMetrics: Codable {
    var encoder: String?
    var speed: Double?
    var output: Media?
    var peakFPS: Double?
    var averageFPS: Double?
    var vmaf: Double?
    var ssim: Double?
    var psnr: Double?
    var psnrInfinite: Bool?
    var warnings: [String] = []
}

struct ReportItem: Codable, Identifiable {
    var id = UUID()
    var job: Job
    var metrics = RunMetrics()
    var elapsed: Double = 0
    var paused: Double = 0
    var encoder = "Copy"
    var test: Bool?
}

struct EncodingReport: Codable, Identifiable {
    var id = UUID()
    var started: Date
    var finished: Date
    var settings: Settings
    var test: Bool
    var items: [ReportItem]
    var cancelled = false
    var paused: Double = 0
}
