@preconcurrency import AVFoundation
@preconcurrency import Speech
import SwiftUI
@preconcurrency import Translation

@MainActor
final class CaptionCoordinator: ObservableObject {
    @Published var sourceID: String { didSet { languagesChanged() } }
    @Published var targetID: String { didSet { languagesChanged() } }
    @Published var mode: DisplayMode { didSet { saveSettings(); redraw() } }
    @Published private(set) var micOn = false
    @Published private(set) var original = ""
    @Published private(set) var translation = ""
    @Published private(set) var status = "Not listening"
    @Published var notice: String? = nil
    @Published private(set) var history: [HistoryEntry]
    /// Used only before iOS 26, where a session must come from `.translationTask`.
    @Published private(set) var viewConfiguration: TranslationSession.Configuration? = nil

    let renderer: CaptionRenderer
    let pip: PiPController

    private let audio = AudioController()
    private var recognizer: LiveRecognizer?
    private var observer: DarwinObserver?
    private var directTranslation: Task<Void, Never>?
    private var activated = false
    private let launchDate = Date()

    private var currentKey = ""
    private var seenText: [String: String] = [:]
    private var finished: Set<String> = []
    private var finalJobs: [TranslationJob] = []
    private var partialJob: TranslationJob?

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

    // MARK: - Lifecycle

    func activate() async {
        if !activated {
            activated = true
            SharedStore.sourceLocale = sourceID
            observer = DarwinObserver(name: SharedStore.notificationName) { [weak self] in
                Task { @MainActor [weak self] in self?.readSnapshot() }
            }
            renderer.onTick = { [weak self] in self?.pip.refresh() }
            renderer.start()
            redraw()
            configureTranslation()
        }
        // The extension cannot show permission prompts, so ask here.
        if await Self.requestSpeechAuthorization() != .authorized {
            notice = "Speech Recognition permission is required (Settings > BiliSubs)."
        }
        resumeAudio()
        readSnapshot()
    }

    func resumeAudio() {
        guard activated, !micOn, !audio.isRunning else { return }
        do { try audio.startKeepAlive() } catch { notice = "Audio: \(error.localizedDescription)" }
    }

    nonisolated private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    // MARK: - Microphone mode

    func setMicrophone(_ on: Bool) async {
        recognizer?.stop()
        recognizer = nil
        micOn = false

        guard on else {
            status = "Not listening"
            do { try audio.startKeepAlive() } catch { notice = error.localizedDescription }
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            notice = "Microphone permission was denied."
            return
        }
        do {
            let session = UUID().uuidString
            let owner = self
            let recognizer = try LiveRecognizer(
                localeID: sourceID,
                onSegment: { segment in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { owner.ingest(segment, session: session) }
                    }
                },
                onError: { message in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { owner.report(message) }
                    }
                })
            recognizer.start()
            try audio.startMicrophone(recognizer)
            self.recognizer = recognizer
            micOn = true
            status = "Listening to microphone"
            notice = nil
        } catch {
            notice = error.localizedDescription
            try? audio.startKeepAlive()
        }
    }

    // MARK: - Incoming captions

    private func readSnapshot() {
        guard !micOn, let snapshot = SharedStore.read(),
              snapshot.updatedAt > launchDate.addingTimeInterval(-30) else { return }
        status = snapshot.isRunning ? "Listening to app audio" : "Broadcast stopped"
        if let error = snapshot.error { notice = error }
        for segment in snapshot.segments {
            ingest(segment, session: snapshot.session)
        }
    }

    private func ingest(_ segment: CaptionSegment, session: String) {
        let job = TranslationJob(session: session, segment: segment,
                                 source: translationID(for: sourceID), target: targetID)
        guard !finished.contains(job.key) else { return }
        if !segment.isFinal, seenText[job.key] == segment.text { return }
        seenText[job.key] = segment.text
        if segment.isFinal {
            finished.insert(job.key)
            seenText[job.key] = nil
        }

        // Older finished lines still go to history but do not replace the newest caption.
        let isNewest = currentKey.isEmpty || job.key == currentKey || isAfter(job)
        if isNewest {
            if job.key != currentKey { translation = "" }
            currentKey = job.key
            original = segment.text
        }

        if job.source == job.target {
            complete(job, translated: segment.text, error: nil)
        } else if segment.isFinal {
            if partialJob?.key == job.key { partialJob = nil }
            finalJobs.append(job)
        } else {
            partialJob = job
        }
        redraw()
    }

    private func isAfter(_ job: TranslationJob) -> Bool {
        let parts = currentKey.split(separator: "#")
        guard parts.count == 2, String(parts[0]) == job.session, let id = Int(parts[1]) else { return true }
        return job.segment.id > id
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
                try? await Task.sleep(for: .milliseconds(150))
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
                try? await Task.sleep(for: .milliseconds(150))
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
        defer { partialJob = nil }
        return partialJob
    }

    private func complete(_ job: TranslationJob, translated: String, error: String?) {
        if let error { notice = "Translation: \(error). Try Download Languages." }
        if job.key == currentKey, !translated.isEmpty {
            translation = translated
            redraw()
        }
        if job.segment.isFinal {
            history.append(HistoryEntry(
                session: job.session, start: job.segment.start, end: job.segment.end,
                original: job.segment.text,
                translation: job.source == job.target ? "" : translated))
            history = Array(history.suffix(2000))
            HistoryStore.save(history)
        }
    }

    func report(_ message: String) { notice = message }

    // MARK: - Settings and history

    private func languagesChanged() {
        saveSettings()
        SharedStore.sourceLocale = sourceID
        partialJob = nil
        finalJobs = []
        translation = ""
        if activated { configureTranslation() }
        redraw()
        if micOn { Task { await setMicrophone(true) } }
    }

    private func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(sourceID, forKey: "source")
        defaults.set(targetID, forKey: "target")
        defaults.set(mode.rawValue, forKey: "mode")
    }

    private func redraw() {
        renderer.update(original: original, translation: translation, mode: mode)
    }

    func clearHistory() {
        history = []
        HistoryStore.save(history)
    }
}
