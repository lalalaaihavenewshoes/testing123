import AVFoundation
import Combine
import Foundation

@MainActor
final class PlayerViewModel: ObservableObject {
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var currentSubtitleText = ""
    @Published private(set) var videoSize: CGSize = .zero
    @Published private(set) var hasVideo = false
    @Published private(set) var isLoading = false
    @Published private(set) var title = "Demo (sample subtitles)"
    @Published private(set) var subtitleName = "Sample subtitles"
    @Published var errorMessage: String?

    /// Positive values show subtitles later, negative values earlier.
    @Published var subtitleOffset: TimeInterval = 0 { didSet { refreshSubtitle() } }
    @Published var fontScale: CGFloat = 0.055
    @Published var subtitlePosition = CGPoint(x: 0.5, y: 0.86)

    let player = AVPlayer()
    let renderer: VideoRenderer
    let pip: PiPController

    private var track = SubtitleTrack()
    private var usingSample = false
    private var isScrubbing = false
    private var loadTask: Task<Void, Never>?
    private var subtitleTask: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()
    private var itemSubscriptions = Set<AnyCancellable>()

    init() {
        renderer = VideoRenderer(player: player)
        pip = PiPController(displayLayer: renderer.displayLayer, player: player)

        renderer.subtitleProvider = { [weak self] in
            guard let self, self.pip.isActive else { return nil }
            return BurnedSubtitle(text: self.currentSubtitleText,
                                  fontScale: self.fontScale,
                                  position: self.subtitlePosition)
        }

        _ = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.hasVideo, !self.isScrubbing, time.isNumeric else { return }
                self.currentTime = time.seconds
                self.refreshSubtitle()
            }
        }

        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, self.hasVideo else { return }
                self.isPlaying = status != .paused
                self.pip.invalidatePlaybackState()
            }
            .store(in: &subscriptions)

        // Drives the timeline in demo mode, when no video is loaded.
        Timer.publish(every: 0.1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.advanceDemo() }
            .store(in: &subscriptions)

        loadSample()
    }

    // MARK: - Input

    /// One input bar: .srt/.vtt URLs load subtitles, anything else loads video.
    func open(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let url = URL(string: trimmed), ["srt", "vtt"].contains(url.pathExtension.lowercased()) {
            loadSubtitles(from: url)
        } else {
            loadVideo(trimmed)
        }
    }

    private func loadVideo(_ input: String) {
        loadTask?.cancel()
        errorMessage = nil
        isLoading = true
        loadTask = Task {
            do {
                let source = try await BiliResolver.resolve(input)
                try Task.checkCancellation()
                start(source)
            } catch {
                if Task.isCancelled { return }
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    private func start(_ source: VideoSource) {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
        } catch {
            errorMessage = "Audio session: \(error.localizedDescription)"
        }

        let asset = AVURLAsset(url: source.url,
                               options: [AVURLAssetHTTPUserAgentKey: BiliResolver.userAgent])
        let item = AVPlayerItem(asset: asset)
        observe(item)
        renderer.attach(to: item)

        // Sample cues do not belong to a real video; user-loaded ones are kept.
        if usingSample {
            track = SubtitleTrack()
            usingSample = false
            subtitleName = "No subtitles loaded"
        }

        hasVideo = true
        title = source.title
        currentTime = 0
        duration = 0
        videoSize = .zero
        refreshSubtitle()
        player.replaceCurrentItem(with: item)
        player.play()

        if let url = source.subtitlesURL { loadSubtitles(from: url) }
    }

    private func observe(_ item: AVPlayerItem) {
        itemSubscriptions.removeAll()

        item.publisher(for: \.duration)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in
                guard let self, time.isNumeric else { return }
                self.duration = time.seconds
                self.pip.invalidatePlaybackState()
            }
            .store(in: &itemSubscriptions)

        item.publisher(for: \.presentationSize)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] size in self?.videoSize = size }
            .store(in: &itemSubscriptions)

        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                guard status == .failed else { return }
                self?.errorMessage = item?.error?.localizedDescription ?? "Playback failed."
            }
            .store(in: &itemSubscriptions)
    }

    // MARK: - Subtitles

    func loadSample() {
        subtitleTask?.cancel()
        let cues = MockSubtitleLoader.load()
        track = SubtitleTrack(cues: cues)
        usingSample = true
        subtitleName = "Sample subtitles"
        if !hasVideo { duration = cues.map(\.endTime).max() ?? 0 }
        refreshSubtitle()
    }

    /// Works for local files (including file importer results) and remote URLs.
    func loadSubtitles(from url: URL) {
        subtitleTask?.cancel()
        errorMessage = nil
        subtitleTask = Task {
            do {
                let data: Data
                if url.isFileURL {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    data = try Data(contentsOf: url)
                } else {
                    let (body, response) = try await URLSession.shared.data(from: url)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw URLError(.badServerResponse)
                    }
                    data = body
                }
                try Task.checkCancellation()
                let cues = try SubtitleParser.parse(data: data)
                track = SubtitleTrack(cues: cues)
                usingSample = false
                subtitleName = url.lastPathComponent
                subtitleOffset = 0
                if !hasVideo { duration = cues.map(\.endTime).max() ?? 0 }
                refreshSubtitle()
            } catch {
                if Task.isCancelled { return }
                errorMessage = "Subtitles: \(error.localizedDescription)"
            }
        }
    }

    private func refreshSubtitle() {
        let text = track.text(at: currentTime - subtitleOffset)
        if text != currentSubtitleText { currentSubtitleText = text }
    }

    // MARK: - Transport

    func togglePlayback() {
        let atEnd = duration > 0 && currentTime >= duration - 0.2
        if !hasVideo {
            if atEnd { currentTime = 0 }
            isPlaying.toggle()
        } else if isPlaying {
            player.pause()
        } else {
            if atEnd { seek(to: 0) }
            player.play()
        }
    }

    func scrub(to time: TimeInterval) {
        currentTime = time
        refreshSubtitle()
    }

    func setScrubbing(_ scrubbing: Bool) {
        isScrubbing = scrubbing
        if !scrubbing { seek(to: currentTime) }
    }

    func seek(to time: TimeInterval) {
        currentTime = time
        refreshSubtitle()
        guard hasVideo else { return }
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func advanceDemo() {
        guard !hasVideo, isPlaying, !isScrubbing else { return }
        currentTime = min(currentTime + 0.1, duration)
        if currentTime >= duration { isPlaying = false }
        refreshSubtitle()
    }
}
