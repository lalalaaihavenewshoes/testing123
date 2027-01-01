@preconcurrency import AVFoundation
@preconcurrency import Speech
import SwiftUI
@preconcurrency import Translation

/// Microphone level, kept apart so that only the meter redraws ten times a second.
@MainActor
final class LevelMeter: ObservableObject {
    @Published var level: Float = -80
    private var last = Date.distantPast

    func report(_ value: Float) {
        guard Date().timeIntervalSince(last) > 0.1 else { return }
        last = Date()
        level = value
    }
}

@MainActor
final class CaptionCoordinator: ObservableObject {
    @Published var settings: AppSettings { didSet { settingsChanged(oldValue) } }
    @Published private(set) var isListening = false
    @Published private(set) var lines: [CaptionLine] = []
    @Published var notice: String? = nil
    @Published private(set) var history: [HistoryEntry]
    @Published private(set) var activeEngine = ""
    /// Used only before iOS 26, where a session must come from `.translationTask`.
    @Published private(set) var viewConfiguration: TranslationSession.Configuration? = nil

    let renderer: CaptionRenderer
    let pip: PiPController
    let meter = LevelMeter()
    let models = ModelStore()

    private let audio = AudioController()
    private let processor = AudioProcessor()
    private var provider: (any ASRProvider)?
    private var pipeline: CaptionPipeline?
    private var startTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var directTranslation: Task<Void, Never>?
    private var activated = false
    private var wantsListening = false
    private var generation = 0
    private let historySession = UUID().uuidString
    private var entryIDs: [String: UUID] = [:]

    private var seenText: [String: String] = [:]
    private var finished: Set<String> = []
    private var cleared: Set<String> = []
    private var finalJobs: [TranslationJob] = []
    private var partialJob: TranslationJob?
    private var lastPartialSent = Date.distantPast
    private var translatedFrom: [String: String] = [:]
    private var wasInPiP = false

    init() {
        settings = AppSettings.load()
        history = HistoryStore.load()
        let renderer = CaptionRenderer()
        self.renderer = renderer
        pip = PiPController(displayLayer: renderer.displayLayer)
    }

    // MARK: - Listening

    func activate() async {
        guard !activated else { return }
        activated = true
        processor.update(settings.tuning)
        renderer.onTick = { [weak self] in
            guard let self else { return }
            self.pip.refresh()
            if !self.pip.isPossible || self.pip.isActive != self.wasInPiP {
                self.wasInPiP = self.pip.isActive
                self.renderer.enqueue()
            }
        }
        renderer.start()
        redraw()
        configureTranslation()
        wantsListening = true
        scheduleStart()
    }

    func toggleListening() {
        if wantsListening {
            pause()
        } else {
            wantsListening = true
            scheduleStart()
        }
    }

    /// Restarts are debounced so that dragging a slider does not restart repeatedly.
    private func scheduleStart(delay: Duration = .zero) {
        startTask?.cancel()
        startTask = Task {
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { await startListening() }
        }
    }

    private func stopEngine() {
        generation += 1
        provider?.stop()
        provider = nil
        pipeline?.finish()
        pipeline = nil
    }

    private func startListening() async {
        stopEngine()
        let current = generation
        guard await AVAudioApplication.requestRecordPermission() else {
            fail("Allow Microphone access in Settings > BiliSubs.")
            return
        }
        let speechAllowed = await Self.requestSpeechAuthorization() == .authorized
        guard current == generation, wantsListening else { return }

        let pipeline = makePipeline()
        var kind = settings.engine
        var warning: String? = nil
        var provider = makeProvider(kind, pipeline: pipeline, warning: &warning)
        // SpeechAnalyzer and Whisper can take a while to load the first time.
        if warning == nil, kind != .legacy { notice = "Preparing \(kind.rawValue)…" }
        do {
            do {
                try await provider.start()
            } catch where kind != .legacy {
                warning = "\(error.localizedDescription) Using Apple Legacy instead."
                provider.stop()
                kind = .legacy
                provider = makeProvider(kind, pipeline: pipeline, warning: &warning)
                try await provider.start()
            }
            guard current == generation, wantsListening else {
                provider.stop()
                pipeline.finish()
                return
            }
            let processor = self.processor
            let meter = self.meter
            let engine = provider
            try audio.startMicrophone(settings.session) { buffer in
                let processed = processor.process(buffer)
                engine.append(processed.buffer)
                let level = processed.level
                DispatchQueue.main.async { MainActor.assumeIsolated { meter.report(level) } }
            }
            self.provider = provider
            self.pipeline = pipeline
            activeEngine = kind.rawValue
            isListening = true
            notice = warning
        } catch {
            provider.stop()
            pipeline.finish()
            guard current == generation else { return }
            fail(speechAllowed ? error.localizedDescription : "Allow Speech Recognition in Settings > BiliSubs.")
        }
    }

    private func fail(_ message: String) {
        notice = message
        isListening = false
        wantsListening = false
    }

    private func makePipeline() -> CaptionPipeline {
        let pipelineID = UUID().uuidString
        let source = SpeechLanguage.translationID(for: settings.sourceID)
        let target = settings.targetID
        let owner = self
        return CaptionPipeline(
            config: settings.segmentation,
            onSegment: { segment in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        owner.ingest(TranslationJob(key: "\(pipelineID)#\(segment.id)", segment: segment,
                                                    source: source, target: target))
                    }
                }
            },
            onError: { message in
                DispatchQueue.main.async { MainActor.assumeIsolated { owner.report(message) } }
            })
    }

    private func makeProvider(_ kind: EngineKind, pipeline: CaptionPipeline,
                              warning: inout String?) -> any ASRProvider {
        let handler: @Sendable (ASREvent) -> Void = { pipeline.handle($0) }
        switch kind {
        case .legacy:
            break
        case .analyzer:
            if #available(iOS 26.0, *) {
                return SpeechAnalyzerProvider(localeID: settings.sourceID, handler: handler)
            }
            warning = "SpeechAnalyzer needs iPadOS 26. Using Apple Legacy instead."
        case .whisper:
            #if canImport(whisper)
            if let url = ModelStore.url(for: settings.whisperModel) {
                return WhisperProvider(modelURL: url, localeID: settings.sourceID, handler: handler)
            }
            warning = "Download the Whisper model first. Using Apple Legacy instead."
            #else
            warning = "This build has no Whisper support. Using Apple Legacy instead."
            #endif
        }
        return AppleLegacyProvider(localeID: settings.sourceID,
                                   restartInterval: settings.restartInterval, handler: handler)
    }

    private func pause() {
        wantsListening = false
        startTask?.cancel()
        audio.stop()
        stopEngine()
        isListening = false
        meter.level = -80
        do { try audio.startKeepAlive() } catch { notice = error.localizedDescription }
    }

    /// Restarts the microphone after an interruption or audio route change.
    func recover() {
        if isListening, !audio.isRunning { scheduleStart() }
    }

    func clearScreen() {
        cleared.formUnion(lines.map(\.id))
        lines = []
        redraw()
        if wantsListening { scheduleStart() }
    }

    nonisolated private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    // MARK: - Incoming speech

    private func ingest(_ job: TranslationJob) {
        let segment = job.segment
        guard !finished.contains(job.key) else { return }
        if !segment.isFinal, seenText[job.key] == segment.text { return }
        seenText[job.key] = segment.text
        if segment.isFinal {
            finished.insert(job.key)
            seenText[job.key] = nil
        }

        let sameLanguage = job.source == job.target
        if !cleared.contains(job.key) {
            if let index = lines.lastIndex(where: { $0.id == job.key }) {
                lines[index].original = segment.text
                lines[index].end = segment.end
                if sameLanguage { lines[index].translation = segment.text }
            } else {
                lines.append(CaptionLine(id: job.key, original: segment.text,
                                         translation: sameLanguage ? segment.text : "",
                                         start: segment.start, end: segment.end))
                if lines.count > 300 { lines.removeFirst(lines.count - 300) }
            }
        }
        // Saved at once, so a line is never lost while its translation is pending.
        record(job, translated: nil)

        // A line from before a language change cannot use the new session.
        let outdated = job.source != SpeechLanguage.translationID(for: settings.sourceID)
            || job.target != settings.targetID
        if segment.isFinal, partialJob?.key == job.key { partialJob = nil }
        if !sameLanguage && !outdated {
            if !segment.isFinal {
                partialJob = job
            } else if translatedFrom[job.key] != segment.text {
                finalJobs.append(job)
            }
        }
        redraw()
    }

    // MARK: - Translation

    var pairConfiguration: TranslationSession.Configuration {
        TranslationSession.Configuration(
            source: Locale.Language(identifier: SpeechLanguage.translationID(for: settings.sourceID)),
            target: Locale.Language(identifier: settings.targetID))
    }

    private func configureTranslation() {
        if #available(iOS 26.0, *) {
            guard directTranslation == nil else { return }
            directTranslation = Task { [weak self] in
                guard let self else { return }
                await Self.serveDirectly(self)
            }
        } else {
            let same = SpeechLanguage.translationID(for: settings.sourceID) == settings.targetID
            viewConfiguration = same ? nil : pairConfiguration
        }
    }

    @available(iOS 26.0, *)
    nonisolated private static func serveDirectly(_ owner: CaptionCoordinator) async {
        while !Task.isCancelled {
            guard let job = await owner.nextJob() else {
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            do {
                let session = TranslationSession(
                    installedSource: Locale.Language(identifier: job.source),
                    target: Locale.Language(identifier: job.target))
                let response = try await session.translate(job.segment.text)
                await owner.complete(job, translated: response.targetText, error: nil)
            } catch {
                await owner.complete(job, translated: "", error: error.localizedDescription)
            }
        }
    }

    nonisolated static func serve(_ session: TranslationSession, for owner: CaptionCoordinator) async {
        nonisolated(unsafe) let session = session
        while !Task.isCancelled {
            guard let job = await owner.nextJob() else {
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            do {
                let response = try await session.translate(job.segment.text)
                await owner.complete(job, translated: response.targetText, error: nil)
            } catch {
                await owner.complete(job, translated: "", error: error.localizedDescription)
            }
        }
    }

    private func nextJob() -> TranslationJob? {
        if !finalJobs.isEmpty { return finalJobs.removeFirst() }
        guard let job = partialJob,
              Date().timeIntervalSince(lastPartialSent) >= settings.throttleMS / 1000 else { return nil }
        partialJob = nil
        lastPartialSent = Date()
        return job
    }

    private func complete(_ job: TranslationJob, translated: String, error: String?) {
        // A result for unfinished text is stale once its line has been committed.
        if !job.segment.isFinal, finished.contains(job.key) { return }
        if let error { notice = "Translation: \(error). Try downloading the languages." }
        guard !translated.isEmpty else { return }
        translatedFrom[job.key] = job.segment.text
        if let index = lines.lastIndex(where: { $0.id == job.key }) {
            lines[index].translation = translated
            redraw()
        }
        record(job, translated: translated)
    }

    func report(_ message: String) { notice = message }

    // MARK: - History

    private func record(_ job: TranslationJob, translated: String?) {
        let segment = job.segment
        let piece = TimedText(text: segment.text, start: segment.start, end: segment.end)
        if let id = entryIDs[job.key], let index = history.lastIndex(where: { $0.id == id }) {
            if let translated {
                history[index].translated = translated
            } else {
                history[index].original = segment.text
                history[index].isFinal = segment.isFinal
                history[index].segments = [piece]
                if job.source == job.target { history[index].translated = "" }
            }
        } else if translated == nil, entryIDs[job.key] == nil {
            let entry = HistoryEntry(session: historySession, timestamp: segment.start,
                                     sourceLang: job.source, targetLang: job.target,
                                     original: segment.text, translated: "",
                                     isFinal: segment.isFinal, segments: [piece])
            entryIDs[job.key] = entry.id
            history.append(entry)
        }
        scheduleSave()
    }

    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            flushHistory()
        }
    }

    func flushHistory() {
        saveTask?.cancel()
        saveTask = nil
        HistoryStore.save(history)
    }

    func clearHistory() {
        history = []
        entryIDs = [:]
        flushHistory()
    }

    // MARK: - Settings

    private func settingsChanged(_ old: AppSettings) {
        guard settings != old else { return }
        settings.save()
        if settings.tuning != old.tuning { processor.update(settings.tuning) }
        pipeline?.update(settings.segmentation)
        if settings.sourceID != old.sourceID || settings.targetID != old.targetID {
            partialJob = nil
            finalJobs = []
            if activated { configureTranslation() }
        }
        let needsRestart = settings.engine != old.engine || settings.whisperModel != old.whisperModel
            || settings.sourceID != old.sourceID || settings.targetID != old.targetID
            || settings.session != old.session || settings.restartInterval != old.restartInterval
        if needsRestart, wantsListening { scheduleStart(delay: .milliseconds(500)) }
        redraw()
    }

    private func redraw() {
        renderer.update(CaptionScene(items: lines.suffix(8).map { DisplayItem($0, mode: settings.mode) },
                                     style: settings.style,
                                     appearance: settings.appearance))
    }

    func setBackgroundImage(_ data: Data) {
        guard BackgroundImage.save(data) else {
            notice = "That picture could not be read."
            return
        }
        renderer.reloadImage()
        settings.appearance.background = .image
        settings.appearance.imageVersion += 1
    }
}
