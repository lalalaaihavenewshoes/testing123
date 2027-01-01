@preconcurrency import AVFoundation
@preconcurrency import Speech

enum RecognizerError: LocalizedError {
    case notAuthorized
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .notAuthorized:
            return "Allow Speech Recognition in Settings > BiliSubs."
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
    private var segmenter = ClauseSegmenter()
    private var requestStart = Date()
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
            timer.schedule(deadline: .now() + 0.2, repeating: 0.2)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        queue.sync {
            emit(segmenter.commitTail(now: Date()))
            isRunning = false
            timer?.cancel()
            timer = nil
            task?.cancel()
            task = nil
            request = nil
        }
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
        request.taskHint = .dictation
        self.request = request
        requestStart = Date()
        segmenter.resetTranscript()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.handle(result, error, generation: current)
        }
    }

    private func handle(_ result: SFSpeechRecognitionResult?, _ error: Error?, generation current: Int) {
        guard isRunning, current == generation else { return }

        if let result {
            failures = 0
            let transcription = result.bestTranscription
            emit(segmenter.update(transcription.formattedString, now: Date()))
            // Metadata marks the end of an utterance; the transcript resets after it.
            if result.isFinal || result.speechRecognitionMetadata != nil {
                // Confidence is only filled in on finished results (0 means unknown).
                let scores = transcription.segments.map(\.confidence).filter { $0 > 0 }
                let average = scores.isEmpty ? 1 : scores.reduce(0, +) / Float(scores.count)
                emit(average < 0.3 ? segmenter.discardTail(now: Date()) : segmenter.commitTail(now: Date()))
                restart(after: 0)
                return
            }
        }

        if let error {
            failures += 1
            if failures == 10 { onError("Speech: \(error.localizedDescription)") }
            emit(segmenter.commitTail(now: Date()))
            restart(after: min(Double(failures) * 0.3, 3))
        }
    }

    private func tick() {
        emit(segmenter.tick(now: Date()))
        // Start a fresh request before the one-minute mark, preferably between clauses.
        let age = Date().timeIntervalSince(requestStart)
        if request != nil, age > 55 || (age > 40 && segmenter.tail.isEmpty) {
            emit(segmenter.commitTail(now: Date()))
            restart(after: 0)
        }
    }

    private func emit(_ segments: [CaptionSegment]) {
        segments.forEach(onSegment)
    }

    private func restart(after delay: TimeInterval) {
        generation += 1   // ignore callbacks from the old task
        let expected = generation
        let oldRequest = request
        let oldTask = task
        request = nil
        task = nil
        if delay == 0 {
            startRequest()
        } else {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isRunning, self.generation == expected else { return }
                self.startRequest()
            }
        }
        oldRequest?.endAudio()
        oldTask?.cancel()
    }
}
