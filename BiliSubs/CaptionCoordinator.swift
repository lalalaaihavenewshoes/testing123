@preconcurrency import AVFoundation
@preconcurrency import Speech
import SwiftUI
@preconcurrency import Translation

@MainActor
final class CaptionCoordinator: ObservableObject {
    @Published var sourceID: String { didSet { languagesChanged() } }
    @Published var targetID: String { didSet { languagesChanged() } }
    @Published var mode: DisplayMode { didSet { saveSettings(); redraw() } }
    @Published private(set) var isListening = false
    @Published private(set) var lines: [CaptionLine] = []
    @Published var notice: String? = nil
    @Published private(set) var history: [HistoryEntry]
    /// Used only before iOS 26, where a session must come from `.translationTask`.
    @Published private(set) var viewConfiguration: TranslationSession.Configuration? = nil

    let renderer: CaptionRenderer
    let pip: PiPController

    private let audio = AudioController()
    private var recognizer: LiveRecognizer?
    private var directTranslation: Task<Void, Never>?
    private var activated = false
    private let historySession = UUID().uuidString

    private var seenText: [String: String] = [:]
    private var finished: Set<String> = []
    private var cleared: Set<String> = []
    private var finalJobs: [TranslationJob] = []
    private var partialJob: TranslationJob?
    private var lastPartialSent = Date.distantPast
    private var wasInPiP = false
    /// The text each line's translation was made from, to avoid translating it twice.
    private var translatedFrom: [String: String] = [:]

    init() {
        let defaults = UserDefaults.standard
        sourceID = defaults.string(forKey: "source") ?? "zh-CN"
        targetID = defaults.string(forKey: "target") ?? "en-US"
        mode = DisplayMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .bilingual
        history = HistoryStore.load()
        let renderer = CaptionRenderer()
        self.renderer = renderer
        pip = PiPController(displayLayer: renderer.displayLayer)
    }

    // MARK: - Listening

    func activate() async {
        guard !activated else { return }
        activated = true
        renderer.onTick = { [weak self] in
            guard let self else { return }
            self.pip.refresh()
            // Send the frame again only until PiP is ready, and when PiP opens or closes.
            if !self.pip.isPossible || self.pip.isActive != self.wasInPiP {
                self.wasInPiP = self.pip.isActive
                self.renderer.enqueue()
            }
        }
        renderer.start()
        redraw()
        configureTranslation()
        await resume()
    }

    func toggleListening() {
        if isListening {
            pause()
        } else {
            Task { await resume() }
        }
    }

    private func resume() async {
        guard await Self.requestSpeechAuthorization() == .authorized else {
            notice = "Allow Speech Recognition in Settings > BiliSubs."
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            notice = "Allow Microphone access in Settings > BiliSubs."
            return
        }
        startListening()
    }

    private func startListening() {
        stopRecognizer()
        do {
            // Each recognizer numbers its segments from 1, so keys include its own ID.
            let recognizerID = UUID().uuidString
            let source = translationID(for: sourceID)
            let target = targetID
            let owner = self
            let recognizer = try LiveRecognizer(
                localeID: sourceID,
                onSegment: { segment in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            owner.ingest(TranslationJob(key: "\(recognizerID)#\(segment.id)",
                                                        segment: segment,
                                                        source: source, target: target))
                        }
                    }
                },
                onError: { message in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { owner.report(message) }
                    }
                })
            recognizer.start()
            self.recognizer = recognizer
            try audio.startMicrophone(recognizer)
            isListening = true
            notice = nil
        } catch {
            stopRecognizer()
            isListening = false
            notice = error.localizedDescription
        }
    }

    private func stopRecognizer() {
        recognizer?.stop()
        recognizer = nil
    }

    private func pause() {
        audio.stop()
        stopRecognizer()
        isListening = false
        // Keeps the app alive so a PiP window stays up while paused.
        do { try audio.startKeepAlive() } catch { notice = error.localizedDescription }
    }

    /// Restarts the microphone after an interruption or audio route change.
    func recover() {
        if isListening, !audio.isRunning { startListening() }
    }

    func clearScreen() {
        cleared.formUnion(lines.map(\.id))
        lines = []
        redraw()
        if isListening { startListening() }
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

        // An empty segment withdraws words judged to be noise.
        if segment.text.isEmpty {
            lines.removeAll { $0.id == job.key }
            if partialJob?.key == job.key { partialJob = nil }
            redraw()
            return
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
                if lines.count > 200 { lines.removeFirst(lines.count - 200) }
            }
        }

        // A line from before a language change cannot use the new session.
        let outdated = job.source != translationID(for: sourceID) || job.target != targetID
        if segment.isFinal, partialJob?.key == job.key { partialJob = nil }
        if sameLanguage || outdated {
            if segment.isFinal { complete(job, translated: "", error: nil) }
        } else if segment.isFinal {
            if translatedFrom[job.key] == segment.text,
               let line = lines.last(where: { $0.id == job.key }) {
                complete(job, translated: line.translation, error: nil)
            } else {
                finalJobs.append(job)
            }
        } else {
            partialJob = job   // only the newest unfinished text waits
        }
        redraw()
    }

    // MARK: - Translation

    private func translationID(for speechID: String) -> String {
        SpeechLanguage.all.first { $0.id == speechID }?.translationID ?? speechID
    }

    var pairConfiguration: TranslationSession.Configuration {
        TranslationSession.Configuration(
            source: Locale.Language(identifier: translationID(for: sourceID)),
            target: Locale.Language(identifier: targetID))
    }

    private func configureTranslation() {
        if #available(iOS 26.0, *) {
            guard directTranslation == nil else { return }
            directTranslation = Task { [weak self] in
                guard let self else { return }
                await Self.serveDirectly(self)
            }
        } else {
            viewConfiguration = translationID(for: sourceID) == targetID ? nil : pairConfiguration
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

    /// Finished clauses go first. Unfinished text is sent at most every 300 ms.
    private func nextJob() -> TranslationJob? {
        if !finalJobs.isEmpty { return finalJobs.removeFirst() }
        guard let job = partialJob, Date().timeIntervalSince(lastPartialSent) >= 0.3 else { return nil }
        partialJob = nil
        lastPartialSent = Date()
        return job
    }

    private func complete(_ job: TranslationJob, translated: String, error: String?) {
        // A result for unfinished text is stale once its clause has been committed.
        if !job.segment.isFinal, finished.contains(job.key) { return }
        if let error { notice = "Translation: \(error). Try Download Languages." }
        if !translated.isEmpty, let index = lines.lastIndex(where: { $0.id == job.key }) {
            lines[index].translation = translated
            translatedFrom[job.key] = job.segment.text
            redraw()
        }
        if job.segment.isFinal {
            translatedFrom[job.key] = nil
            history.append(HistoryEntry(
                session: historySession, start: job.segment.start, end: job.segment.end,
                original: job.segment.text, translation: translated))
            history = Array(history.suffix(2000))
            HistoryStore.save(history)
        }
    }

    func report(_ message: String) { notice = message }

    // MARK: - Settings and history

    private func languagesChanged() {
        saveSettings()
        partialJob = nil
        let pending = finalJobs
        finalJobs = []
        for job in pending { complete(job, translated: "", error: nil) }
        if activated { configureTranslation() }
        if isListening { startListening() }
    }

    private func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(sourceID, forKey: "source")
        defaults.set(targetID, forKey: "target")
        defaults.set(mode.rawValue, forKey: "mode")
    }

    /// The PiP window shows only the newest one or two short rows.
    private func redraw() {
        // The previous clause is shown only if there was no pause before the current one.
        func recent(_ candidates: [CaptionLine]) -> [CaptionLine] {
            let last = Array(candidates.suffix(2))
            guard last.count == 2,
                  last[1].start.timeIntervalSince(last[0].end) < ClauseSegmenter.pause else {
                return Array(last.suffix(1))
            }
            return last
        }

        var rows: [CaptionRow] = []
        switch mode {
        case .original:
            rows = recent(lines).map { CaptionRow(text: CaptionText.latest($0.original), isPrimary: true) }
        case .translated:
            rows = recent(lines.filter { !$0.translation.isEmpty })
                .map { CaptionRow(text: CaptionText.latest($0.translation), isPrimary: true) }
        case .bilingual:
            if let line = lines.last {
                rows.append(CaptionRow(text: CaptionText.latest(line.original), isPrimary: false))
                if !line.translation.isEmpty {
                    rows.append(CaptionRow(text: CaptionText.latest(line.translation), isPrimary: true))
                }
            }
        }
        renderer.update(rows)
    }

    func clearHistory() {
        history = []
        HistoryStore.save(history)
    }
}
