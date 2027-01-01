@preconcurrency import AVFoundation
@preconcurrency import Speech

enum RecognizerError: LocalizedError {
    case notAuthorized
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .notAuthorized:
            return "Open BiliSubs and allow Speech Recognition first."
        case .unavailable(let locale):
            return "On-device speech recognition is not available for \(locale). "
                + "Add that keyboard language and turn on Dictation in Settings."
        }
    }
}

/// Continuous on-device recognition, cut into caption-sized segments.
/// All mutable state is confined to `queue`.
final class LiveRecognizer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.bilisubs.recognizer")
    private let recognizer: SFSpeechRecognizer
    private let onSegment: @Sendable (CaptionSegment) -> Void
    private let onError: @Sendable (String) -> Void

    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timer: DispatchSourceTimer?
    private var isRunning = false
    private var generation = 0
    private var segmentID = 0
    private var text = ""
    private var segmentStart = Date()
    private var lastChange = Date()
    private var failures = 0

    init(localeID: String,
         onSegment: @escaping @Sendable (CaptionSegment) -> Void,
         onError: @escaping @Sendable (String) -> Void) throws {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw RecognizerError.notAuthorized
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)),
              recognizer.supportsOnDeviceRecognition else {
            throw RecognizerError.unavailable(localeID)
        }
        let operations = OperationQueue()
        operations.maxConcurrentOperationCount = 1
        operations.underlyingQueue = queue
        recognizer.queue = operations

        self.recognizer = recognizer
        self.onSegment = onSegment
        self.onError = onError
    }

    func start() {
        queue.sync {
            isRunning = true
            startRequest()

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
            timer.setEventHandler { [weak self] in self?.checkSegment() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        queue.sync {
            commit()
            isRunning = false
            timer?.cancel()
            timer = nil
            task?.cancel()
            task = nil
            request = nil
        }
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        queue.sync { request?.appendAudioSampleBuffer(sampleBuffer) }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        queue.sync { request?.append(buffer) }
    }

    private func startRequest() {
        generation += 1
        let current = generation
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        self.request = request
        text = ""
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.handle(result, error, generation: current)
        }
    }

    private func handle(_ result: SFSpeechRecognitionResult?, _ error: Error?, generation current: Int) {
        guard isRunning, current == generation else { return }

        if let result {
            failures = 0
            let latest = result.bestTranscription.formattedString
            if !latest.isEmpty, latest != text {
                if text.isEmpty {
                    segmentID += 1
                    segmentStart = Date()
                }
                text = latest
                lastChange = Date()
                emit(isFinal: false)
            }
            // Metadata marks the end of an utterance; the transcript resets after it.
            if result.isFinal || result.speechRecognitionMetadata != nil {
                commit()
                restart(after: 0)
                return
            }
        }

        if let error {
            failures += 1
            if failures == 10 { onError("Speech: \(error.localizedDescription)") }
            commit()
            restart(after: min(Double(failures) * 0.3, 3))
        }
    }

    private func checkSegment() {
        guard !text.isEmpty else { return }
        let now = Date()
        if now.timeIntervalSince(lastChange) > 1.5
            || now.timeIntervalSince(segmentStart) > 15
            || text.count > 120 {
            commit()
            restart(after: 0)
        }
    }

    private func commit() {
        guard !text.isEmpty else { return }
        emit(isFinal: true)
        text = ""
    }

    private func emit(isFinal: Bool) {
        onSegment(CaptionSegment(id: segmentID, text: text, isFinal: isFinal,
                                 start: segmentStart, end: Date()))
    }

    private func restart(after delay: TimeInterval) {
        generation += 1   // ignore callbacks from the old task
        let expected = generation
        task?.cancel()
        task = nil
        request = nil
        if delay == 0 {
            startRequest()
        } else {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isRunning, self.generation == expected else { return }
                self.startRequest()
            }
        }
    }
}
