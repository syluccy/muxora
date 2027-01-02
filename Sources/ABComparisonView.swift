import AppKit
import AVFoundation
import ImageIO

@MainActor
final class ABComparisonViewer: NSWindowController, NSWindowDelegate {
    private static var current: ABComparisonViewer?

    static func open(original: ComparisonResult, candidate: ComparisonResult, sceneIndex: Int) {
        current?.close()
        let viewer = ABComparisonViewer(original: original, candidate: candidate, sceneIndex: sceneIndex)
        current = viewer
        viewer.showWindow(nil)
        viewer.window?.makeKeyAndOrderFront(nil)
        viewer.window?.toggleFullScreen(nil)
    }

    private let canvas = ABComparisonCanvas()
    private let status = NSTextField(labelWithString: "")
    private let playButton = NSButton(title: "Play", target: nil, action: nil)
    private let stillButton = NSButton(checkboxWithTitle: "Stills", target: nil, action: nil)
    private let pixelButton = NSButton(checkboxWithTitle: "1:1 pixels", target: nil, action: nil)
    private let sideControl: NSSegmentedControl
    private var folder: URL?
    private var players: [AVPlayer] = []
    private var playerLayers: [AVPlayerLayer] = []
    private var playbackObservers: [NSObjectProtocol] = []
    private var readinessObservers: [NSKeyValueObservation] = []
    private var loopEnd = CMTime.zero
    private var preparing: Task<Void, Never>?
    private var readinessTimeout: Task<Void, Never>?
    private var transport: Task<Void, Never>?
    private var playing = false
    private var videoReady = false
    private var proxySides = ""

    private init(original: ComparisonResult, candidate: ComparisonResult, sceneIndex: Int) {
        sideControl = NSSegmentedControl(labels: ["A · Original", "B · \(candidate.title)"],
                                         trackingMode: .selectOne, target: nil, action: nil)
        let window = ABComparisonWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
        )
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.title = "A/B Comparison · Scene \(sceneIndex + 1)"
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.delegate = self
        window.center()
        window.onKey = { [weak self] key in self?.handle(key) ?? false }

        sideControl.selectedSegment = 0
        sideControl.target = self
        sideControl.action = #selector(selectSide)
        playButton.target = self
        playButton.action = #selector(togglePlayback)
        playButton.isEnabled = false
        stillButton.target = self
        stillButton.action = #selector(toggleStills)
        stillButton.isEnabled = false
        pixelButton.target = self
        pixelButton.action = #selector(togglePixels)
        let exit = NSButton(title: "Close", target: self, action: #selector(closeViewer))
        let toolbar = NSStackView(views: [sideControl, playButton, stillButton, pixelButton, status, exit])
        toolbar.orientation = .horizontal
        toolbar.spacing = 12
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let content = NSView()
        window.contentView = content
        for view in [canvas, toolbar] {
            content.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            toolbar.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            toolbar.heightAnchor.constraint(equalToConstant: 28),
            canvas.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 10),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        let results = [original, candidate]
        proxySides = zip(["A", "B"], results).compactMap { side, result in
            result.previewProxyScenes.contains(sceneIndex) ? side : nil
        }.joined(separator: " and ")
        canvas.setStills(results.map { result in
            guard let url = result.frames.first(where: { $0.sceneIndex == sceneIndex })?.url,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        })
        let clips = results.compactMap { $0.previewClips[sceneIndex] }
        guard clips.count == 2, let retained = retainClips(clips) else {
            useStills("Video unavailable")
            return
        }
        status.stringValue = "Loading synchronized video…"
        readinessTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { self?.useStills("Video preview timed out") }
        }
        preparing = Task { [weak self] in
            do {
                var sizes = [CGSize]()
                var durations = [CMTime]()
                let assets = retained.map { AVURLAsset(url: $0) }
                for asset in assets {
                    let tracks = try await asset.loadTracks(withMediaType: .video)
                    guard let track = tracks.first else {
                        self?.useStills("Video track unavailable")
                        return
                    }
                    let size = try await track.load(.naturalSize)
                    let transform = try await track.load(.preferredTransform)
                    let bounds = CGRect(origin: .zero, size: size).applying(transform).standardized
                    let duration = try await asset.load(.duration)
                    guard duration.seconds.isFinite, duration.seconds > 0,
                          bounds.width.isFinite, bounds.height.isFinite,
                          bounds.width > 0, bounds.height > 0 else {
                        self?.useStills("Invalid video preview")
                        return
                    }
                    sizes.append(bounds.size)
                    durations.append(duration)
                }
                guard !Task.isCancelled,
                      let shortest = durations.indices.min(by: { durations[$0] < durations[$1] }) else { return }
                self?.install(assets, sizes: sizes, end: durations[shortest], shortest: shortest)
            } catch {
                if !Task.isCancelled { self?.useStills("Video could not be loaded") }
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    private func retainClips(_ clips: [URL]) -> [URL]? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Muxora-ab-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            folder = directory
            return try clips.enumerated().map { index, source in
                let copy = directory.appendingPathComponent("\(index).\(source.pathExtension)")
                do {
                    try FileManager.default.linkItem(at: source, to: copy)
                } catch {
                    try FileManager.default.copyItem(at: source, to: copy)
                }
                return copy
            }
        } catch {
            removeRetainedClips()
            return nil
        }
    }

    private func install(_ assets: [AVURLAsset], sizes: [CGSize], end: CMTime, shortest: Int) {
        loopEnd = end
        let items = assets.map { AVPlayerItem(asset: $0) }
        players = items.map { item in
            item.forwardPlaybackEndTime = end
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            player.automaticallyWaitsToMinimizeStalling = false
            player.actionAtItemEnd = .pause
            return player
        }
        playbackObservers.append(NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: items[shortest], queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.playing else { return }
                self.resume(at: .zero)
            }
        })
        playerLayers = players.map { player in
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resize
            return layer
        }
        canvas.stageVideo(playerLayers, sizes: sizes)
        for item in items {
            for name in [AVPlayerItem.failedToPlayToEndTimeNotification, AVPlayerItem.playbackStalledNotification] {
                let observer = NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) {
                    [weak self] note in
                    let reason = note.name == AVPlayerItem.failedToPlayToEndTimeNotification
                        ? "Video playback failed" : "Video playback stalled"
                    MainActor.assumeIsolated { self?.useStills(reason) }
                }
                playbackObservers.append(observer)
            }
            readinessObservers.append(item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.checkReadiness() }
            })
        }
        for layer in playerLayers {
            readinessObservers.append(layer.observe(\.isReadyForDisplay, options: [.initial, .new]) {
                [weak self] _, _ in
                Task { @MainActor in self?.checkReadiness() }
            })
        }
    }

    private func checkReadiness() {
        guard players.count == 2 else { return }
        if players.contains(where: { $0.currentItem?.status == .failed }) {
            useStills("Video could not be decoded")
            return
        }
        guard !videoReady, players.allSatisfy({ $0.currentItem?.status == .readyToPlay }),
              playerLayers.allSatisfy(\.isReadyForDisplay) else { return }
        readinessTimeout?.cancel()
        readinessTimeout = nil
        videoReady = true
        stillButton.isEnabled = canvas.hasMatchedStills
        canvas.showVideo(true)
        playButton.isEnabled = true
        showPlaybackStatus()
        playing = true
        resume(at: .zero)
    }

    private func resume(at time: CMTime) {
        transport?.cancel()
        for player in players { player.pause() }
        let pair = players
        transport = Task { [weak self] in
            async let first = pair[0].seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            async let second = pair[1].seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            let (firstReady, secondReady) = await (first, second)
            guard !Task.isCancelled, let self, self.playing else { return }
            guard firstReady, secondReady else {
                self.useStills("Video could not be synchronized")
                return
            }
            let start = CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()), CMTime(value: 50, timescale: 1000))
            for player in pair {
                player.setRate(1, time: time, atHostTime: start)
            }
            self.playButton.title = "Pause"
        }
    }

    private func useStills(_ reason: String) {
        stopVideo()
        removeRetainedClips()
        let fallback = canvas.hasMatchedStills ? "Matched still frames" : "Some still frames unavailable"
        status.stringValue = "\(reason) · \(fallback)"
    }

    private func stopVideo() {
        playing = false
        videoReady = false
        preparing?.cancel()
        preparing = nil
        readinessTimeout?.cancel()
        readinessTimeout = nil
        transport?.cancel()
        transport = nil
        readinessObservers.removeAll()
        for observer in playbackObservers { NotificationCenter.default.removeObserver(observer) }
        playbackObservers.removeAll()
        canvas.clearVideo()
        for player in players {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        playerLayers.removeAll()
        players.removeAll()
        playButton.title = "Play"
        playButton.isEnabled = false
        stillButton.isEnabled = false
        stillButton.state = .on
    }

    private func removeRetainedClips() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    @objc private func selectSide() { canvas.selected = sideControl.selectedSegment }
    @objc private func togglePixels() { canvas.actualPixels = pixelButton.state == .on }
    @objc private func closeViewer() { close() }
    @objc private func toggleStills() {
        if stillButton.state == .on {
            if playing { togglePlayback() }
            canvas.showVideo(false)
            playButton.isEnabled = false
            status.stringValue = "Matched still frames"
        } else {
            canvas.showVideo(true)
            playButton.isEnabled = true
            showPlaybackStatus()
        }
    }

    private func showPlaybackStatus() {
        let source = proxySides.isEmpty ? "" : " · Playback proxy: \(proxySides)"
        status.stringValue = "Muted loop\(source) · A/B to switch · Space to play or pause"
    }

    @objc private func togglePlayback() {
        guard playButton.isEnabled else { return }
        playing.toggle()
        if playing {
            let position = players[0].currentTime()
            resume(at: position >= loopEnd ? .zero : position)
        } else {
            transport?.cancel()
            for player in players { player.pause() }
            playButton.title = "Play"
        }
    }

    private func handle(_ key: String) -> Bool {
        switch key {
        case "a", "1": sideControl.selectedSegment = 0; selectSide()
        case "b", "2": sideControl.selectedSegment = 1; selectSide()
        case " ": togglePlayback()
        case "p": pixelButton.state = canvas.actualPixels ? .off : .on; togglePixels()
        case "s":
            if stillButton.isEnabled {
                stillButton.state = stillButton.state == .on ? .off : .on
                toggleStills()
            }
        case "\u{1b}": close()
        default: return false
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        stopVideo()
        removeRetainedClips()
        if Self.current === self { Self.current = nil }
    }
}

private final class ABComparisonWindow: NSWindow {
    var onKey: ((String) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let key = event.charactersIgnoringModifiers?.lowercased(), onKey?(key) == true { return }
        super.sendEvent(event)
    }
}

private final class ABComparisonCanvas: NSView {
    var selected = 0 { didSet { needsLayout = true } }
    var actualPixels = false { didSet { needsLayout = true } }
    private let positions = [CALayer(), CALayer()]
    private let stillLayers = [CALayer(), CALayer()]
    private var videoLayers = [AVPlayerLayer]()
    private var stillSizes = [CGSize](repeating: .zero, count: 2)
    private var videoSizes = [CGSize]()
    private var showingVideo = false
    private var pan = CGPoint.zero
    private let missing = CATextLayer()
    var hasMatchedStills: Bool { stillSizes.allSatisfy { $0 != .zero } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        missing.alignmentMode = .center
        missing.foregroundColor = NSColor.white.cgColor
        missing.string = "Frame unavailable"
        missing.fontSize = 15
        for index in positions.indices {
            let position = positions[index]
            position.backgroundColor = NSColor.black.cgColor
            let still = stillLayers[index]
            still.contentsGravity = .resize
            still.magnificationFilter = .nearest
            still.minificationFilter = .linear
            position.addSublayer(still)
            layer?.addSublayer(position)
        }
        layer?.addSublayer(missing)
    }

    required init?(coder: NSCoder) { nil }

    func setStills(_ images: [CGImage?]) {
        for (index, image) in images.enumerated() {
            guard let image else { continue }
            stillLayers[index].contents = image
            stillSizes[index] = CGSize(width: image.width, height: image.height)
        }
        needsLayout = true
    }

    func stageVideo(_ layers: [AVPlayerLayer], sizes: [CGSize]) {
        videoLayers = layers
        videoSizes = sizes
        for index in layers.indices {
            positions[index].insertSublayer(layers[index], below: stillLayers[index])
        }
        needsLayout = true
    }

    func showVideo(_ visible: Bool) {
        showingVideo = visible
        needsLayout = true
    }

    func clearVideo() {
        showingVideo = false
        videoLayers.forEach { $0.removeFromSuperlayer() }
        videoLayers.removeAll()
        videoSizes.removeAll()
        needsLayout = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for index in positions.indices {
            positions[index].frame = bounds
            positions[index].zPosition = index == selected ? 1 : 0
            stillLayers[index].frame = mediaFrame(stillSizes[index], scale: scale)
            stillLayers[index].isHidden = showingVideo
            if videoLayers.indices.contains(index) {
                videoLayers[index].frame = mediaFrame(videoSizes[index], scale: scale)
            }
        }
        missing.contentsScale = scale
        missing.frame = CGRect(x: 0, y: bounds.midY - 12, width: bounds.width, height: 24)
        missing.zPosition = 2
        missing.isHidden = showingVideo || stillSizes[selected] != .zero
        CATransaction.commit()
    }

    private func mediaFrame(_ size: CGSize, scale: CGFloat) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let factor = actualPixels ? 1 / scale : min(bounds.width / size.width, bounds.height / size.height)
        let width = size.width * factor
        let height = size.height * factor
        let excessX = max(width - bounds.width, 0) / 2
        let excessY = max(height - bounds.height, 0) / 2
        let x = (bounds.width - width) / 2 + min(excessX, max(-excessX, pan.x))
        let y = (bounds.height - height) / 2 + min(excessY, max(-excessY, pan.y))
        return CGRect(x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale,
                      width: width, height: height)
    }

    private func move(x: CGFloat, y: CGFloat) {
        guard actualPixels else { return }
        let scale = window?.backingScaleFactor ?? 1
        let sizes = showingVideo ? videoSizes : stillSizes
        let maxX = max(0, (sizes.map(\.width).max() ?? 0) / scale - bounds.width) / 2
        let maxY = max(0, (sizes.map(\.height).max() ?? 0) / scale - bounds.height) / 2
        pan.x = min(maxX, max(-maxX, pan.x + x))
        pan.y = min(maxY, max(-maxY, pan.y + y))
        needsLayout = true
    }

    override func mouseDragged(with event: NSEvent) { move(x: event.deltaX, y: -event.deltaY) }

    override func scrollWheel(with event: NSEvent) {
        move(x: event.scrollingDeltaX, y: -event.scrollingDeltaY)
    }
}
